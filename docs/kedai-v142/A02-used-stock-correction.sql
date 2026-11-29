-- v142 candidate A02. NOT applied. Simple stock batches with verified farm deliveries only.
BEGIN;
DO $guard$ BEGIN
IF md5(pg_get_functiondef('owner_data.shop_wh_edit_state(uuid)'::regprocedure)) IS DISTINCT FROM 'db01339dbcfad9c1eb5f4be7d8f3c6b2' THEN RAISE EXCEPTION 'Baseline function changed: shop_wh_edit_state'; END IF;
IF md5(pg_get_functiondef('owner_data.shop_wh_edit_stock(jsonb)'::regprocedure)) IS DISTINCT FROM '13ddfa0ba697956d95bf0dad2741b727' THEN RAISE EXCEPTION 'Baseline function changed: shop_wh_edit_stock'; END IF;
END $guard$;
CREATE OR REPLACE FUNCTION owner_data.shop_wh_edit_state(p_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
DECLARE b owner_data.shop_wh_batch; o owner_data.shop_wh_order; rc owner_data.shop_wh_receipt; pay owner_data.shop_payment; a jsonb; ps jsonb; v_reserved int; v_restricted boolean; v_payer_editable boolean; v_stock_editable boolean; v_issued int; raw jsonb; costs jsonb;
BEGIN
 SELECT * INTO b FROM owner_data.shop_wh_batch WHERE id=p_id;
 SELECT * INTO o FROM owner_data.shop_wh_order WHERE id=b.order_id;
 IF b.id IS NULL OR b.source<>'RECEIPT' OR o.id IS NULL OR NOT o.stock_order OR o.receipt_group_id IS NOT NULL OR o.request_id IS NOT NULL OR (SELECT count(*) FROM owner_data.shop_wh_receipt WHERE order_id=o.id)<>1 OR (SELECT count(*) FROM owner_data.shop_wh_batch WHERE order_id=o.id)<>1 THEN RAISE EXCEPTION 'Only a single original stock purchase can be edited here; review original receipt';END IF;
 SELECT * INTO rc FROM owner_data.shop_wh_receipt WHERE order_id=o.id AND batch_id=b.id;
 IF rc.id IS NULL OR rc.request_id IS NOT NULL THEN RAISE EXCEPTION 'Original receipt relationship missing';END IF;
 IF (SELECT count(*) FROM owner_data.shop_wh_pay w JOIN owner_data.shop_payment m ON m.id=w.payment_id WHERE w.order_id=o.id AND m.voided_at IS NULL)>1 THEN RAISE EXCEPTION 'Multiple payments: review original receipt separately';END IF;
 SELECT coalesce(jsonb_agg(to_jsonb(x)||jsonb_build_object('request',to_jsonb(q)) ORDER BY x.request_id),'[]') INTO a FROM owner_data.shop_wh_alloc x JOIN owner_data.shop_request q ON q.id=x.request_id WHERE x.batch_id=b.id;
 SELECT coalesce(jsonb_agg(to_jsonb(m)||jsonb_build_object('link',to_jsonb(w),'reimbursed_amount',owner_data.shop_reimbursed_amount(m.id)) ORDER BY m.id),'[]') INTO ps FROM owner_data.shop_wh_pay w JOIN owner_data.shop_payment m ON m.id=w.payment_id WHERE w.order_id=o.id;
 SELECT coalesce(sum(qty),0) INTO v_reserved FROM owner_data.shop_wh_alloc WHERE batch_id=b.id AND status='READY';
 SELECT m.* INTO pay FROM owner_data.shop_wh_pay w JOIN owner_data.shop_payment m ON m.id=w.payment_id WHERE w.order_id=o.id AND m.voided_at IS NULL LIMIT 1;
 v_restricted:=b.on_hand<>b.original_qty OR o.qty<>o.received_qty OR o.cancelled_qty<>0 OR o.qty<>b.original_qty OR rc.qty<>b.original_qty OR rc.unit_cost<>b.unit_cost OR rc.received_on<>b.received_on
 OR EXISTS(SELECT 1 FROM owner_data.shop_wh_alloc x JOIN owner_data.shop_request q ON q.id=x.request_id WHERE x.batch_id=b.id AND (x.status<>'READY' OR x.issued_at IS NOT NULL OR q.status<>'BOUGHT' OR q.bottle_id IS NOT NULL OR q.entry_id IS NOT NULL OR q.share_id IS NOT NULL OR q.cost_id IS NOT NULL OR q.handed_at IS NOT NULL OR q.worker_paid OR q.pay_id IS NOT NULL OR q.qty<>x.qty))
 OR EXISTS(SELECT 1 FROM owner_data.shop_wh_adjust WHERE batch_id=b.id) OR EXISTS(SELECT 1 FROM owner_data.shop_wh_reversal WHERE batch_id=b.id)
 OR EXISTS(SELECT 1 FROM owner_data.shop_wh_pay w JOIN owner_data.shop_payment m ON m.id=w.payment_id WHERE w.order_id=o.id AND (w.allocated_amount IS NOT NULL OR m.reimb_id IS NOT NULL OR owner_data.shop_reimbursed_amount(m.id)>0 OR EXISTS(SELECT 1 FROM owner_data.shop_wh_refund f WHERE f.payment_id=m.id) OR EXISTS(SELECT 1 FROM owner_data.shop_refund_promise f WHERE f.payment_id=m.id) OR EXISTS(SELECT 1 FROM owner_data.shop_wh_pay z WHERE z.payment_id=m.id AND z.order_id<>o.id)))
 OR EXISTS(SELECT 1 FROM owner_data.shop_request WHERE wh_receipt_parent=rc.id)
 OR public.salary_month_locked(to_char(b.received_on,'YYYY-MM')) OR (pay.id IS NOT NULL AND public.salary_month_locked(to_char(pay.paid_on,'YYYY-MM')));
 -- A paid-to-paid correction must not change any physical receipt or delivery.
 v_payer_editable:=pay.id IS NOT NULL AND pay.purpose='PURCHASE' AND pay.amount>0
 AND pay.reimb_id IS NULL AND coalesce(owner_data.shop_reimbursed_amount(pay.id),0)=0
 AND NOT EXISTS(SELECT 1 FROM owner_data.shop_wh_refund WHERE payment_id=pay.id)
 AND NOT EXISTS(SELECT 1 FROM owner_data.shop_refund_promise WHERE payment_id=pay.id)
 AND coalesce(owner_data.shop_wh_pending_refund(o.id),0)=0
 AND NOT EXISTS(SELECT 1 FROM owner_data.shop_wh_pay w WHERE w.payment_id=pay.id AND (w.order_id<>o.id OR w.allocated_amount IS NOT NULL))
 AND NOT EXISTS(SELECT 1 FROM owner_data.shop_wh_pay w JOIN owner_data.shop_payment m ON m.id=w.payment_id WHERE w.order_id=o.id AND m.voided_at IS NULL AND m.id<>pay.id)
 AND NOT public.salary_month_locked(to_char(o.ordered_on,'YYYY-MM'))
 AND NOT public.salary_month_locked(to_char(rc.received_on,'YYYY-MM'))
 AND NOT public.salary_month_locked(to_char(b.received_on,'YYYY-MM'))
 AND NOT public.salary_month_locked(to_char(pay.paid_on,'YYYY-MM'))
 AND NOT EXISTS(SELECT 1 FROM owner_data.shop_wh_alloc a JOIN owner_data.shop_request r ON r.id=a.request_id WHERE a.batch_id=b.id AND r.handed_at IS NOT NULL AND public.salary_month_locked(to_char(r.handed_at AT TIME ZONE 'Asia/Kuala_Lumpur','YYYY-MM')))
 AND pay.amount<=round(rc.qty*rc.unit_cost,2);
 SELECT coalesce(sum(qty),0) INTO v_issued FROM owner_data.shop_wh_alloc WHERE batch_id=b.id AND status='ISSUED';
 SELECT coalesce(jsonb_agg(to_jsonb(f) ORDER BY f.id),'[]') INTO costs FROM owner_data.shop_wh_alloc x JOIN owner_data.shop_request r ON r.id=x.request_id JOIN owner_data.farm_cost f ON f.id=r.cost_id WHERE x.batch_id=b.id;
 -- Simple used stock only: all movements are verified allocations, and delivered farm costs agree exactly.
 v_stock_editable:=b.on_hand+v_issued=b.original_qty AND v_issued>0 AND v_reserved<=b.on_hand AND o.qty=o.received_qty AND o.cancelled_qty=0 AND o.qty=b.original_qty AND rc.qty=b.original_qty AND rc.unit_cost=b.unit_cost AND rc.received_on=b.received_on
 AND NOT EXISTS(SELECT 1 FROM owner_data.shop_wh_adjust WHERE batch_id=b.id)
 AND NOT EXISTS(SELECT 1 FROM owner_data.shop_wh_reversal WHERE batch_id=b.id)
 AND NOT EXISTS(SELECT 1 FROM owner_data.shop_request WHERE wh_receipt_parent=rc.id)
 AND NOT EXISTS(SELECT 1 FROM owner_data.shop_wh_alloc x JOIN owner_data.shop_request r ON r.id=x.request_id LEFT JOIN owner_data.farm_cost f ON f.id=r.cost_id AND f.voided_at IS NULL WHERE x.batch_id=b.id AND (
  r.qty IS DISTINCT FROM x.qty OR r.buy_price IS DISTINCT FROM b.unit_cost OR r.buy->>'batch_id' IS DISTINCT FROM b.id::text OR r.pay_id IS NOT NULL OR r.bottle_id IS NOT NULL OR coalesce(r.legacy,false) OR coalesce(r.worker_paid,false) OR r.entry_id IS NOT NULL OR r.share_id IS NOT NULL OR
  NOT coalesce(((x.status='READY' AND r.status='BOUGHT' AND x.issued_at IS NULL AND r.handed_at IS NULL AND r.cost_id IS NULL) OR (x.status='ISSUED' AND r.status='CONFIRMED' AND r.kind='FARM' AND r.handed_at IS NOT NULL AND f.id IS NOT NULL AND f.request_id=r.id AND f.farm_code=r.farm_code AND f.qty=r.qty AND f.unit_price=b.unit_cost AND f.amount=round(r.qty*b.unit_cost,2) AND (SELECT count(*) FROM owner_data.shop_request q WHERE q.cost_id=f.id)=1 AND NOT public.salary_month_locked(to_char(f.buy_date,'YYYY-MM')) AND owner_data.shop_delivery_valid(r.id))),false)))
 AND NOT EXISTS(SELECT 1 FROM owner_data.shop_wh_pay w JOIN owner_data.shop_payment m ON m.id=w.payment_id WHERE w.order_id=o.id AND (w.allocated_amount IS NOT NULL OR m.reimb_id IS NOT NULL OR coalesce(owner_data.shop_reimbursed_amount(m.id),0)>0 OR EXISTS(SELECT 1 FROM owner_data.shop_wh_refund f WHERE f.payment_id=m.id) OR EXISTS(SELECT 1 FROM owner_data.shop_refund_promise f WHERE f.payment_id=m.id) OR EXISTS(SELECT 1 FROM owner_data.shop_wh_pay z WHERE z.payment_id=m.id AND z.order_id<>o.id)))
 AND coalesce(owner_data.shop_wh_pending_refund(o.id),0)=0 AND coalesce(owner_data.shop_wh_order_rebate(o.id),0)=0
 AND NOT public.salary_month_locked(to_char(o.ordered_on,'YYYY-MM')) AND NOT public.salary_month_locked(to_char(b.received_on,'YYYY-MM'))
 AND (pay.id IS NULL OR (v_payer_editable AND pay.source IN ('MGMT','PETTY')));
 raw:=jsonb_build_object('batch',to_jsonb(b),'order',to_jsonb(o),'receipt',to_jsonb(rc),'allocations',a,'payments',ps,'restricted',v_restricted,'payer_editable',coalesce(v_payer_editable,false),'stock_correction_editable',coalesce(v_stock_editable,false),'farm_costs',costs,'issued_qty',v_issued);
 RETURN jsonb_build_object('token',md5(raw::text),'snapshot',raw,'reserved',v_reserved,'restricted',v_restricted,'stock_correction_editable',coalesce(v_stock_editable,false),'quantity_editable',coalesce(v_stock_editable,false),'amount_date_editable',coalesce(v_stock_editable,false),'issued_qty',v_issued,'payer_editable',coalesce(v_payer_editable,false) OR coalesce(v_stock_editable,false),'payer',CASE WHEN pay.id IS NULL THEN 'UNPAID' WHEN pay.source='PETTY' THEN 'Petty Cash' ELSE pay.payer END,'paid_amount',coalesce(pay.amount,0),'paid_on',pay.paid_on,'payment_id',pay.id);
END; $function$;

CREATE OR REPLACE FUNCTION owner_data.shop_wh_edit_stock(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE bid uuid:=(p->>'batch_id')::uuid; b owner_data.shop_wh_batch; o owner_data.shop_wh_order; pay owner_data.shop_payment; before_s jsonb; after_s jsonb; q int; c numeric; d date; pd date; v_amount numeric; v_payer text; norm text; spec text; sup text; v_receipt_ref text; changed boolean; financial boolean; payer_only boolean; v_pid uuid; v_ref text; today date:=(now() at time zone 'Asia/Kuala_Lumpur')::date;
BEGIN
 IF auth.uid() IS NULL OR NOT public.shop_is_manager() OR NOT coalesce((p->>'verified')::boolean,false) THEN RAISE EXCEPTION 'Confirm verified original purchase correction';END IF;
 SELECT * INTO b FROM owner_data.shop_wh_batch WHERE id=bid FOR UPDATE;
 SELECT * INTO o FROM owner_data.shop_wh_order WHERE id=b.order_id FOR UPDATE;
 PERFORM 1 FROM owner_data.shop_wh_receipt WHERE order_id=o.id FOR UPDATE;
 PERFORM 1 FROM owner_data.shop_wh_alloc WHERE batch_id=bid FOR UPDATE;
 PERFORM 1 FROM owner_data.shop_request WHERE id IN(SELECT request_id FROM owner_data.shop_wh_alloc WHERE batch_id=bid) ORDER BY id FOR UPDATE;
 PERFORM 1 FROM owner_data.farm_cost WHERE id IN(SELECT r.cost_id FROM owner_data.shop_wh_alloc a JOIN owner_data.shop_request r ON r.id=a.request_id WHERE a.batch_id=bid) ORDER BY id FOR UPDATE;
 PERFORM 1 FROM owner_data.shop_payment WHERE id IN(SELECT payment_id FROM owner_data.shop_wh_pay WHERE order_id=o.id) ORDER BY id FOR UPDATE;
 before_s:=owner_data.shop_wh_edit_state(bid);
 IF p->>'expected_token' IS DISTINCT FROM before_s->>'token' THEN RAISE EXCEPTION 'Purchase changed — reopen edit';END IF;
 q:=(p->>'qty')::int;c:=(p->>'unit_cost')::numeric;d:=(p->>'received_on')::date;pd:=nullif(p->>'paid_on','')::date;v_amount:=(p->>'paid_amount')::numeric;v_payer:=p->>'payer';norm:=owner_data.shop_payer(v_payer);
 spec:=btrim(coalesce(p->>'stock_spec',''));sup:=coalesce(nullif(btrim(p->>'supplier'),''),'Supplier not recorded');v_receipt_ref:=nullif(btrim(p->>'receipt_ref'),'');
 IF v_receipt_ref IS NULL AND o.ref LIKE 'INTERNAL-%' THEN v_receipt_ref:=o.ref;END IF;
 IF q IS NULL OR q NOT BETWEEN 1 AND 99999 OR c IS NULL OR c<=0 OR c>5000 OR c<>round(c,2) OR d IS NULL OR d>today OR length(spec)>80 OR length(sup)>100 OR length(coalesce(v_receipt_ref,''))>80 OR NOT owner_data.shop_wh_spec_complete(b.option_id,spec) THEN RAISE EXCEPTION 'Check actual quantity, cost, date and specification';END IF;
 IF v_amount IS NULL OR v_amount<0 OR v_amount<>round(v_amount,2) OR (v_payer IS DISTINCT FROM 'UNPAID' AND (norm IS NULL OR v_amount<=0 OR pd IS NULL OR pd>today)) OR (v_payer='UNPAID' AND (v_amount<>0 OR pd IS NOT NULL)) THEN RAISE EXCEPTION 'Confirm actual payer, amount and payment date';END IF;
 SELECT * INTO pay FROM owner_data.shop_payment WHERE id=nullif(before_s->>'payment_id','')::uuid;
 financial:=v_payer IS DISTINCT FROM (before_s->>'payer') OR v_amount IS DISTINCT FROM (before_s->>'paid_amount')::numeric OR pd IS DISTINCT FROM nullif(before_s->>'paid_on','')::date;
 payer_only:=coalesce((before_s->>'restricted')::boolean,false) AND coalesce((before_s->>'payer_editable')::boolean,false)
 AND pay.id IS NOT NULL AND norm IS NOT NULL AND v_payer<>'UNPAID'
 AND norm IS DISTINCT FROM CASE WHEN pay.source='PETTY' THEN 'PETTY' ELSE pay.payer END
 AND q=b.original_qty AND c=b.unit_cost AND d=b.received_on AND spec IS NOT DISTINCT FROM coalesce(b.stock_spec,'')
 AND v_amount=pay.amount AND pd=pay.paid_on;
 changed:=q<>b.original_qty OR c<>b.unit_cost OR d<>b.received_on OR spec IS DISTINCT FROM coalesce(b.stock_spec,'') OR (financial AND NOT coalesce(payer_only,false));
 IF changed AND (before_s->>'restricted')::boolean AND NOT coalesce((before_s->>'stock_correction_editable')::boolean,false) THEN RAISE EXCEPTION 'Delivery, stock adjustment, reimbursement, refund or locked salary history: only supplier / receipt details can be edited';END IF;
 IF changed AND (public.salary_month_locked(to_char(d,'YYYY-MM')) OR (pd IS NOT NULL AND public.salary_month_locked(to_char(pd,'YYYY-MM')))) THEN RAISE EXCEPTION 'Selected month is locked';END IF;
 IF changed AND q<(before_s->>'reserved')::int+coalesce((before_s->>'issued_qty')::int,0) THEN RAISE EXCEPTION 'New quantity is below delivered and reserved stock';END IF;
 IF changed AND coalesce((before_s->>'stock_correction_editable')::boolean,false) AND EXISTS(SELECT 1 FROM owner_data.shop_wh_alloc a JOIN owner_data.shop_request r ON r.id=a.request_id JOIN owner_data.farm_cost f ON f.id=r.cost_id WHERE a.batch_id=bid AND a.status='ISSUED' AND d>f.buy_date) THEN RAISE EXCEPTION 'Purchase date cannot follow actual delivery';END IF;
 IF changed AND spec IS DISTINCT FROM coalesce(b.stock_spec,'') AND jsonb_array_length(before_s->'snapshot'->'allocations')>0 THEN RAISE EXCEPTION 'Specification change requires checking existing reservations first';END IF;
 IF changed AND d<>b.received_on AND o.ordered_on<>b.received_on THEN RAISE EXCEPTION 'Original order and receipt dates differ; verify separately';END IF;
 IF changed AND pd IS NOT NULL AND pd<(CASE WHEN o.ordered_on=b.received_on THEN d ELSE o.ordered_on END) THEN RAISE EXCEPTION 'Payment date precedes original order';END IF;
 IF changed AND v_amount>q*c THEN RAISE EXCEPTION 'Actual payment exceeds corrected cost; reconcile overpayment separately';END IF;
 IF v_receipt_ref IS NOT NULL AND (v_receipt_ref IS DISTINCT FROM o.ref OR sup IS DISTINCT FROM o.supplier) AND EXISTS(SELECT 1 FROM owner_data.shop_wh_order x WHERE x.id<>o.id AND lower(btrim(x.supplier))=lower(sup) AND lower(btrim(x.ref))=lower(v_receipt_ref)) THEN RAISE EXCEPTION 'Receipt reference already recorded';END IF;
 IF changed THEN
  UPDATE owner_data.shop_wh_batch SET original_qty=q,on_hand=q-coalesce((before_s->>'issued_qty')::int,0),unit_cost=c,received_on=d,stock_spec=spec,ref=v_receipt_ref WHERE id=bid;
  UPDATE owner_data.shop_wh_receipt SET qty=q,unit_cost=c,received_on=d WHERE batch_id=bid;
  UPDATE owner_data.shop_wh_order SET qty=q,received_qty=q,ordered_on=CASE WHEN ordered_on=b.received_on THEN d ELSE ordered_on END,stock_spec=spec,supplier=sup,ref=v_receipt_ref WHERE id=o.id;
  UPDATE owner_data.shop_request r SET buy_price=c,buy=coalesce(r.buy,'{}'::jsonb)||jsonb_build_object('price',c,'date',d) WHERE r.id IN(SELECT request_id FROM owner_data.shop_wh_alloc WHERE batch_id=bid AND (status='READY' OR (status='ISSUED' AND coalesce((before_s->>'stock_correction_editable')::boolean,false))));
  IF coalesce((before_s->>'stock_correction_editable')::boolean,false) AND c IS DISTINCT FROM b.unit_cost THEN
   UPDATE owner_data.farm_cost f SET unit_price=c,amount=round(f.qty*c,2) WHERE f.id IN(SELECT r.cost_id FROM owner_data.shop_wh_alloc a JOIN owner_data.shop_request r ON r.id=a.request_id WHERE a.batch_id=bid AND a.status='ISSUED');
  END IF;
 ELSE
  UPDATE owner_data.shop_wh_order SET supplier=sup,ref=v_receipt_ref WHERE id=o.id;
  UPDATE owner_data.shop_wh_batch SET ref=v_receipt_ref WHERE id=bid;
 END IF;
 IF payer_only THEN
  UPDATE owner_data.shop_payment SET source=CASE WHEN norm='PETTY' THEN 'PETTY' ELSE 'MGMT' END,payer=nullif(norm,'PETTY') WHERE id=pay.id;
 ELSIF financial THEN
  IF pay.id IS NOT NULL THEN
   IF v_payer='UNPAID' THEN UPDATE owner_data.shop_payment SET voided_at=now(),voided_by=auth.uid(),void_note='Verified purchase entry correction — no actual payment' WHERE id=pay.id;
   ELSE UPDATE owner_data.shop_payment SET amount=v_amount,paid_on=pd,source=CASE WHEN norm='PETTY' THEN 'PETTY' ELSE 'MGMT' END,payer=nullif(norm,'PETTY') WHERE id=pay.id;END IF;
  ELSIF v_payer<>'UNPAID' THEN
   v_ref:='INTERNAL-'||(p->>'op_id');v_pid:=owner_data.shop_pay_new(v_payer,v_amount,'PURCHASE',o.item||' · '||sup,pd,v_ref,(p->>'op_id')::uuid);
   INSERT INTO owner_data.shop_wh_pay(payment_id,order_id,ref) VALUES(v_pid,o.id,v_ref);
  END IF;
 END IF;
 after_s:=owner_data.shop_wh_edit_state(bid);
 RETURN jsonb_build_object('batch_id',bid,'before',before_s->'snapshot','after',after_s->'snapshot','reserved',after_s->'reserved','paid_amount',after_s->'paid_amount');
END; $function$;
COMMIT;
