-- 033: Retire online made-to-order requests, add complaints and inventory-neutral production activity logs.
-- Historical orders, payments and production runs are retained unchanged.

-- Disable the old RPC even if earlier grants existed. Do not remove historical order records.
CREATE OR REPLACE FUNCTION public.customer_request_production_order(
 p_finished_good uuid,p_roll_count integer,p_delivery_date date,p_notes text,p_micron numeric
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
 RAISE EXCEPTION 'Customer production requests are no longer available. Purchase products in stock or contact Purifa Ventures.' USING ERRCODE='42501';
END; $$;
REVOKE ALL ON FUNCTION public.customer_request_production_order(uuid,integer,date,text,numeric) FROM PUBLIC,anon,authenticated;

CREATE TABLE IF NOT EXISTS public.customer_complaints (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 customer_id uuid NOT NULL REFERENCES public.customers(id) ON DELETE RESTRICT,
 subject text NOT NULL CHECK (char_length(trim(subject)) BETWEEN 3 AND 160),
 message text NOT NULL CHECK (char_length(trim(message)) BETWEEN 5 AND 4000),
 status text NOT NULL DEFAULT 'open' CHECK (status IN ('open','addressed')),
 admin_response text CHECK (admin_response IS NULL OR char_length(admin_response) <= 4000),
 addressed_by uuid REFERENCES public.profiles(id),
 addressed_at timestamptz,
 created_at timestamptz NOT NULL DEFAULT now(),
 updated_at timestamptz NOT NULL DEFAULT now(),
 CONSTRAINT complaint_addressed_consistency CHECK ((status='open' AND addressed_at IS NULL AND addressed_by IS NULL) OR (status='addressed' AND addressed_at IS NOT NULL AND addressed_by IS NOT NULL AND admin_response IS NOT NULL))
);
CREATE INDEX IF NOT EXISTS customer_complaints_customer_created_idx ON public.customer_complaints(customer_id,created_at DESC);
CREATE INDEX IF NOT EXISTS customer_complaints_status_idx ON public.customer_complaints(status,created_at DESC);
ALTER TABLE public.customer_complaints ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.customer_complaints FROM PUBLIC,anon;
GRANT SELECT ON public.customer_complaints TO authenticated;
DROP POLICY IF EXISTS "Customers read own complaints" ON public.customer_complaints;
CREATE POLICY "Customers read own complaints" ON public.customer_complaints FOR SELECT TO authenticated
 USING (EXISTS (SELECT 1 FROM public.customers c WHERE c.id=customer_id AND c.owner_profile_id=auth.uid()));
DROP POLICY IF EXISTS "Admin read complaints" ON public.customer_complaints;
CREATE POLICY "Admin read complaints" ON public.customer_complaints FOR SELECT TO authenticated
 USING (public.get_user_role()='admin');

CREATE OR REPLACE FUNCTION public.customer_submit_complaint(p_subject text,p_message text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_customer uuid;v_id uuid;
BEGIN
 IF auth.uid() IS NULL OR public.get_user_role()<>'customer' THEN RAISE EXCEPTION 'Customer login required' USING ERRCODE='42501'; END IF;
 SELECT id INTO v_customer FROM public.customers WHERE owner_profile_id=auth.uid() AND approval_status='approved';
 IF v_customer IS NULL THEN RAISE EXCEPTION 'Customer approval required' USING ERRCODE='42501'; END IF;
 IF char_length(trim(coalesce(p_subject,''))) NOT BETWEEN 3 AND 160 OR char_length(trim(coalesce(p_message,''))) NOT BETWEEN 5 AND 4000 THEN
  RAISE EXCEPTION 'Complaint subject or message length is invalid'; END IF;
 INSERT INTO public.customer_complaints(customer_id,subject,message) VALUES(v_customer,trim(p_subject),trim(p_message)) RETURNING id INTO v_id;
 RETURN v_id;
END; $$;
REVOKE ALL ON FUNCTION public.customer_submit_complaint(text,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.customer_submit_complaint(text,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.admin_address_customer_complaint(p_complaint_id uuid,p_response text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
 IF auth.uid() IS NULL OR public.get_user_role()<>'admin' THEN RAISE EXCEPTION 'Administrator required' USING ERRCODE='42501'; END IF;
 IF length(trim(coalesce(p_response,''))) NOT BETWEEN 2 AND 4000 THEN RAISE EXCEPTION 'Provide a response (2 to 4000 characters)'; END IF;
 UPDATE public.customer_complaints SET status='addressed',admin_response=trim(p_response),addressed_by=auth.uid(),addressed_at=now(),updated_at=now()
 WHERE id=p_complaint_id AND status='open';
 IF NOT FOUND THEN RAISE EXCEPTION 'Complaint not found or already addressed'; END IF;
END; $$;
REVOKE ALL ON FUNCTION public.admin_address_customer_complaint(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.admin_address_customer_complaint(uuid,text) TO authenticated;

-- A separate, inventory-neutral operational log avoids fake consumption quantities.
CREATE TABLE IF NOT EXISTS public.conversion_activity_logs (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 run_date date NOT NULL,
 machine_id uuid NOT NULL REFERENCES public.machines(id),
 shift text NOT NULL CHECK (shift IN ('morning','afternoon','night')),
 operator_name text NOT NULL CHECK (length(trim(operator_name)) BETWEEN 2 AND 160),
 machine_parameters text,
 qc_status text NOT NULL CHECK (qc_status IN ('pass','attention','fail')),
 qc_checks text,
 waste_kg numeric(12,2) NOT NULL DEFAULT 0 CHECK (waste_kg >= 0),
 remarks text,
 created_by uuid NOT NULL REFERENCES public.profiles(id),
 created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS public.conversion_activity_outputs (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 activity_id uuid NOT NULL REFERENCES public.conversion_activity_logs(id) ON DELETE CASCADE,
 finished_good_id uuid NOT NULL REFERENCES public.finished_goods(id),
 input_product_id uuid NOT NULL REFERENCES public.finished_goods(id)
);
CREATE INDEX IF NOT EXISTS conversion_activity_logs_run_date_idx ON public.conversion_activity_logs(run_date DESC);
CREATE INDEX IF NOT EXISTS conversion_activity_outputs_log_idx ON public.conversion_activity_outputs(activity_id);
ALTER TABLE public.conversion_activity_logs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.conversion_activity_outputs ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.conversion_activity_logs, public.conversion_activity_outputs FROM PUBLIC,anon;
GRANT SELECT ON public.conversion_activity_logs, public.conversion_activity_outputs TO authenticated;
DROP POLICY IF EXISTS "Production staff read activity logs" ON public.conversion_activity_logs;
CREATE POLICY "Production staff read activity logs" ON public.conversion_activity_logs FOR SELECT TO authenticated
 USING (public.get_user_role() IN ('admin','production_supervisor'));
DROP POLICY IF EXISTS "Production staff read activity outputs" ON public.conversion_activity_outputs;
CREATE POLICY "Production staff read activity outputs" ON public.conversion_activity_outputs FOR SELECT TO authenticated
 USING (public.get_user_role() IN ('admin','production_supervisor'));

CREATE OR REPLACE FUNCTION public.record_conversion_activity(
 p_run_date date,p_machine_id uuid,p_shift text,p_operator_name text,p_outputs jsonb,
 p_machine_parameters text,p_qc_status text,p_qc_checks text,p_waste_kg numeric,p_remarks text
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_id uuid; v_output jsonb; v_input uuid;v_product uuid;v_input_micron numeric;v_output_micron numeric;
BEGIN
 IF auth.uid() IS NULL OR public.get_user_role() NOT IN ('admin','production_supervisor') THEN
  RAISE EXCEPTION 'Production supervisor or admin required' USING ERRCODE='42501'; END IF;
 IF p_run_date IS NULL OR p_run_date > current_date + 1 OR p_run_date < current_date - 3660 OR p_shift NOT IN ('morning','afternoon','night')
 OR char_length(trim(coalesce(p_operator_name,''))) NOT BETWEEN 2 AND 160
 OR p_qc_status NOT IN ('pass','attention','fail')
 OR p_waste_kg IS NULL OR p_waste_kg < 0 OR p_waste_kg > 1000000
 OR p_outputs IS NULL OR jsonb_typeof(p_outputs)<>'array' OR jsonb_array_length(p_outputs) NOT BETWEEN 1 AND 20
 THEN RAISE EXCEPTION 'Invalid production log details'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.machines WHERE id=p_machine_id AND stage='conversion' AND is_active) THEN
  RAISE EXCEPTION 'Select an active conversion machine'; END IF;
 IF length(coalesce(p_machine_parameters,''))>4000 OR length(coalesce(p_qc_checks,''))>4000 OR length(coalesce(p_remarks,''))>4000 THEN
  RAISE EXCEPTION 'Production text field too long'; END IF;
 -- The function owns all inserts so a user cannot alter recorded QC or associations directly.
 INSERT INTO public.conversion_activity_logs(run_date,machine_id,shift,operator_name,machine_parameters,qc_status,qc_checks,waste_kg,remarks,created_by)
 VALUES(p_run_date,p_machine_id,p_shift,trim(p_operator_name),nullif(trim(p_machine_parameters),''),p_qc_status,nullif(trim(p_qc_checks),''),p_waste_kg,nullif(trim(p_remarks),''),auth.uid()) RETURNING id INTO v_id;
 FOR v_output IN SELECT value FROM jsonb_array_elements(p_outputs) LOOP
  IF jsonb_typeof(v_output)<>'object' OR v_output->>'finished_good_id' IS NULL OR v_output->>'input_product_id' IS NULL THEN
   RAISE EXCEPTION 'Each output requires a finished product and semi-finished input'; END IF;
  v_product := (v_output->>'finished_good_id')::uuid;
  v_input := (v_output->>'input_product_id')::uuid;
  SELECT spec_thickness INTO v_output_micron FROM public.finished_goods WHERE id=v_product AND stage='finished';
  IF NOT FOUND THEN RAISE EXCEPTION 'Invalid finished output product'; END IF;
  SELECT spec_thickness INTO v_input_micron FROM public.finished_goods WHERE id=v_input AND stage='semi_finished';
  IF NOT FOUND THEN RAISE EXCEPTION 'Invalid semi-finished input product'; END IF;
  IF v_output_micron IS NOT NULL AND v_input_micron IS NOT NULL AND abs(v_output_micron-v_input_micron)>0.1 THEN
   RAISE EXCEPTION 'Input and output micron specifications do not match'; END IF;
  INSERT INTO public.conversion_activity_outputs(activity_id,finished_good_id,input_product_id) VALUES(v_id,v_product,v_input);
 END LOOP;
 RETURN v_id;
END; $$;
REVOKE ALL ON FUNCTION public.record_conversion_activity(date,uuid,text,text,jsonb,text,text,text,numeric,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.record_conversion_activity(date,uuid,text,text,jsonb,text,text,text,numeric,text) TO authenticated;
NOTIFY pgrst, 'reload schema';
