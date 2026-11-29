-- v142 B02 candidate only: original supplier payment; successful top-up amounts preserved.
BEGIN;
DO $guard$ BEGIN
IF md5(pg_get_functiondef('owner_data.shop_edit_payment(jsonb)'::regprocedure)) IS DISTINCT FROM 'e0a9d1661a9b5dedcf262472d16af02b' THEN RAISE EXCEPTION 'Baseline function changed: shop_edit_payment'; END IF;
IF md5(pg_get_functiondef('owner_data.shop_edit_payment_state(uuid)'::regprocedure)) IS DISTINCT FROM '4e8679523dd984e7acbf4c08ae2b14e7' THEN RAISE EXCEPTION 'Baseline function changed: shop_edit_payment_state'; END IF;
END $guard$;
CREATE OR REPLACE FUNCTION owner_data.shop_edit_payment(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE pid uuid:=(p->>'edit_payment_id')::uuid; s jsonb; z jsonb; m owner_data.shop_payment; d date; v_amount numeric; norm text; rr text; oid uuid; v_financial boolean; sid uuid; today date:=(now() AT TIME ZONE 'Asia/Kuala_Lumpur')::date;
BEGIN
 IF auth.uid() IS NULL OR NOT public.shop_is_manager() OR NOT coalesce((p->>'verified')::boolean,false) THEN RAISE EXCEPTION 'Verify actual payment correction';END IF;
 PERFORM 1 FROM owner_data.shop_wh_order WHERE id IN(SELECT order_id FROM owner_data.shop_wh_pay WHERE payment_id=pid) ORDER BY id FOR UPDATE;
 PERFORM 1 FROM owner_data.shop_payment WHERE id IN(SELECT payment_id FROM owner_data.shop_wh_pay WHERE order_id IN(SELECT order_id FROM owner_data.shop_wh_pay WHERE payment_id=pid)) ORDER BY id FOR UPDATE;
 SELECT id INTO sid FROM owner_data.shop_settle WHERE pay_id=pid AND voided_at IS NULL FOR UPDATE;
 IF sid IS NOT NULL THEN PERFORM 1 FROM owner_data.shop_topup WHERE settle_id=sid ORDER BY id FOR UPDATE;END IF;
 SELECT * INTO m FROM owner_data.shop_payment WHERE id=pid FOR UPDATE;
 s:=owner_data.shop_edit_payment_state(pid);
 IF p->>'expected_token' IS DISTINCT FROM s->>'token' THEN RAISE EXCEPTION 'Payment changed — reopen edit';END IF;
 d:=(p->>'date')::date;v_amount:=(p->>'amount')::numeric;norm:=owner_data.shop_payer(p->>'payer');rr:=nullif(btrim(coalesce(p->>'ref','')),'');
 IF rr IS NULL THEN rr:=m.ref;END IF;
 IF length(coalesce(rr,''))>80 THEN RAISE EXCEPTION 'Check payment reference';END IF;
 IF rr IS DISTINCT FROM m.ref AND EXISTS(SELECT 1 FROM owner_data.shop_wh_pay w JOIN owner_data.shop_wh_order o ON o.id=w.order_id JOIN owner_data.shop_wh_order k ON lower(btrim(k.supplier))=lower(btrim(o.supplier)) JOIN owner_data.shop_wh_pay x ON x.order_id=k.id JOIN owner_data.shop_payment mp ON mp.id=x.payment_id AND mp.voided_at IS NULL WHERE w.payment_id=pid AND x.payment_id<>pid AND lower(btrim(x.ref))=lower(rr)) THEN RAISE EXCEPTION 'Payment reference already recorded';END IF;
 v_financial:=d IS DISTINCT FROM m.paid_on OR v_amount IS DISTINCT FROM m.amount OR norm IS DISTINCT FROM (CASE WHEN m.source='PETTY' THEN 'PETTY' ELSE m.payer END);
 IF coalesce((s->>'supplier_settlement')::boolean,false) THEN
  IF v_amount IS DISTINCT FROM m.amount THEN RAISE EXCEPTION 'Supplier settlement amount must match original successful top-ups';END IF;
  IF v_financial AND ((s->>'restricted')::boolean OR norm IS NULL OR d IS NULL OR d>today OR d<(s->>'min_date')::date OR public.salary_month_locked(to_char(d,'YYYY-MM'))) THEN RAISE EXCEPTION 'Verify actual supplier payment and open payment date';END IF;
  IF v_financial THEN UPDATE owner_data.shop_payment SET paid_on=d,source=CASE WHEN norm='PETTY' THEN 'PETTY' ELSE 'MGMT' END,payer=nullif(norm,'PETTY'),ref=rr WHERE id=pid;
  ELSE UPDATE owner_data.shop_payment SET ref=rr WHERE id=pid;END IF;
  UPDATE owner_data.shop_settle SET paid_on=CASE WHEN v_financial THEN d ELSE paid_on END,ref=rr WHERE id=sid;
  z:=owner_data.shop_edit_payment_state(pid);
  RETURN jsonb_build_object('edit_payment_id',pid,'before',s->'snapshot','after',z->'snapshot');
 END IF;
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
DECLARE m owner_data.shop_payment; o owner_data.shop_wh_order; raw jsonb; links jsonb; related jsonb; oid uuid; cap numeric:=0; other_paid numeric:=0; protected_v boolean; labels text; settle owner_data.shop_settle; topups jsonb; latest date; total_v numeric;
BEGIN
 SELECT * INTO m FROM owner_data.shop_payment WHERE id=pid AND voided_at IS NULL;
 IF m.id IS NULL THEN RAISE EXCEPTION 'Original payment not found';END IF;
 SELECT coalesce(jsonb_agg(to_jsonb(w)||jsonb_build_object('order',to_jsonb(x)) ORDER BY w.order_id),'[]') INTO links FROM owner_data.shop_wh_pay w JOIN owner_data.shop_wh_order x ON x.id=w.order_id WHERE w.payment_id=pid;
 IF jsonb_array_length(links)=0 THEN
  IF m.purpose<>'SUPPLIER' OR (SELECT count(*) FROM owner_data.shop_settle s WHERE s.pay_id=pid AND s.voided_at IS NULL)<>1 THEN RAISE EXCEPTION 'Use original purchase or special expense for this payment';END IF;
  SELECT * INTO settle FROM owner_data.shop_settle WHERE pay_id=pid AND voided_at IS NULL;
  SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY t.id),'[]'),coalesce(sum(t.amount),0),max(t.done_on) INTO topups,total_v,latest FROM owner_data.shop_topup t WHERE t.settle_id=settle.id AND t.voided_at IS NULL;
  IF jsonb_array_length(topups)=0 OR total_v IS DISTINCT FROM settle.amount OR settle.amount IS DISTINCT FROM m.amount OR settle.paid_on IS DISTINCT FROM m.paid_on OR EXISTS(SELECT 1 FROM owner_data.shop_topup t WHERE t.settle_id=settle.id AND (t.voided_at IS NOT NULL OR t.method IS DISTINCT FROM 'SUPPLIER' OR t.supplier IS DISTINCT FROM settle.supplier OR t.pay_id IS NOT NULL)) THEN RAISE EXCEPTION 'Original supplier settlement needs reconciliation';END IF;
  protected_v:=coalesce(m.source NOT IN ('MGMT','PETTY') OR m.reimb_id IS NOT NULL OR owner_data.shop_reimbursed_amount(pid)>0 OR EXISTS(SELECT 1 FROM owner_data.shop_wh_refund WHERE payment_id=pid) OR EXISTS(SELECT 1 FROM owner_data.shop_refund_promise WHERE payment_id=pid) OR public.salary_month_locked(to_char(m.paid_on,'YYYY-MM')) OR EXISTS(SELECT 1 FROM owner_data.shop_topup t WHERE t.settle_id=settle.id AND public.salary_month_locked(to_char(t.done_on,'YYYY-MM'))),true);
  raw:=jsonb_build_object('payment',to_jsonb(m),'settlement',to_jsonb(settle),'topups',topups,'protected',protected_v);
  RETURN jsonb_build_object('token',md5(raw::text),'snapshot',raw,'label',m.label,'date',m.paid_on,'payer',CASE WHEN m.source='PETTY' THEN 'Petty Cash' ELSE m.payer END,'amount',m.amount,'ref',m.ref,'max_amount',m.amount,'restricted',protected_v,'amount_readonly',true,'supplier_settlement',true,'min_date',latest);
 END IF;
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
