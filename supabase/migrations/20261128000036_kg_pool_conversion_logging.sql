-- Migration 036: shared conversion deduction from kilogram-stocked semi-finished
-- product pools. No physical input rolls required, no per-brand kg fabrication.
-- Requires migration 032. Runs in one database transaction with row locks.
-- Note: pool-based semi-finished products must be configured as unit='kg'.
CREATE OR REPLACE FUNCTION public.post_kg_pool_conversion_run(
  p_run jsonb, p_additional_outputs jsonb, p_input_groups jsonb
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=public,pg_temp AS $$
DECLARE
  v_run uuid;
  v_row public.production_runs%ROWTYPE;
  v_extra_row public.production_run_additional_outputs%ROWTYPE;
  v_machine_stage public.machine_stage;
  v_input_id uuid;
  v_product_id uuid;
  v_input_micron numeric;
  v_output_micron numeric;
  v_output_stage public.product_stage;
  v_input_stage public.product_stage;
  v_input_unit public.output_unit;
  v_output_unit public.output_unit;
  v_out jsonb;
  v_group jsonb;
  v_index integer;
  v_i integer;
  v_total numeric;
  v_output_weight numeric;
  v_group_output_weight numeric;
  v_group_id uuid;
  v_extra_ids uuid[] := ARRAY[]::uuid[];
  v_roll_id uuid;
  v_primary_group jsonb;
  v_primary_input uuid;
  v_primary_consumed numeric;
  v_input_count integer;
  v_line_count integer;
  v_total_input_kg numeric := 0;
  v_total_finished_kg numeric := 0;
  v_waste_kg numeric;
  v_has_unweighed_output boolean := false;
BEGIN
  IF auth.uid() IS NULL OR public.get_user_role() NOT IN ('admin','production_supervisor') THEN
    RAISE EXCEPTION 'Production supervisor role required' USING ERRCODE='42501';
  END IF;
  IF jsonb_typeof(p_run) IS DISTINCT FROM 'object' OR
     jsonb_typeof(p_additional_outputs) IS DISTINCT FROM 'array' OR
     jsonb_array_length(p_additional_outputs) NOT BETWEEN 0 AND 19 OR
     jsonb_typeof(p_input_groups) IS DISTINCT FROM 'array' OR
     jsonb_array_length(p_input_groups) NOT BETWEEN 1 AND 20 THEN
    RAISE EXCEPTION 'Shared input logging requires 1-20 outputs and 1-20 groups';
  END IF;
  v_line_count:=1+jsonb_array_length(p_additional_outputs);
  SELECT stage INTO v_machine_stage FROM public.machines
    WHERE id=(p_run->>'machine_id')::uuid AND is_active;
  IF v_machine_stage IS DISTINCT FROM 'conversion'::public.machine_stage THEN
    RAISE EXCEPTION 'Shared inputs require an active conversion machine';
  END IF;

  v_waste_kg:=COALESCE((p_run->>'waste_quantity')::numeric,0);
  IF v_waste_kg<0 OR v_waste_kg>1000000 OR v_waste_kg<>round(v_waste_kg,2) THEN
    RAISE EXCEPTION 'Overall waste must be non-negative kg with two decimals'; END IF;

  -- Validate output units and measured output weights; any amount beyond the
  -- recorded group input is rejected, but waste/scrap may make input > output.
  FOR v_i IN 0..v_line_count-1 LOOP
    v_out:=CASE WHEN v_i=0 THEN p_run ELSE p_additional_outputs->(v_i-1) END;
    IF jsonb_typeof(v_out) IS DISTINCT FROM 'object' THEN
      RAISE EXCEPTION 'Invalid finished product output'; END IF;
    v_product_id:=(v_out->>'finished_good_id')::uuid;
    SELECT stage,unit INTO v_output_stage,v_output_unit
      FROM public.finished_goods WHERE id=v_product_id;
    IF v_output_stage IS DISTINCT FROM 'finished'::public.product_stage OR
       v_output_unit IS DISTINCT FROM (v_out->>'output_unit')::public.output_unit THEN
      RAISE EXCEPTION 'Every output must be a finished product with matching unit';
    END IF;
    IF v_output_unit='rolls' THEN
      IF jsonb_typeof(v_out->'roll_weights') IS DISTINCT FROM 'array' OR
         jsonb_array_length(v_out->'roll_weights') NOT BETWEEN 1 AND 1000 THEN
        RAISE EXCEPTION 'Finished rolls require individual measured weights'; END IF;
      SELECT SUM(w::numeric) INTO v_output_weight
        FROM jsonb_array_elements_text(v_out->'roll_weights') w;
      IF EXISTS (SELECT 1 FROM jsonb_array_elements_text(v_out->'roll_weights') w
        WHERE w::numeric<=0 OR w::numeric>500 OR w::numeric<>round(w::numeric,2)) THEN
        RAISE EXCEPTION 'Invalid individual output roll weight'; END IF;
    ELSIF v_output_unit='kg' THEN
      v_output_weight:=(v_out->>'output_quantity')::numeric;
    ELSE
      -- Bundle counts cannot be compared to kg. Their quantity is validated,
      -- and the source-group kg is still logged and deducted once.
      v_output_weight:=0;
    END IF;
    IF v_output_unit='bundle' THEN
      v_has_unweighed_output:=true;
    ELSE
      v_total_finished_kg:=v_total_finished_kg+v_output_weight;
    END IF;
    IF COALESCE((v_out->>'output_quantity')::numeric,0)<=0 OR
       (v_output_unit='rolls' AND (v_out->>'output_quantity')::numeric <> jsonb_array_length(v_out->'roll_weights')) OR
       v_output_weight<0 THEN RAISE EXCEPTION 'Invalid finished output quantity'; END IF;
  END LOOP;

  -- Validate exclusive group membership. Each output belongs to exactly one
  -- shared group, and each physical roll appears in at most one group.
  FOR v_i IN 0..v_line_count-1 LOOP
    SELECT COUNT(*) INTO v_input_count FROM jsonb_array_elements(p_input_groups) g,
      jsonb_array_elements_text(g->'output_indices') oi
      WHERE oi::integer=v_i;
    IF v_input_count<>1 THEN
      RAISE EXCEPTION 'Finished output % must belong to exactly one input group',v_i+1;
    END IF;
  END LOOP;
  FOR v_group IN SELECT value FROM jsonb_array_elements(p_input_groups) LOOP
    IF jsonb_typeof(v_group->'output_indices') IS DISTINCT FROM 'array' OR
       jsonb_array_length(v_group->'output_indices')<1 THEN
      RAISE EXCEPTION 'Every input group must have at least one finished product'; END IF;
    v_input_id:=(v_group->>'input_product_id')::uuid;
    SELECT stage,unit,spec_thickness INTO v_input_stage,v_input_unit,v_input_micron
      FROM public.finished_goods WHERE id=v_input_id;
    IF v_input_stage IS DISTINCT FROM 'semi_finished'::public.product_stage OR
       v_input_unit IS DISTINCT FROM 'kg'::public.output_unit THEN
      RAISE EXCEPTION 'Shared input must be a kg-stocked semi-finished product'; END IF;
    v_total:=(v_group->>'quantity_consumed')::numeric;
    v_total_input_kg:=v_total_input_kg+COALESCE(v_total,0);
    IF v_total IS NULL OR v_total<=0 OR v_total<>round(v_total,2) THEN
      RAISE EXCEPTION 'Enter positive consumed kilograms with at most 2 decimals'; END IF;
    IF (SELECT count(*) FROM jsonb_array_elements(p_input_groups) grp WHERE
        (grp->>'input_product_id')::uuid=v_input_id)<>1 THEN
      RAISE EXCEPTION 'Use one consumption group per distinct semi-finished product'; END IF;
    v_group_output_weight:=0;
    FOR v_index IN SELECT value::integer FROM jsonb_array_elements_text(v_group->'output_indices') LOOP
      IF v_index<0 OR v_index>=v_line_count THEN RAISE EXCEPTION 'Invalid output group member'; END IF;
      v_out:=CASE WHEN v_index=0 THEN p_run ELSE p_additional_outputs->(v_index-1) END;
      SELECT spec_thickness INTO v_output_micron FROM public.finished_goods
        WHERE id=(v_out->>'finished_good_id')::uuid;
      IF (v_input_micron IS NOT NULL AND v_output_micron IS NOT NULL AND ABS(v_input_micron-v_output_micron)>0.1) OR
         (v_input_micron IS NOT NULL AND NULLIF(v_out->>'film_thickness','') IS NOT NULL AND
          ABS(v_input_micron-(v_out->>'film_thickness')::numeric)>0.1) OR
         (v_output_micron IS NOT NULL AND NULLIF(v_out->>'film_thickness','') IS NOT NULL AND
          ABS(v_output_micron-(v_out->>'film_thickness')::numeric)>0.1) THEN
        RAISE EXCEPTION 'Input micron does not match a finished product in the group'; END IF;
      IF (v_out->>'output_unit')='rolls' THEN
        SELECT COALESCE(SUM(w::numeric),0) INTO v_output_weight FROM jsonb_array_elements_text(v_out->'roll_weights') w;
      ELSIF (v_out->>'output_unit')='kg' THEN
        v_output_weight:=(v_out->>'output_quantity')::numeric;
      ELSE v_output_weight:=0; END IF;
      v_group_output_weight:=v_group_output_weight+v_output_weight;
    END LOOP;
    IF v_group_output_weight>v_total+0.01 THEN
      RAISE EXCEPTION 'Finished output weight % kg exceeds shared group input % kg',v_group_output_weight,v_total;
    END IF;
  END LOOP;

  IF NOT v_has_unweighed_output AND
     abs(v_total_input_kg-v_total_finished_kg-v_waste_kg)>0.05 THEN
    RAISE EXCEPTION 'Material balance mismatch: input % kg, finished % kg, waste % kg',
      v_total_input_kg,v_total_finished_kg,v_waste_kg;
  END IF;

  -- Lock all kg stock pools in a stable order to prevent overselling and deadlocks.
  PERFORM id FROM public.finished_goods WHERE id IN (
    SELECT (grp->>'input_product_id')::uuid FROM jsonb_array_elements(p_input_groups) grp
  ) ORDER BY id FOR UPDATE;
  IF (SELECT count(*) FROM public.finished_goods WHERE id IN (
    SELECT (grp->>'input_product_id')::uuid FROM jsonb_array_elements(p_input_groups) grp
  )) <> jsonb_array_length(p_input_groups) THEN
    RAISE EXCEPTION 'One or more semi-finished stock pools are missing'; END IF;
  FOR v_group IN SELECT value FROM jsonb_array_elements(p_input_groups) LOOP
    v_input_id:=(v_group->>'input_product_id')::uuid;
    v_total:=(v_group->>'quantity_consumed')::numeric;
    IF NOT EXISTS (SELECT 1 FROM public.finished_goods WHERE id=v_input_id
      AND stage='semi_finished' AND unit='kg' AND current_stock>=v_total) THEN
      RAISE EXCEPTION 'Insufficient semi-finished kg stock for input product %',v_input_id; END IF;
  END LOOP;

  -- Use a shared-groups marker to bypass the legacy single-input stock debit.
  v_primary_group:=NULL;
  FOR v_group IN SELECT value FROM jsonb_array_elements(p_input_groups) LOOP
    IF v_group->'output_indices' @> '[0]'::jsonb THEN v_primary_group:=v_group; EXIT; END IF;
  END LOOP;
  v_primary_input:=(v_primary_group->>'input_product_id')::uuid;
  v_primary_consumed:=(v_primary_group->>'quantity_consumed')::numeric;
  v_row:=jsonb_populate_record(NULL::public.production_runs,p_run);
  v_row.input_product_id:=v_primary_input;
  v_row.input_quantity_consumed:=v_primary_consumed;
  INSERT INTO public.production_runs (
    run_date,shift,machine_id,operator_name,finished_good_id,film_thickness,
    film_width,film_color,output_quantity,output_unit,input_product_id,
    input_quantity_consumed,supervisor_name,process_type,formula_code,roll_count,
    roll_length,avg_weight_per_roll,start_time,end_time,total_runtime_hours,
    downtime_hours,temp_z1,temp_z2,temp_z3,temp_z4,temp_z5,temp_z6,
    screw_speed_rpm,line_speed_mpm,cut_length_mm,bottom_seal_offset_mm,
    cutting_speed_cpm,print_colours_count,print_speed,print_tension,
    cleaned_rollers,roll_edges_ok,neatness_rating,samples_tested,samples_passed,
    samples_failed,qc_issues,qc_issue_other,batch_id,quality_grade,
    waste_quantity,notes,roll_weights,created_by,input_accounting_mode
  ) VALUES (
    COALESCE(v_row.run_date,CURRENT_DATE),v_row.shift,v_row.machine_id,v_row.operator_name,
    v_row.finished_good_id,v_row.film_thickness,v_row.film_width,v_row.film_color,
    v_row.output_quantity,v_row.output_unit,v_row.input_product_id,
    v_row.input_quantity_consumed,v_row.supervisor_name,v_row.process_type,
    v_row.formula_code,v_row.roll_count,v_row.roll_length,v_row.avg_weight_per_roll,
    v_row.start_time,v_row.end_time,v_row.total_runtime_hours,
    COALESCE(v_row.downtime_hours,0),v_row.temp_z1,v_row.temp_z2,v_row.temp_z3,
    v_row.temp_z4,v_row.temp_z5,v_row.temp_z6,v_row.screw_speed_rpm,
    v_row.line_speed_mpm,v_row.cut_length_mm,v_row.bottom_seal_offset_mm,
    v_row.cutting_speed_cpm,v_row.print_colours_count,v_row.print_speed,
    v_row.print_tension,v_row.cleaned_rollers,v_row.roll_edges_ok,
    v_row.neatness_rating,v_row.samples_tested,v_row.samples_passed,
    v_row.samples_failed,v_row.qc_issues,v_row.qc_issue_other,v_row.batch_id,v_row.quality_grade,
    COALESCE(v_row.waste_quantity,0),v_row.notes,v_row.roll_weights,auth.uid(),'shared_groups'
  ) RETURNING id INTO v_run;

  FOR v_out IN SELECT value FROM jsonb_array_elements(p_additional_outputs) LOOP
    v_extra_row:=jsonb_populate_record(NULL::public.production_run_additional_outputs,v_out);
    INSERT INTO public.production_run_additional_outputs (
      production_run_id,finished_good_id,output_quantity,output_unit,roll_weights,
      film_thickness,film_width,film_color,batch_id,quality_grade,
      input_product_id,input_quantity_consumed
    ) VALUES (
      v_run,v_extra_row.finished_good_id,v_extra_row.output_quantity,v_extra_row.output_unit,
      v_extra_row.roll_weights,v_extra_row.film_thickness,v_extra_row.film_width,
      v_extra_row.film_color,v_extra_row.batch_id,v_extra_row.quality_grade,NULL,NULL
    ) RETURNING id INTO v_roll_id;
    v_extra_ids:=array_append(v_extra_ids,v_roll_id);
  END LOOP;

  FOR v_group IN SELECT value FROM jsonb_array_elements(p_input_groups) LOOP
    v_input_id:=(v_group->>'input_product_id')::uuid;
    v_total:=(v_group->>'quantity_consumed')::numeric;
    INSERT INTO public.production_run_input_groups(production_run_id,input_product_id,consumed_weight_kg)
      VALUES(v_run,v_input_id,v_total) RETURNING id INTO v_group_id;
    FOR v_index IN SELECT value::integer FROM jsonb_array_elements_text(v_group->'output_indices') LOOP
      INSERT INTO public.production_run_input_group_outputs(group_id,production_run_id,production_output_id)
        VALUES(v_group_id,v_run,CASE WHEN v_index=0 THEN NULL ELSE v_extra_ids[v_index] END);
    END LOOP;
  END LOOP;

  -- Atomically debit the measured kilograms ONCE for each semi-finished product.
  -- The trigger on production_runs skips input deduction in shared_groups mode.
  FOR v_group IN SELECT value FROM jsonb_array_elements(p_input_groups) LOOP
    v_input_id:=(v_group->>'input_product_id')::uuid;
    v_total:=(v_group->>'quantity_consumed')::numeric;
    UPDATE public.finished_goods SET current_stock=current_stock-v_total
      WHERE id=v_input_id AND stage='semi_finished' AND unit='kg' AND current_stock>=v_total;
    IF NOT FOUND THEN RAISE EXCEPTION 'Semi-finished stock changed during posting'; END IF;
    PERFORM public.record_stock_movement('finished',v_input_id,'out',v_total,
      'production_run',v_run,'Shared kg-pool consumption');
  END LOOP;
  RETURN v_run;
END $$;
REVOKE ALL ON FUNCTION public.post_kg_pool_conversion_run(jsonb,jsonb,jsonb) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.post_kg_pool_conversion_run(jsonb,jsonb,jsonb) TO authenticated;
NOTIFY pgrst, 'reload schema';
