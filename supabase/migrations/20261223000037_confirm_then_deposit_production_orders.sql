-- 037: Make-to-order flow. Customers order BEFORE production so the factory knows what to make.
--
--   customer requests  ->  admin/sales CONFIRMS (no money needed yet)
--   customer pays >= 50% deposit (only possible AFTER confirmation)
--   the payment VALIDATES the order: status confirmed -> in_production
--   production queue shows validated orders; rolls are allocated; dispatch; balance.
--
-- Replaces the 026 rule "deposit before confirmation" and re-enables the request
-- RPC that 033 disabled. Existing orders and payments are not deleted.

ALTER TABLE public.orders ADD COLUMN IF NOT EXISTS production_validated_at timestamptz;

-- 1. Customer request: 50% deposit is now ALWAYS required (the old 5-roll free tier is gone).
CREATE OR REPLACE FUNCTION public.customer_request_production_order(
  p_finished_good uuid,p_roll_count integer,p_delivery_date date,p_notes text,p_micron numeric
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=public,pg_temp AS $$
DECLARE v_customer uuid; v_price numeric; v_micron numeric; v_min numeric; v_max numeric; v_order uuid;
BEGIN
  IF auth.uid() IS NULL OR public.get_user_role()<>'customer' THEN
    RAISE EXCEPTION 'Customer login required' USING ERRCODE='42501'; END IF;
  SELECT c.id INTO v_customer FROM public.customers c
    WHERE c.owner_profile_id=auth.uid() AND c.approval_status='approved';
  IF v_customer IS NULL THEN RAISE EXCEPTION 'Your company account must be approved'; END IF;
  IF p_roll_count IS NULL OR p_roll_count NOT BETWEEN 5 AND 1000 THEN
    RAISE EXCEPTION 'Minimum production order: 5 rolls (100 kg)'; END IF;
  IF p_delivery_date IS NOT NULL AND p_delivery_date<CURRENT_DATE THEN
    RAISE EXCEPTION 'Delivery date cannot be in the past'; END IF;
  SELECT fg.unit_price,fg.spec_thickness,fg.spec_thickness_min,fg.spec_thickness_max
    INTO v_price,v_micron,v_min,v_max
    FROM public.finished_goods fg
    WHERE fg.id=p_finished_good AND fg.customer_id=v_customer
      AND fg.unit='rolls' AND fg.customer_orderable
      AND fg.unit_price IS NOT NULL AND fg.unit_price>0
    FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Select an authorized branded roll product with a valid price'; END IF;
  v_micron:=COALESCE(p_micron,v_micron);
  IF v_micron IS NULL OR v_micron<=0
    OR (v_min IS NOT NULL AND v_micron<v_min)
    OR (v_max IS NOT NULL AND v_micron>v_max) THEN
    RAISE EXCEPTION 'Enter a valid micron thickness within the permitted product range'; END IF;
  IF EXISTS(SELECT 1 FROM public.product_rolls pr
      WHERE pr.finished_good_id=p_finished_good AND pr.status='available') THEN
    RAISE EXCEPTION 'This product has available stock. Order the physical rolls from My Stock';
  END IF;
  INSERT INTO public.orders(customer_id,delivery_date,notes,created_by,status,
    fulfillment_mode,production_rolls_requested,production_target_kg)
  VALUES(v_customer,p_delivery_date,NULLIF(left(trim(coalesce(p_notes,'')),1000),''),
    auth.uid(),'pending','made_to_order',p_roll_count,p_roll_count*20)
  RETURNING id INTO v_order;
  PERFORM set_config('app.roll_order','on',true);
  PERFORM set_config('app.production_request_insert','on',true);
  INSERT INTO public.order_items(order_id,finished_good_id,quantity,unit_price,specified_micron)
    VALUES(v_order,p_finished_good,p_roll_count*20,v_price,v_micron);
  PERFORM set_config('app.production_request_insert','off',true);
  PERFORM set_config('app.roll_order','off',true);
  UPDATE public.orders o SET deposit_required=CEIL(o.total*50)/100 WHERE o.id=v_order;
  RETURN v_order;
END; $$;
REVOKE ALL ON FUNCTION public.customer_request_production_order(uuid,integer,date,text,numeric) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.customer_request_production_order(uuid,integer,date,text,numeric) TO authenticated;

-- 2. Transition guard: confirmation no longer needs money. Production starts only once the deposit is in.
CREATE OR REPLACE FUNCTION public.guard_order_transition()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=public,pg_temp AS $$
DECLARE v_rolls bigint; v_weight numeric;
BEGIN
  IF NEW.customer_id<>OLD.customer_id OR NEW.fulfillment_mode<>OLD.fulfillment_mode
      OR NEW.production_rolls_requested IS DISTINCT FROM OLD.production_rolls_requested
      OR NEW.production_target_kg IS DISTINCT FROM OLD.production_target_kg THEN
    RAISE EXCEPTION 'Order ownership and production specification are immutable'; END IF;
  IF OLD.fulfillment_mode='made_to_order' AND NEW.total<>OLD.total
    AND current_setting('app.production_request_insert',true) IS DISTINCT FROM 'on' THEN
    RAISE EXCEPTION 'Production quote cannot be changed'; END IF;
  IF NEW.status<>OLD.status AND NOT (
    (OLD.status='pending' AND NEW.status IN ('confirmed','cancelled')) OR
    (OLD.status='confirmed' AND NEW.status IN ('in_production','dispatched','cancelled')) OR
    (OLD.status='in_production' AND NEW.status IN ('dispatched','cancelled')) OR
    (OLD.status='dispatched' AND NEW.status='delivered') OR
    (OLD.status='paid' AND NEW.status IN ('dispatched','delivered'))
  ) THEN RAISE EXCEPTION 'Illegal order transition: % -> %',OLD.status,NEW.status; END IF;
  IF NEW.status='confirmed' AND OLD.status='pending'
     AND NOT EXISTS(SELECT 1 FROM public.order_items WHERE order_id=NEW.id) THEN
    RAISE EXCEPTION 'Cannot confirm an empty order'; END IF;
  IF NEW.status='in_production' AND OLD.status<>'in_production'
     AND OLD.fulfillment_mode='made_to_order' AND NEW.amount_paid<NEW.deposit_required THEN
    RAISE EXCEPTION 'The 50%% deposit must be paid before production starts'; END IF;
  IF NEW.status='dispatched' AND OLD.status<>'dispatched'
      AND NEW.fulfillment_mode='made_to_order' THEN
    IF NEW.amount_paid<NEW.deposit_required THEN
      RAISE EXCEPTION 'The 50%% deposit must be paid before dispatch'; END IF;
    SELECT COUNT(*),COALESCE(SUM(pr.weight_kg),0) INTO v_rolls,v_weight
    FROM public.product_rolls pr JOIN public.order_items oi ON oi.id=pr.order_item_id
    WHERE oi.order_id=NEW.id AND pr.status='sold';
    IF v_rolls<>NEW.production_rolls_requested OR v_weight<NEW.production_target_kg THEN
      RAISE EXCEPTION 'Allocate the requested physical rolls (at least % kg) before dispatch',NEW.production_target_kg;
    END IF;
  END IF;
  IF NEW.delivery_status<>OLD.delivery_status AND NOT (
    (OLD.delivery_status='pending' AND NEW.delivery_status='dispatched' AND NEW.status IN ('dispatched','paid')) OR
    (OLD.delivery_status='dispatched' AND NEW.delivery_status='delivered' AND NEW.status IN ('delivered','paid'))
  ) THEN RAISE EXCEPTION 'Illegal delivery transition'; END IF;
  IF NEW.status IN ('pending','cancelled') AND NEW.delivery_status<>'pending' THEN
    RAISE EXCEPTION 'Pending/cancelled orders cannot be dispatched'; END IF;
  IF NEW.status='cancelled' AND OLD.status<>'cancelled' AND OLD.amount_paid>0 THEN
    RAISE EXCEPTION 'Refund all payments before cancellation'; END IF;
  RETURN NEW;
END; $$;

-- 3. Payment validates the confirmed order: once paid >= deposit, confirmed -> in_production.
CREATE OR REPLACE FUNCTION public.process_payment()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=public,pg_temp AS $$
DECLARE v_order public.orders%ROWTYPE; v_validate boolean;
BEGIN
  SELECT * INTO v_order FROM public.orders WHERE id=NEW.order_id FOR UPDATE;
  IF NOT FOUND OR v_order.status IN ('pending','cancelled') THEN
    RAISE EXCEPTION 'Order cannot accept payments at this stage'; END IF;
  IF NEW.amount>v_order.balance_due THEN RAISE EXCEPTION 'Payment exceeds outstanding balance'; END IF;
  v_validate := v_order.fulfillment_mode='made_to_order' AND v_order.status='confirmed'
    AND v_order.deposit_required>0 AND v_order.amount_paid+NEW.amount>=v_order.deposit_required;
  UPDATE public.orders SET amount_paid=amount_paid+NEW.amount,
    payment_status=CASE WHEN amount_paid+NEW.amount>=total THEN 'paid' ELSE 'partial' END,
    status=CASE WHEN v_validate THEN 'in_production'::order_status ELSE status END,
    production_validated_at=CASE WHEN v_validate THEN now() ELSE production_validated_at END
  WHERE id=NEW.order_id;
  RETURN NEW;
END; $$;

-- 4. Confirmation: nothing is debited for made-to-order. Legacy orders whose deposit was
--    already paid under the old flow are validated at confirmation.
CREATE OR REPLACE FUNCTION public.process_order_confirmation()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=public,pg_temp AS $$
DECLARE v_item record; v_stock numeric; v_qty numeric;
BEGIN
  IF OLD.status='pending' AND NEW.status='confirmed' THEN
    NEW.confirmed_at=now();
    IF NEW.fulfillment_mode='made_to_order' THEN
      IF NEW.deposit_required>0 AND NEW.amount_paid>=NEW.deposit_required THEN
        NEW.status='in_production'; NEW.production_validated_at=now(); END IF;
      RETURN NEW;
    END IF;
    FOR v_item IN SELECT oi.id,oi.finished_good_id,oi.quantity,fg.unit,fg.product_name,
      (SELECT COUNT(*) FROM public.product_rolls pr WHERE pr.order_item_id=oi.id AND pr.status='reserved') AS roll_count
      FROM public.order_items oi JOIN public.finished_goods fg ON fg.id=oi.finished_good_id
      WHERE oi.order_id=NEW.id ORDER BY oi.finished_good_id LOOP
      IF v_item.unit='rolls' AND v_item.roll_count=0 THEN
        RAISE EXCEPTION 'Roll product % has no allocated physical rolls',v_item.product_name; END IF;
      v_qty:=CASE WHEN v_item.unit='rolls' THEN v_item.roll_count ELSE v_item.quantity END;
      SELECT current_stock INTO v_stock FROM public.finished_goods WHERE id=v_item.finished_good_id FOR UPDATE;
      IF v_stock<v_qty THEN RAISE EXCEPTION 'Insufficient stock for %',v_item.product_name; END IF;
      UPDATE public.finished_goods SET current_stock=current_stock-v_qty WHERE id=v_item.finished_good_id;
      PERFORM public.record_stock_movement('finished',v_item.finished_good_id,'out',v_qty,
        'sale',NEW.id,'Order confirmed: '||NEW.order_number);
    END LOOP;
  END IF;
  RETURN NEW;
END; $$;

-- 5. Paystack settlement: a deposit is accepted only on a CONFIRMED production order, and only
--    for exactly the remaining deposit. Other payments follow the old rules.
CREATE OR REPLACE FUNCTION public.settle_verified_paystack(p_reference text,p_provider_id text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=public,pg_temp AS $$
DECLARE v_attempt public.payment_attempts%ROWTYPE; v_order public.orders%ROWTYPE;
BEGIN
  IF auth.role() IS DISTINCT FROM 'service_role' THEN RAISE EXCEPTION 'Service role required'; END IF;
  SELECT * INTO v_attempt FROM public.payment_attempts WHERE reference=p_reference FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Unknown payment attempt'; END IF;
  IF v_attempt.status='paid' THEN
    IF v_attempt.provider_transaction_id=p_provider_id THEN RETURN FALSE; END IF;
    RAISE EXCEPTION 'Payment reference has conflicting provider transaction';
  END IF;
  SELECT * INTO v_order FROM public.orders WHERE id=v_attempt.order_id FOR UPDATE;
  IF v_order.status IN ('pending','cancelled') OR v_order.balance_due<v_attempt.amount THEN
    RAISE EXCEPTION 'Order not eligible for settlement'; END IF;
  IF v_attempt.payment_kind='deposit' AND NOT (
      v_order.fulfillment_mode='made_to_order' AND v_order.status='confirmed'
      AND v_order.deposit_required>v_order.amount_paid
      AND v_attempt.amount=v_order.deposit_required-v_order.amount_paid) THEN
    RAISE EXCEPTION 'This order cannot accept a deposit payment'; END IF;
  UPDATE public.payment_attempts
    SET status='paid',provider_transaction_id=p_provider_id,settled_at=now()
    WHERE id=v_attempt.id;
  INSERT INTO public.payments(order_id,amount,payment_method,paystack_reference,notes)
    VALUES(v_attempt.order_id,v_attempt.amount,'paystack',p_reference,
      'Verified Paystack '||v_attempt.payment_kind||' payment '||p_provider_id);
  RETURN TRUE;
END; $$;
REVOKE ALL ON FUNCTION public.settle_verified_paystack(text,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.settle_verified_paystack(text,text) TO service_role;

-- 6. Rolls can be allocated only to a VALIDATED (deposit-paid) production order.
CREATE OR REPLACE FUNCTION public.allocate_production_order_rolls(p_order uuid,p_roll_ids uuid[])
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=public,pg_temp AS $$
DECLARE v_order public.orders%ROWTYPE; v_line public.order_items%ROWTYPE;
        v_count integer; v_weight numeric; v_stock numeric;
BEGIN
  IF auth.uid() IS NULL OR public.get_user_role() NOT IN ('admin','sales_staff') THEN
    RAISE EXCEPTION 'Sales permission required' USING ERRCODE='42501'; END IF;
  SELECT * INTO v_order FROM public.orders WHERE id=p_order FOR UPDATE;
  IF NOT FOUND OR v_order.fulfillment_mode<>'made_to_order' OR v_order.status<>'in_production' THEN
    RAISE EXCEPTION 'The order must be confirmed and its 50%% deposit paid before rolls are allocated'; END IF;
  SELECT * INTO v_line FROM public.order_items WHERE order_id=p_order;
  IF NOT FOUND THEN RAISE EXCEPTION 'Order line not found'; END IF;
  IF EXISTS(SELECT 1 FROM public.product_rolls WHERE order_item_id=v_line.id) THEN
    RAISE EXCEPTION 'Rolls are already allocated to this order'; END IF;
  IF p_roll_ids IS NULL OR cardinality(p_roll_ids)<>v_order.production_rolls_requested
    OR (SELECT COUNT(DISTINCT r) FROM unnest(p_roll_ids) r)<>cardinality(p_roll_ids) THEN
    RAISE EXCEPTION 'Select exactly % different rolls',v_order.production_rolls_requested;
  END IF;
  SELECT COUNT(*),COALESCE(SUM(pr.weight_kg),0) INTO v_count,v_weight
  FROM (SELECT * FROM public.product_rolls WHERE id=ANY(p_roll_ids)
        ORDER BY id FOR UPDATE) pr
  WHERE pr.finished_good_id=v_line.finished_good_id AND pr.status='available';
  IF v_count<>v_order.production_rolls_requested OR v_weight<v_order.production_target_kg THEN
    RAISE EXCEPTION 'Selected rolls must be available and total at least % kg',v_order.production_target_kg;
  END IF;
  SELECT current_stock INTO v_stock FROM public.finished_goods WHERE id=v_line.finished_good_id FOR UPDATE;
  IF v_stock<v_count THEN RAISE EXCEPTION 'Insufficient aggregate inventory; reconcile stock'; END IF;
  UPDATE public.product_rolls SET order_item_id=v_line.id,status='sold' WHERE id=ANY(p_roll_ids);
  UPDATE public.finished_goods SET current_stock=current_stock-v_count WHERE id=v_line.finished_good_id;
  PERFORM public.record_stock_movement('finished',v_line.finished_good_id,'out',v_count,
     'sale',p_order,'Made-to-order physical rolls allocated');
END; $$;
REVOKE ALL ON FUNCTION public.allocate_production_order_rolls(uuid,uuid[]) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.allocate_production_order_rolls(uuid,uuid[]) TO authenticated;

-- 7. Customer message on confirmation: say what happens next for production orders.
CREATE OR REPLACE FUNCTION public.notify_customer_on_order_confirmed()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE v_owner uuid; v_msg text;
BEGIN
  IF NEW.status IN ('confirmed','in_production') AND OLD.status='pending' THEN
    SELECT owner_profile_id INTO v_owner FROM public.customers WHERE id=NEW.customer_id;
    IF v_owner IS NOT NULL THEN
      v_msg:=CASE WHEN NEW.fulfillment_mode='made_to_order' AND NEW.status='confirmed'
        THEN 'Your production order '||NEW.order_number||' is confirmed. Pay the 50% deposit (GHS '
             ||to_char(NEW.deposit_required,'FM999999990.00')||') to start production.'
        ELSE 'Your order '||NEW.order_number||' has been confirmed.' END;
      INSERT INTO public.notifications(profile_id,type,title,message,order_id)
      VALUES(v_owner,'order_confirmed','Order Confirmed',v_msg,NEW.id);
    END IF;
  ELSIF NEW.status='in_production' AND OLD.status='confirmed' AND NEW.fulfillment_mode='made_to_order' THEN
    SELECT owner_profile_id INTO v_owner FROM public.customers WHERE id=NEW.customer_id;
    IF v_owner IS NOT NULL THEN
      INSERT INTO public.notifications(profile_id,type,title,message,order_id)
      VALUES(v_owner,'order_confirmed','Production Started',
        'Deposit received for '||NEW.order_number||'. Your order is now in the production queue.',NEW.id);
    END IF;
  END IF;
  RETURN NEW;
END; $$;

-- 8. Production queue: what must be made for validated orders (read-only, staff roles).
CREATE OR REPLACE FUNCTION public.production_queue()
RETURNS TABLE(order_id uuid,order_number text,customer_name text,product_name text,finished_good_id uuid,
  rolls_requested integer,target_kg numeric,micron numeric,delivery_date date,
  validated_at timestamptz,rolls_allocated bigint)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=public,pg_temp AS $$
BEGIN
  IF auth.uid() IS NULL OR public.get_user_role() NOT IN ('admin','sales_staff','production_supervisor','staff') THEN
    RAISE EXCEPTION 'Staff login required' USING ERRCODE='42501'; END IF;
  RETURN QUERY
  SELECT o.id,o.order_number,COALESCE(c.business_name,c.name),fg.product_name,fg.id,
    o.production_rolls_requested,o.production_target_kg,oi.specified_micron,o.delivery_date,
    o.production_validated_at,
    (SELECT COUNT(*) FROM public.product_rolls pr WHERE pr.order_item_id=oi.id AND pr.status='sold')
  FROM public.orders o
  JOIN public.customers c ON c.id=o.customer_id
  JOIN public.order_items oi ON oi.order_id=o.id
  JOIN public.finished_goods fg ON fg.id=oi.finished_good_id
  WHERE o.fulfillment_mode='made_to_order' AND o.status='in_production'
  ORDER BY o.delivery_date NULLS LAST,o.production_validated_at;
END; $$;
REVOKE ALL ON FUNCTION public.production_queue() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.production_queue() TO authenticated;

-- 9. Data fix: confirmed production orders already covered by their deposit (or needing none) enter the queue.
UPDATE public.orders SET status='in_production',production_validated_at=COALESCE(production_validated_at,now())
 WHERE fulfillment_mode='made_to_order' AND status='confirmed' AND amount_paid>=deposit_required;

NOTIFY pgrst, 'reload schema';
