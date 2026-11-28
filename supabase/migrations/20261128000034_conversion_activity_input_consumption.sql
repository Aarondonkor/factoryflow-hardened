-- 034: one measured semi-finished consumption amount per material in each
-- conversion activity log. A shared material is charged once across its brands.
-- Requires 028 (partial rolls) and 033 (conversion activity tables).

CREATE TABLE public.conversion_activity_input_groups (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  activity_id uuid NOT NULL REFERENCES public.conversion_activity_logs(id) ON DELETE RESTRICT,
  input_product_id uuid NOT NULL REFERENCES public.finished_goods(id) ON DELETE RESTRICT,
  consumed_weight_kg numeric(12,2) NOT NULL CHECK (consumed_weight_kg>0),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (activity_id,input_product_id)
);
CREATE TABLE public.conversion_activity_input_rolls (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  group_id uuid NOT NULL REFERENCES public.conversion_activity_input_groups(id) ON DELETE RESTRICT,
  input_roll_id uuid NOT NULL REFERENCES public.product_rolls(id) ON DELETE RESTRICT,
  consumed_weight_kg numeric(8,2) NOT NULL CHECK (consumed_weight_kg>0 AND consumed_weight_kg<=500),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (group_id,input_roll_id)
);
CREATE INDEX conversion_activity_groups_by_activity ON public.conversion_activity_input_groups(activity_id);
CREATE INDEX conversion_activity_roll_consumption_by_roll ON public.conversion_activity_input_rolls(input_roll_id);

ALTER TABLE public.conversion_activity_outputs
  ADD COLUMN input_group_id uuid REFERENCES public.conversion_activity_input_groups(id) ON DELETE RESTRICT;

ALTER TABLE public.conversion_activity_input_groups ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.conversion_activity_input_rolls ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.conversion_activity_input_groups,public.conversion_activity_input_rolls FROM PUBLIC,anon,authenticated;
GRANT SELECT ON public.conversion_activity_input_groups,public.conversion_activity_input_rolls TO authenticated;
CREATE POLICY "Production read conversion groups" ON public.conversion_activity_input_groups
  FOR SELECT TO authenticated USING (public.get_user_role() IN ('admin','production_supervisor'));
CREATE POLICY "Production read conversion rolls" ON public.conversion_activity_input_rolls
  FOR SELECT TO authenticated USING (public.get_user_role() IN ('admin','production_supervisor'));

-- Group and roll records are immutable, including to internal future routines.
CREATE OR REPLACE FUNCTION public.prevent_conversion_consumption_mutation()
RETURNS trigger LANGUAGE plpgsql SET search_path='' AS $$
BEGIN
  RAISE EXCEPTION 'Recorded production material consumption is immutable';
END; $$;
CREATE TRIGGER immutable_conversion_input_groups BEFORE UPDATE OR DELETE
  ON public.conversion_activity_input_groups FOR EACH ROW
  EXECUTE FUNCTION public.prevent_conversion_consumption_mutation();
CREATE TRIGGER immutable_conversion_input_rolls BEFORE UPDATE OR DELETE
  ON public.conversion_activity_input_rolls FOR EACH ROW
  EXECUTE FUNCTION public.prevent_conversion_consumption_mutation();

-- Disable the old 10-argument RPC to prevent inventory-neutral postings from
-- older clients. Keep its signature so old requests get an explanatory error.
CREATE OR REPLACE FUNCTION public.record_conversion_activity(
 p_run_date date,p_machine_id uuid,p_shift text,p_operator_name text,p_outputs jsonb,
 p_machine_parameters text,p_qc_status text,p_qc_checks text,p_waste_kg numeric,p_remarks text
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
  RAISE EXCEPTION 'Please refresh FactoryFlow. Production logging now requires measured input-group consumption.' USING ERRCODE='22023';
END; $$;
REVOKE ALL ON FUNCTION public.record_conversion_activity(date,uuid,text,text,jsonb,text,text,text,numeric,text) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.record_conversion_activity(
 p_run_date date,p_machine_id uuid,p_shift text,p_operator_name text,p_outputs jsonb,
 p_machine_parameters text,p_qc_status text,p_qc_checks text,p_waste_kg numeric,p_remarks text,
 p_input_groups jsonb
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE
  v_id uuid;
  v_out jsonb;
  v_group jsonb;
  v_group_id uuid;
  v_input uuid;
  v_product uuid;
  v_in_micron numeric;
  v_out_micron numeric;
  v_in_unit public.output_unit;
  v_amount numeric;
  v_left numeric;
  v_use numeric;
  v_roll record;
  v_groups_seen uuid[]:=ARRAY[]::uuid[];
  v_row_count int;
BEGIN
 IF auth.uid() IS NULL OR COALESCE(public.get_user_role() IN ('admin','production_supervisor'),false)=false THEN
   RAISE EXCEPTION 'Production supervisor or admin required' USING ERRCODE='42501'; END IF;
 IF p_run_date IS NULL OR p_run_date > current_date + 1 OR p_run_date < current_date - 3660
 OR p_shift NOT IN ('morning','afternoon','night')
 OR char_length(trim(coalesce(p_operator_name,''))) NOT BETWEEN 2 AND 160
 OR p_qc_status NOT IN ('pass','attention','fail')
 OR p_waste_kg IS NULL OR p_waste_kg<0 OR p_waste_kg>1000000
 OR p_outputs IS NULL OR jsonb_typeof(p_outputs)<>'array'
 OR jsonb_array_length(p_outputs) NOT BETWEEN 1 AND 20
 OR p_input_groups IS NULL OR jsonb_typeof(p_input_groups)<>'array'
 OR jsonb_array_length(p_input_groups) NOT BETWEEN 1 AND 20
 THEN RAISE EXCEPTION 'Invalid production log details'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.machines WHERE id=p_machine_id AND stage='conversion' AND is_active) THEN
  RAISE EXCEPTION 'Select an active conversion machine'; END IF;
 IF length(coalesce(p_machine_parameters,''))>4000 OR length(coalesce(p_qc_checks,''))>4000 OR length(coalesce(p_remarks,''))>4000 THEN
  RAISE EXCEPTION 'Production text field too long'; END IF;

 -- Validate group IDs/amounts, input product stage and all linked outputs.
 FOR v_group IN SELECT value FROM jsonb_array_elements(p_input_groups) LOOP
   IF jsonb_typeof(v_group)<>'object' OR NULLIF(v_group->>'input_product_id','') IS NULL THEN
     RAISE EXCEPTION 'Every consumption group needs an input product'; END IF;
   v_input:=(v_group->>'input_product_id')::uuid;
   v_amount:=(v_group->>'consumed_weight_kg')::numeric;
   IF v_input=ANY(v_groups_seen) THEN RAISE EXCEPTION 'A semi-finished material can only be entered once'; END IF;
   v_groups_seen:=array_append(v_groups_seen,v_input);
   IF v_amount IS NULL OR v_amount<=0 OR v_amount>1000000 OR v_amount<>round(v_amount,2) THEN
     RAISE EXCEPTION 'Consumed quantity must be a positive kg amount with at most two decimal places'; END IF;
   SELECT unit,spec_thickness INTO v_in_unit,v_in_micron FROM public.finished_goods
     WHERE id=v_input AND stage='semi_finished';
   IF NOT FOUND OR v_in_unit<>'rolls'::public.output_unit THEN
     RAISE EXCEPTION 'Material must be a roll-counted semi-finished product'; END IF;
   SELECT count(*) INTO v_row_count FROM jsonb_array_elements(p_outputs) AS o(value)
     WHERE (o.value->>'input_product_id')::uuid=v_input;
   IF v_row_count=0 THEN RAISE EXCEPTION 'Each input group must be used by at least one finished product'; END IF;
 END LOOP;
 FOR v_out IN SELECT value FROM jsonb_array_elements(p_outputs) LOOP
   IF jsonb_typeof(v_out)<>'object' OR NULLIF(v_out->>'finished_good_id','') IS NULL
    OR NULLIF(v_out->>'input_product_id','') IS NULL THEN
     RAISE EXCEPTION 'Each output requires a finished product and semi-finished input'; END IF;
   v_product:=(v_out->>'finished_good_id')::uuid;
   v_input:=(v_out->>'input_product_id')::uuid;
   IF NOT(v_input=ANY(v_groups_seen)) THEN RAISE EXCEPTION 'Finished product has no measured input group'; END IF;
   SELECT spec_thickness INTO v_out_micron FROM public.finished_goods
     WHERE id=v_product AND stage='finished';
   IF NOT FOUND THEN RAISE EXCEPTION 'Invalid finished product'; END IF;
   SELECT spec_thickness INTO v_in_micron FROM public.finished_goods WHERE id=v_input;
   IF v_out_micron IS NOT NULL AND v_in_micron IS NOT NULL
      AND abs(v_out_micron-v_in_micron)>0.1 THEN
     RAISE EXCEPTION 'Finished product micron must match semi-finished input'; END IF;
 END LOOP;

 INSERT INTO public.conversion_activity_logs(run_date,machine_id,shift,operator_name,machine_parameters,
  qc_status,qc_checks,waste_kg,remarks,created_by)
 VALUES(p_run_date,p_machine_id,p_shift,trim(p_operator_name),nullif(trim(p_machine_parameters),''),
  p_qc_status,nullif(trim(p_qc_checks),''),p_waste_kg,nullif(trim(p_remarks),''),auth.uid())
 RETURNING id INTO v_id;

 -- Lock and deduct physical source rolls in a deterministic product/roll order.
 -- Partial roll consumption leaves the roll available. Fully spent rolls reduce
 -- roll-counted aggregate stock by one and record one stock movement.
 FOR v_group IN SELECT value FROM jsonb_array_elements(p_input_groups) AS g(value)
  ORDER BY value->>'input_product_id' LOOP
   v_input:=(v_group->>'input_product_id')::uuid;
   v_amount:=(v_group->>'consumed_weight_kg')::numeric;
   SELECT spec_thickness INTO v_in_micron FROM public.finished_goods WHERE id=v_input;
   INSERT INTO public.conversion_activity_input_groups(activity_id,input_product_id,consumed_weight_kg)
    VALUES(v_id,v_input,v_amount) RETURNING id INTO v_group_id;
   v_left:=v_amount;
   FOR v_roll IN SELECT id,weight_kg,micron FROM public.product_rolls
     WHERE finished_good_id=v_input AND status='available' AND weight_kg>0
     ORDER BY created_at,id FOR UPDATE LOOP
     IF v_left<=0 THEN EXIT; END IF;
     IF v_roll.micron IS NOT NULL AND v_in_micron IS NOT NULL
       AND abs(v_roll.micron-v_in_micron)>0.1 THEN CONTINUE; END IF;
     v_use:=least(v_roll.weight_kg,v_left);
     UPDATE public.product_rolls SET weight_kg=weight_kg-v_use,
       status=CASE WHEN v_use=v_roll.weight_kg THEN 'consumed'::public.roll_status
                   ELSE 'available'::public.roll_status END
       WHERE id=v_roll.id;
     INSERT INTO public.conversion_activity_input_rolls(group_id,input_roll_id,consumed_weight_kg)
      VALUES(v_group_id,v_roll.id,v_use);
     IF v_use=v_roll.weight_kg THEN
       UPDATE public.finished_goods SET current_stock=current_stock-1
         WHERE id=v_input AND current_stock>=1;
       IF NOT FOUND THEN RAISE EXCEPTION 'Semi-finished roll count is out of sync'; END IF;
       PERFORM public.record_stock_movement('finished',v_input,'out'::public.stock_movement_type,
         1,'production_run'::public.stock_source,v_id,'Conversion activity input roll depleted');
     END IF;
     v_left:=v_left-v_use;
   END LOOP;
   IF v_left>0 THEN
     RAISE EXCEPTION 'Insufficient available semi-finished roll weight for input material %. Missing % kg',v_input,v_left;
   END IF;
 END LOOP;

 FOR v_out IN SELECT value FROM jsonb_array_elements(p_outputs) LOOP
   v_input:=(v_out->>'input_product_id')::uuid;
   SELECT id INTO v_group_id FROM public.conversion_activity_input_groups
     WHERE activity_id=v_id AND input_product_id=v_input;
   INSERT INTO public.conversion_activity_outputs(activity_id,finished_good_id,input_product_id,input_group_id)
     VALUES(v_id,(v_out->>'finished_good_id')::uuid,v_input,v_group_id);
 END LOOP;
 RETURN v_id;
END; $$;
REVOKE ALL ON FUNCTION public.record_conversion_activity(date,uuid,text,text,jsonb,text,text,text,numeric,text,jsonb) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.record_conversion_activity(date,uuid,text,text,jsonb,text,text,text,numeric,text,jsonb) TO authenticated;
NOTIFY pgrst, 'reload schema';
