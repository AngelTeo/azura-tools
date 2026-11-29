BEGIN;
CREATE OR REPLACE FUNCTION owner_data.shop_edit_payment(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE pid uuid:=(p->>'edit_payment_id')::uuid; s jsonb; z jsonb; m owner_data.shop_payment; d date; v_amount numeric; norm text; rr text; oid uuid; v_financial boolean; today date:=(now() AT TIME ZONE 'Asia/Kuala_Lumpur')::date;
BEGIN
 IF auth.uid() IS NULL OR NOT public.shop_is_manager() OR NOT coalesce((p->>'verified')::boolean,false) THEN RAISE EXCEPTION 'Verify actual payment correction';END IF;
 PERFORM 1 FROM owner_data.shop_wh_order WHERE id IN(SELECT order_id FROM owner_data.shop_wh_pay WHERE payment_id=pid) ORDER BY id FOR UPDATE;
 PERFORM 1 FROM owner_data.shop_payment WHERE id IN(SELECT payment_id FROM owner_data.shop_wh_pay WHERE order_id IN(SELECT order_id FROM owner_data.shop_wh_pay WHERE payment_id=pid)) ORDER BY id FOR UPDATE;
 SELECT * INTO m FROM owner_data.shop_payment WHERE id=pid FOR UPDATE;
 s:=owner_data.shop_edit_payment_state(pid);
 IF p->>'expected_token' IS DISTINCT FROM s->>'token' THEN RAISE EXCEPTION 'Payment changed — reopen edit';END IF;
 d:=(p->>'date')::date;v_amount:=(p->>'amount')::numeric;norm:=owner_data.shop_payer(p->>'payer');rr:=nullif(btrim(coalesce(p->>'ref','')),'');
 IF rr IS NULL THEN rr:=m.ref;END IF;
 IF length(coalesce(rr,''))>80 THEN RAISE EXCEPTION 'Check payment reference';END IF;
 IF rr IS DISTINCT FROM m.ref AND EXISTS(SELECT 1 FROM owner_data.shop_wh_pay w JOIN owner_data.shop_wh_order o ON o.id=w.order_id JOIN owner_data.shop_wh_order k ON lower(btrim(k.supplier))=lower(btrim(o.supplier)) JOIN owner_data.shop_wh_pay x ON x.order_id=k.id JOIN owner_data.shop_payment mp ON mp.id=x.payment_id AND mp.voided_at IS NULL WHERE w.payment_id=pid AND x.payment_id<>pid AND lower(btrim(x.ref))=lower(rr)) THEN RAISE EXCEPTION 'Payment reference already recorded';END IF;
 v_financial:=d IS DISTINCT FROM m.paid_on OR v_amount IS DISTINCT FROM m.amount OR norm IS DISTINCT FROM (CASE WHEN m.source='PETTY' THEN 'PETTY' ELSE m.payer END);
 IF v_financial THEN
  IF (s->>'restricted')::boolean THEN RAISE EXCEPTION 'Original payment is protected; only reference may be corrected';END IF;
  IF d IS NULL OR d>today OR public.salary_month_locked(to_char(d,'YYYY-MM')) OR EXISTS(SELECT 1 FROM owner_data.shop_wh_pay w JOIN owner_data.shop_wh_order o ON o.id=w.order_id WHERE w.payment_id=pid AND o.ordered_on>d) OR norm IS NULL OR v_amount IS NULL OR v_amount<=0 OR v_amount<>round(v_amount,2) OR v_amount>(s->>'max_amount')::numeric THEN RAISE EXCEPTION 'Verify actual payer, date and payment within outstanding receipt amount';END IF;
  UPDATE owner_data.shop_payment SET paid_on=d,amount=v_amount,payer=nullif(norm,'PETTY'),source=CASE WHEN norm='PETTY' THEN 'PETTY' ELSE 'MGMT' END,ref=rr WHERE id=pid;
 ELSE UPDATE owner_data.shop_payment SET ref=rr WHERE id=pid;END IF;
 IF rr IS NOT NULL AND rr IS DISTINCT FROM m.ref THEN UPDATE owner_data.shop_wh_pay SET ref=rr WHERE payment_id=pid;END IF;
 z:=owner_data.shop_edit_payment_state(pid);
 RETURN jsonb_build_object('edit_payment_id',pid,'before',s->'snapshot','after',z->'snapshot');
END; $function$;

CREATE OR REPLACE FUNCTION owner_data.shop_edit_payment_state(pid uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
DECLARE m owner_data.shop_payment; o owner_data.shop_wh_order; raw jsonb; links jsonb; related jsonb; oid uuid; cap numeric:=0; other_paid numeric:=0; protected_v boolean; labels text;
BEGIN
 SELECT * INTO m FROM owner_data.shop_payment WHERE id=pid AND voided_at IS NULL;
 IF m.id IS NULL THEN RAISE EXCEPTION 'Original payment not found';END IF;
 SELECT coalesce(jsonb_agg(to_jsonb(w)||jsonb_build_object('order',to_jsonb(x)) ORDER BY w.order_id),'[]') INTO links FROM owner_data.shop_wh_pay w JOIN owner_data.shop_wh_order x ON x.id=w.order_id WHERE w.payment_id=pid;
 IF jsonb_array_length(links)=0 THEN RAISE EXCEPTION 'Use original direct purchase or supplier settlement for this payment';END IF;
 oid:=(links->0->>'order_id')::uuid;
 SELECT * INTO o FROM owner_data.shop_wh_order WHERE id=oid;
 SELECT coalesce(sum(owner_data.shop_wh_order_payment_net(x.id,w.order_id)),0) INTO other_paid FROM owner_data.shop_wh_pay w JOIN owner_data.shop_payment x ON x.id=w.payment_id AND x.voided_at IS NULL WHERE w.order_id=oid AND x.id<>pid;
 SELECT coalesce(sum(qty*unit_cost),0)-owner_data.shop_wh_order_rebate(oid)-other_paid INTO cap FROM owner_data.shop_wh_receipt WHERE order_id=oid;
 SELECT coalesce(jsonb_agg(to_jsonb(w)||jsonb_build_object('payment',to_jsonb(x),'reimbursed',owner_data.shop_reimbursed_amount(x.id)) ORDER BY w.payment_id,w.order_id),'[]') INTO related FROM owner_data.shop_wh_pay w JOIN owner_data.shop_payment x ON x.id=w.payment_id WHERE w.order_id IN(SELECT order_id FROM owner_data.shop_wh_pay WHERE payment_id=pid);
 protected_v:=jsonb_array_length(links)<>1 OR o.receipt_group_id IS NOT NULL OR (links->0->>'allocated_amount') IS NOT NULL OR m.purpose<>'PURCHASE' OR m.reimb_id IS NOT NULL OR owner_data.shop_reimbursed_amount(pid)>0 OR EXISTS(SELECT 1 FROM owner_data.shop_wh_refund WHERE payment_id=pid) OR EXISTS(SELECT 1 FROM owner_data.shop_refund_promise WHERE payment_id=pid) OR owner_data.shop_wh_pending_refund(oid)>0 OR cap<m.amount OR public.salary_month_locked(to_char(m.paid_on,'YYYY-MM'));
 SELECT string_agg(DISTINCT x.item,' / ' ORDER BY x.item) INTO labels FROM owner_data.shop_wh_pay w JOIN owner_data.shop_wh_order x ON x.id=w.order_id WHERE w.payment_id=pid;
 raw:=jsonb_build_object('payment',to_jsonb(m),'links',links,'related_payments',related,'cap',cap,'other_paid',other_paid,'protected',protected_v);
 RETURN jsonb_build_object('token',md5(raw::text),'snapshot',raw,'label',labels,'date',m.paid_on,'payer',CASE WHEN m.source='PETTY' THEN 'Petty Cash' ELSE m.payer END,'amount',m.amount,'ref',m.ref,'max_amount',greatest(0,cap),'restricted',protected_v);
END; $function$;
COMMIT;
