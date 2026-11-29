-- Original v141 definitions for B01.
BEGIN;
CREATE OR REPLACE FUNCTION owner_data.shop_edit_group_state(gid uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
DECLARE o owner_data.shop_wh_order; rc owner_data.shop_wh_receipt; b owner_data.shop_wh_batch; r owner_data.shop_request; pay owner_data.shop_payment; raw jsonb; rows_v jsonb:='[]'; orders_v jsonb; receipts_v jsonb; batches_v jsonb; requests_v jsonb; alloc_v jsonb; pays_v jsonb; ids uuid[]; pids uuid[]; total_v numeric:=0; paid_v numeric:=0; protected_v boolean:=false; reserved_v int; first_o owner_data.shop_wh_order;
BEGIN
 SELECT array_agg(id ORDER BY id) INTO ids FROM owner_data.shop_wh_order WHERE receipt_group_id=gid;
 IF coalesce(cardinality(ids),0) NOT BETWEEN 1 AND 50 THEN RAISE EXCEPTION 'Original receipt not found';END IF;
 SELECT * INTO first_o FROM owner_data.shop_wh_order WHERE id=ids[1];
 FOR o IN SELECT * FROM owner_data.shop_wh_order WHERE id=ANY(ids) ORDER BY id LOOP
  SELECT * INTO rc FROM owner_data.shop_wh_receipt WHERE order_id=o.id ORDER BY created_at LIMIT 1;
  IF rc.id IS NULL OR (SELECT count(*) FROM owner_data.shop_wh_receipt WHERE order_id=o.id)<>1 THEN RAISE EXCEPTION 'Receipt has multiple arrivals; reconcile separately';END IF;
  IF o.qty<>o.received_qty OR o.cancelled_qty<>0 OR rc.qty<>o.qty OR o.ordered_on<>first_o.ordered_on OR rc.received_on<>first_o.ordered_on OR o.supplier IS DISTINCT FROM first_o.supplier OR o.ref IS DISTINCT FROM first_o.ref OR public.salary_month_locked(to_char(rc.received_on,'YYYY-MM')) THEN protected_v:=true;END IF;
  SELECT * INTO b FROM owner_data.shop_wh_batch WHERE id=rc.batch_id;
  SELECT * INTO r FROM owner_data.shop_request WHERE id=rc.request_id;
  SELECT coalesce(sum(qty),0) INTO reserved_v FROM owner_data.shop_wh_alloc WHERE batch_id=b.id AND status='READY';
  IF o.stock_order THEN
   IF b.id IS NULL OR b.order_id<>o.id OR b.original_qty<>rc.qty OR b.on_hand<>b.original_qty OR b.unit_cost<>rc.unit_cost OR b.received_on<>rc.received_on OR (SELECT count(*) FROM owner_data.shop_wh_batch WHERE order_id=o.id)<>1 OR EXISTS(SELECT 1 FROM owner_data.shop_wh_adjust WHERE batch_id=b.id) OR EXISTS(SELECT 1 FROM owner_data.shop_wh_reversal WHERE batch_id=b.id) OR EXISTS(SELECT 1 FROM owner_data.shop_wh_alloc a JOIN owner_data.shop_request q ON q.id=a.request_id WHERE a.batch_id=b.id AND (a.status<>'READY' OR a.issued_at IS NOT NULL OR q.status<>'BOUGHT' OR q.bottle_id IS NOT NULL OR q.entry_id IS NOT NULL OR q.cost_id IS NOT NULL OR q.share_id IS NOT NULL OR q.handed_at IS NOT NULL OR q.pay_id IS NOT NULL OR q.qty<>a.qty)) THEN protected_v:=true;END IF;
  ELSE
   IF r.id IS NULL OR r.status<>'BOUGHT' OR r.qty<>rc.qty OR r.buy_price<>rc.unit_cost OR r.bottle_id IS NOT NULL OR r.entry_id IS NOT NULL OR r.share_id IS NOT NULL OR r.cost_id IS NOT NULL OR r.handed_at IS NOT NULL OR r.pay_id IS NOT NULL OR EXISTS(SELECT 1 FROM owner_data.shop_request WHERE wh_receipt_parent=rc.id) THEN protected_v:=true;END IF;
  END IF;
  total_v:=total_v+rc.qty*rc.unit_cost;
  rows_v:=rows_v||jsonb_build_array(jsonb_build_object('order_id',o.id,'item',o.item,'qty',rc.qty,'unit_cost',rc.unit_cost,'reserved',reserved_v,'stock',o.stock_order,'spec',o.stock_spec));
 END LOOP;
 SELECT array_agg(DISTINCT m.id) INTO pids FROM owner_data.shop_wh_pay w JOIN owner_data.shop_payment m ON m.id=w.payment_id WHERE w.order_id=ANY(ids) AND m.voided_at IS NULL;
 SELECT coalesce(sum(amount),0) INTO paid_v FROM owner_data.shop_payment WHERE id=ANY(pids);
 IF coalesce(cardinality(pids),0)>1 THEN protected_v:=true;END IF;
 IF cardinality(pids)=1 THEN
  SELECT * INTO pay FROM owner_data.shop_payment WHERE id=pids[1];
  IF pay.amount<>total_v OR pay.reimb_id IS NOT NULL OR owner_data.shop_reimbursed_amount(pay.id)>0 OR public.salary_month_locked(to_char(pay.paid_on,'YYYY-MM')) OR (SELECT count(*) FROM owner_data.shop_wh_pay WHERE payment_id=pay.id)<>cardinality(ids) OR EXISTS(SELECT 1 FROM owner_data.shop_wh_pay w WHERE w.payment_id=pay.id AND NOT(w.order_id=ANY(ids))) OR EXISTS(SELECT 1 FROM owner_data.shop_wh_pay w JOIN owner_data.shop_wh_receipt x ON x.order_id=w.order_id WHERE w.payment_id=pay.id AND w.allocated_amount IS DISTINCT FROM x.qty*x.unit_cost) THEN protected_v:=true;END IF;
 END IF;
 IF EXISTS(SELECT 1 FROM owner_data.shop_wh_pay w JOIN owner_data.shop_payment m ON m.id=w.payment_id WHERE w.order_id=ANY(ids) AND (m.reimb_id IS NOT NULL OR owner_data.shop_reimbursed_amount(m.id)>0 OR EXISTS(SELECT 1 FROM owner_data.shop_wh_refund f WHERE f.payment_id=m.id) OR EXISTS(SELECT 1 FROM owner_data.shop_refund_promise f WHERE f.payment_id=m.id))) THEN protected_v:=true;END IF;
 SELECT jsonb_agg(to_jsonb(x) ORDER BY id) INTO orders_v FROM owner_data.shop_wh_order x WHERE id=ANY(ids);
 SELECT jsonb_agg(to_jsonb(x) ORDER BY id) INTO receipts_v FROM owner_data.shop_wh_receipt x WHERE order_id=ANY(ids);
 SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY id),'[]') INTO batches_v FROM owner_data.shop_wh_batch x WHERE order_id=ANY(ids);
 SELECT coalesce(jsonb_agg(to_jsonb(x) ORDER BY id),'[]') INTO requests_v FROM owner_data.shop_request x WHERE id IN(SELECT request_id FROM owner_data.shop_wh_receipt WHERE order_id=ANY(ids) UNION SELECT a.request_id FROM owner_data.shop_wh_alloc a JOIN owner_data.shop_wh_batch b2 ON b2.id=a.batch_id WHERE b2.order_id=ANY(ids)) OR wh_receipt_parent IN(SELECT id FROM owner_data.shop_wh_receipt WHERE order_id=ANY(ids));
 SELECT coalesce(jsonb_agg(to_jsonb(a) ORDER BY a.request_id),'[]') INTO alloc_v FROM owner_data.shop_wh_alloc a JOIN owner_data.shop_wh_batch b2 ON b2.id=a.batch_id WHERE b2.order_id=ANY(ids);
 SELECT coalesce(jsonb_agg(to_jsonb(w)||jsonb_build_object('payment',to_jsonb(m),'reimbursed_amount',owner_data.shop_reimbursed_amount(m.id)) ORDER BY w.payment_id,w.order_id),'[]') INTO pays_v FROM owner_data.shop_wh_pay w JOIN owner_data.shop_payment m ON m.id=w.payment_id WHERE w.order_id=ANY(ids);
 raw:=jsonb_build_object('orders',orders_v,'receipts',receipts_v,'batches',batches_v,'requests',requests_v,'allocations',alloc_v,'payments',pays_v,'protected',protected_v);
 RETURN jsonb_build_object('token',md5(raw::text),'snapshot',raw,'rows',rows_v,'supplier',first_o.supplier,'ref',first_o.ref,'date',first_o.ordered_on,'total',total_v,'paid',paid_v,'payer',CASE WHEN cardinality(pids)>1 THEN 'MULTIPLE' WHEN pay.id IS NULL THEN 'UNPAID' WHEN pay.source='PETTY' THEN 'Petty Cash' ELSE pay.payer END,'paid_on',pay.paid_on,'payment_id',pay.id,'restricted',protected_v);
END; $function$;

CREATE OR REPLACE FUNCTION owner_data.shop_edit_receipt_group(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE gid uuid:=(p->>'receipt_group_id')::uuid; s jsonb; z jsonb; ids uuid[]; x jsonb; old jsonb; oid uuid; o owner_data.shop_wh_order; rc owner_data.shop_wh_receipt; b owner_data.shop_wh_batch; q int; c numeric; total_v numeric:=0; d date; pd date; sup text; rr text; norm text; payer_v text; paid_v numeric; pid uuid; ref_v text; v_changed boolean:=false; financial boolean; today date:=(now() at time zone 'Asia/Kuala_Lumpur')::date;
BEGIN
 IF auth.uid() IS NULL OR NOT public.shop_is_manager() OR NOT coalesce((p->>'verified')::boolean,false) THEN RAISE EXCEPTION 'Verify actual receipt correction';END IF;
 SELECT array_agg(id ORDER BY id) INTO ids FROM owner_data.shop_wh_order WHERE receipt_group_id=gid;
 PERFORM 1 FROM owner_data.shop_wh_order WHERE id=ANY(ids) ORDER BY id FOR UPDATE;
 PERFORM 1 FROM owner_data.shop_wh_receipt WHERE order_id=ANY(ids) FOR UPDATE;
 PERFORM 1 FROM owner_data.shop_wh_batch WHERE order_id=ANY(ids) ORDER BY id FOR UPDATE;
 PERFORM 1 FROM owner_data.shop_wh_alloc WHERE batch_id IN(SELECT id FROM owner_data.shop_wh_batch WHERE order_id=ANY(ids)) ORDER BY request_id FOR UPDATE;
 PERFORM 1 FROM owner_data.shop_request WHERE id IN(SELECT request_id FROM owner_data.shop_wh_receipt WHERE order_id=ANY(ids) UNION SELECT a.request_id FROM owner_data.shop_wh_alloc a JOIN owner_data.shop_wh_batch bb ON bb.id=a.batch_id WHERE bb.order_id=ANY(ids)) OR wh_receipt_parent IN(SELECT id FROM owner_data.shop_wh_receipt WHERE order_id=ANY(ids)) ORDER BY id FOR UPDATE;
 PERFORM 1 FROM owner_data.shop_payment WHERE id IN(SELECT payment_id FROM owner_data.shop_wh_pay WHERE order_id=ANY(ids)) ORDER BY id FOR UPDATE;
 s:=owner_data.shop_edit_group_state(gid);
 IF p->>'expected_token' IS DISTINCT FROM s->>'token' THEN RAISE EXCEPTION 'Receipt changed — reopen edit';END IF;
 sup:=btrim(coalesce(p->>'supplier',''));rr:=btrim(coalesce(p->>'ref',''));
 IF length(sup) NOT BETWEEN 1 AND 100 OR length(rr) NOT BETWEEN 1 AND 80 THEN RAISE EXCEPTION 'Enter actual supplier and receipt number';END IF;
 IF (sup IS DISTINCT FROM s->>'supplier' OR rr IS DISTINCT FROM s->>'ref') AND EXISTS(SELECT 1 FROM owner_data.shop_wh_order WHERE NOT(id=ANY(ids)) AND lower(btrim(supplier))=lower(sup) AND lower(btrim(ref))=lower(rr)) THEN RAISE EXCEPTION 'Receipt reference already exists';END IF;
 IF coalesce((p->>'metadata_only')::boolean,false) THEN
  UPDATE owner_data.shop_wh_order SET supplier=sup,ref=rr WHERE id=ANY(ids);
  UPDATE owner_data.shop_wh_batch SET ref=rr WHERE order_id=ANY(ids);
 ELSE
  IF (s->>'restricted')::boolean THEN RAISE EXCEPTION 'Receipt has linked delivery or settlement history; only supplier and receipt reference can be edited';END IF;
  d:=(p->>'date')::date;pd:=nullif(p->>'paid_on','')::date;payer_v:=p->>'payer';norm:=owner_data.shop_payer(payer_v);paid_v:=(p->>'paid_amount')::numeric;
  IF d IS NULL OR d>today OR public.salary_month_locked(to_char(d,'YYYY-MM')) OR jsonb_typeof(p->'rows') IS DISTINCT FROM 'array' OR jsonb_array_length(p->'rows')<>cardinality(ids) OR (SELECT count(DISTINCT j->>'order_id') FROM jsonb_array_elements(p->'rows') j)<>cardinality(ids) THEN RAISE EXCEPTION 'Verify receipt date and every original item';END IF;
  FOR x IN SELECT * FROM jsonb_array_elements(p->'rows') LOOP
   oid:=(x->>'order_id')::uuid;SELECT j INTO old FROM jsonb_array_elements(s->'rows') j WHERE j->>'order_id'=oid::text;
   q:=(x->>'qty')::int;c:=(x->>'unit_cost')::numeric;
   IF old IS NULL OR q IS NULL OR q NOT BETWEEN 1 AND 99999 OR c IS NULL OR c<=0 OR c>5000 OR c<>round(c,2) OR q<(old->>'reserved')::int OR (NOT(old->>'stock')::boolean AND q<>(old->>'qty')::int) THEN RAISE EXCEPTION 'Check item quantity, reserved stock and original direct request';END IF;
   total_v:=total_v+q*c;
  END LOOP;
  IF paid_v IS NULL OR (payer_v='UNPAID' AND (paid_v<>0 OR pd IS NOT NULL)) OR (payer_v IS DISTINCT FROM 'UNPAID' AND (norm IS NULL OR paid_v<>total_v OR pd IS NULL OR pd<d OR pd>today OR public.salary_month_locked(to_char(pd,'YYYY-MM')))) THEN RAISE EXCEPTION 'Confirm actual full receipt payment or explicitly unpaid';END IF;
  FOR x IN SELECT * FROM jsonb_array_elements(p->'rows') LOOP
   oid:=(x->>'order_id')::uuid;q:=(x->>'qty')::int;c:=(x->>'unit_cost')::numeric;
   SELECT * INTO o FROM owner_data.shop_wh_order WHERE id=oid;
   SELECT * INTO rc FROM owner_data.shop_wh_receipt WHERE order_id=oid;
   UPDATE owner_data.shop_wh_order SET qty=q,received_qty=q,ordered_on=d,supplier=sup,ref=rr WHERE id=oid;
   UPDATE owner_data.shop_wh_receipt SET qty=q,unit_cost=c,received_on=d WHERE id=rc.id;
   IF o.stock_order THEN
    UPDATE owner_data.shop_wh_batch SET original_qty=q,on_hand=q,unit_cost=c,received_on=d,ref=rr WHERE id=rc.batch_id;
    UPDATE owner_data.shop_request SET buy_price=c,buy=buy||jsonb_build_object('price',c,'date',d) WHERE id IN(SELECT request_id FROM owner_data.shop_wh_alloc WHERE batch_id=rc.batch_id AND status='READY');
   ELSE UPDATE owner_data.shop_request SET buy_price=c,buy=buy||jsonb_build_object('price',c,'date',d) WHERE id=rc.request_id;END IF;
  END LOOP;
  pid:=nullif(s->>'payment_id','')::uuid;
  IF payer_v='UNPAID' THEN
   IF pid IS NOT NULL THEN UPDATE owner_data.shop_payment SET voided_at=now(),voided_by=auth.uid(),void_note='Verified original receipt entry correction — no actual payment' WHERE id=pid;END IF;
  ELSE
   IF pid IS NULL THEN
    ref_v:='INTERNAL-'||(p->>'op_id');
    pid:=owner_data.shop_pay_new(payer_v,paid_v,'PURCHASE','Receipt · '||sup,pd,ref_v,(p->>'op_id')::uuid);
    INSERT INTO owner_data.shop_wh_pay(payment_id,order_id,ref,allocated_amount) SELECT pid,order_id,ref_v,qty*unit_cost FROM owner_data.shop_wh_receipt WHERE order_id=ANY(ids);
   ELSE
    UPDATE owner_data.shop_payment SET amount=paid_v,paid_on=pd,source=CASE WHEN norm='PETTY' THEN 'PETTY' ELSE 'MGMT' END,payer=nullif(norm,'PETTY') WHERE id=pid;
    UPDATE owner_data.shop_wh_pay w SET allocated_amount=x.qty*x.unit_cost FROM owner_data.shop_wh_receipt x WHERE w.payment_id=pid AND w.order_id=x.order_id AND x.order_id=ANY(ids);
   END IF;
  END IF;
 END IF;
 z:=owner_data.shop_edit_group_state(gid);
 RETURN jsonb_build_object('receipt_group_id',gid,'before',s->'snapshot','after',z->'snapshot','paid',z->'paid');
END; $function$;

CREATE OR REPLACE FUNCTION owner_data.shop_edit_reimbursement(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE rid uuid:=(p->>'edit_reimb_id')::uuid; s jsonb; z jsonb; r owner_data.shop_reimb; x jsonb; old jsonb; pid uuid; d date; rr text; amt numeric; total_v numeric:=0; today date:=(now() AT TIME ZONE 'Asia/Kuala_Lumpur')::date;
BEGIN
 IF auth.uid() IS NULL OR NOT public.shop_is_manager() OR NOT coalesce((p->>'verified')::boolean,false) THEN RAISE EXCEPTION 'Verify actual reimbursement correction';END IF;
 SELECT * INTO r FROM owner_data.shop_reimb WHERE id=rid FOR UPDATE;
 PERFORM 1 FROM owner_data.shop_payment WHERE id IN(SELECT payment_id FROM owner_data.shop_reimb_alloc WHERE reimb_id=rid) ORDER BY id FOR UPDATE;
 PERFORM 1 FROM owner_data.shop_reimb_alloc WHERE reimb_id=rid FOR UPDATE;
 s:=owner_data.shop_edit_reimbursement_state(rid);
 IF p->>'expected_token' IS DISTINCT FROM s->>'token' THEN RAISE EXCEPTION 'Reimbursement changed — reopen edit';END IF;
 rr:=btrim(coalesce(p->>'ref',''));
 IF length(rr) NOT BETWEEN 1 AND 80 THEN RAISE EXCEPTION 'Enter actual reimbursement reference';END IF;
 IF coalesce((p->>'metadata_only')::boolean,false) THEN
  UPDATE owner_data.shop_reimb SET ref=rr WHERE id=rid;
 ELSE
  IF (s->>'restricted')::boolean THEN RAISE EXCEPTION 'Reimbursement has protected history; only reference may be corrected';END IF;
  d:=(p->>'date')::date;
  IF d IS NULL OR d>today OR public.salary_month_locked(to_char(d,'YYYY-MM')) OR EXISTS(SELECT 1 FROM owner_data.shop_reimb_alloc a JOIN owner_data.shop_payment m ON m.id=a.payment_id WHERE a.reimb_id=rid AND m.paid_on>d) OR jsonb_typeof(p->'rows') IS DISTINCT FROM 'array' OR jsonb_array_length(p->'rows')<>jsonb_array_length(s->'rows') OR (SELECT count(DISTINCT j->>'payment_id') FROM jsonb_array_elements(p->'rows') j)<>jsonb_array_length(s->'rows') THEN RAISE EXCEPTION 'Verify reimbursement date and original payment allocations';END IF;
  FOR x IN SELECT * FROM jsonb_array_elements(p->'rows') LOOP
   pid:=(x->>'payment_id')::uuid;SELECT j INTO old FROM jsonb_array_elements(s->'rows') j WHERE j->>'payment_id'=pid::text;
   amt:=(x->>'amount')::numeric;
   IF old IS NULL OR amt IS NULL OR amt<=0 OR amt<>round(amt,2) OR amt>(old->>'max_amount')::numeric THEN RAISE EXCEPTION 'Reimbursement allocation exceeds original advance balance or is invalid';END IF;
   total_v:=total_v+amt;
  END LOOP;
  IF (p->>'amount')::numeric IS DISTINCT FROM total_v THEN RAISE EXCEPTION 'Actual reimbursement total must match all allocations';END IF;
  FOR x IN SELECT * FROM jsonb_array_elements(p->'rows') LOOP
   UPDATE owner_data.shop_reimb_alloc SET amount=(x->>'amount')::numeric WHERE reimb_id=rid AND payment_id=(x->>'payment_id')::uuid;
  END LOOP;
  UPDATE owner_data.shop_reimb SET amount=total_v,paid_on=d,ref=rr WHERE id=rid;
 END IF;
 z:=owner_data.shop_edit_reimbursement_state(rid);
 RETURN jsonb_build_object('edit_reimb_id',rid,'before',s->'snapshot','after',z->'snapshot');
END; $function$;

CREATE OR REPLACE FUNCTION public.shop_owner_money(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_from date := coalesce(nullif(p->>'from','')::date, (now() at time zone 'Asia/Kuala_Lumpur')::date - 120);
begin
  perform owner_data.require_shop('shop_money', '{}'::jsonb);
  return jsonb_build_object(
    'suppliers', coalesce((select value from owner_data.shop_setting where key = 'topup_suppliers'), '[]'::jsonb),
    'refunds',coalesce((select jsonb_agg(to_jsonb(f)||jsonb_build_object('payer',p.payer,'source',p.source,'label',p.label,'due_company',owner_data.shop_refund_due(f.id),'company_received',case when f.recipient='COMPANY' then f.amount else coalesce((select sum(m.amount) from owner_data.shop_refund_remit m where m.refund_id=f.id),0) end) order by f.refunded_on desc,f.id) from owner_data.shop_wh_refund f join owner_data.shop_payment p on p.id=f.payment_id),'[]'::jsonb),
    'refund_promises',coalesce((select jsonb_agg(to_jsonb(x)||jsonb_build_object('payer',p.payer,'source',p.source,'label',p.label,'remaining',owner_data.shop_refund_promise_remaining(x.id)) order by x.promised_on desc,x.id) from owner_data.shop_refund_promise x join owner_data.shop_payment p on p.id=x.payment_id),'[]'::jsonb),
    'refund_remittances',coalesce((select jsonb_agg(to_jsonb(x) order by x.received_on desc,x.id) from owner_data.shop_refund_remit x),'[]'::jsonb),
    'payments', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'date', x.paid_on, 'amount', owner_data.shop_wh_payment_net(x.id), 'reimbursement_due',owner_data.shop_reimbursement_due(x.id),'reimbursed_amount',owner_data.shop_reimbursed_amount(x.id),'reimbursement_history',coalesce((select jsonb_agg(jsonb_build_object('id',r.id,'amount',a.amount,'date',r.paid_on,'ref',r.ref) order by r.paid_on,r.created_at,r.id) from owner_data.shop_reimb_alloc a join owner_data.shop_reimb r on r.id=a.reimb_id and r.voided_at is null where a.payment_id=x.id),'[]'::jsonb), 'gross_amount', x.amount, 'refund_amount', x.amount-owner_data.shop_wh_payment_net(x.id), 'source', x.source, 'payer', x.payer,
                            'warehouse_linked',exists(select 1 from owner_data.shop_wh_pay w where w.payment_id=x.id),
                            'purpose', x.purpose, 'label', x.label, 'ref', x.ref, 'reimb_id', x.reimb_id, 'at', x.created_at,
                            'by', (select u.display_name from public.hub_app_user u where u.id = x.created_by),
                            'legacy', exists (select 1 from owner_data.shop_request r where r.pay_id = x.id and r.legacy)) order by x.paid_on desc, x.created_at desc)
                          from owner_data.shop_payment x where x.voided_at is null and x.amount > 0 and (x.paid_on >= v_from or (x.source = 'MGMT' and owner_data.shop_reimbursement_due(x.id)>0))), '[]'::jsonb),
    'reimbs', coalesce((select jsonb_agg(jsonb_build_object('id', b.id, 'payer', b.payer, 'amount', b.amount, 'date', b.paid_on, 'ref', b.ref,
                          'n', (select count(*) from owner_data.shop_reimb_alloc a where a.reimb_id=b.id),
                          'by', (select u.display_name from public.hub_app_user u where u.id = b.created_by)) order by b.paid_on desc, b.created_at desc)
                        from owner_data.shop_reimb b where b.voided_at is null and b.paid_on >= v_from), '[]'::jsonb),
    'topups', coalesce((select jsonb_agg(jsonb_build_object('id', t.id, 'request_id', t.request_id, 'phone', t.phone, 'telco', t.telco, 'amount', t.amount,
                          'method', t.method, 'supplier', t.supplier, 'date', t.done_on, 'pay_id', t.pay_id, 'settle_id', t.settle_id,
                          'worker', (select w.name from public.hub_worker w join owner_data.shop_request r on r.worker_id = w.id where r.id = t.request_id),
                          'farm', (select r.farm_code from owner_data.shop_request r where r.id = t.request_id),
                          'paid_on', coalesce((select s.paid_on from owner_data.shop_settle s where s.id = t.settle_id), (select x.paid_on from owner_data.shop_payment x where x.id = t.pay_id)),
                          'ref', (select s.ref from owner_data.shop_settle s where s.id = t.settle_id),
                          'legacy', (select r.legacy from owner_data.shop_request r where r.id = t.request_id), 'protected_original', (owner_data.shop_reentry_entry(t.request_id) is not null or exists(select 1 from owner_data.shop_request_reset_audit a where a.snapshot->'request'->>'legacy'='true' and a.snapshot->'entry'->>'id'=t.entry_id::text)),
                          'asked', (select owner_data.shop_ask(r) from owner_data.shop_request r where r.id = t.request_id)) order by t.done_on desc, t.done_at desc)
                        from owner_data.shop_topup t where t.voided_at is null and (t.done_on >= v_from or (t.method = 'SUPPLIER' and t.settle_id is null) or t.method is null)), '[]'::jsonb),
    'unpaid_buys', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'worker', (select w.name from public.hub_worker w where w.id = r.worker_id),
                          'farm', r.farm_code, 'item', coalesce((select o.label from public.hub_option o where o.id = r.option_id), r.custom_name),
                          'qty', r.qty, 'date', (r.handed_at at time zone 'Asia/Kuala_Lumpur')::date, 'sell', r.sell_price, 'detail', r.detail,
                          'bottle_id', r.bottle_id, 'bottle_n', r.bottle_n, 'asked', owner_data.shop_ask(r),
                          'ref_buy', (select c.buy_price from owner_data.shop_item_cost c where c.option_id = r.option_id)) order by r.handed_at, r.bottle_id, r.id)
                        from owner_data.shop_request r
                        where r.legacy and r.status = 'CONFIRMED' and r.pay_id is null
                          and not exists (select 1 from owner_data.shop_topup t where t.request_id = r.id)
                          and exists (select 1 from owner_data.shop_entry e where e.id = r.entry_id and e.voided_at is null)), '[]'::jsonb),
    'settles', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'supplier', s.supplier, 'amount', s.amount, 'date', s.paid_on, 'ref', s.ref,
                          'n', (select count(*) from owner_data.shop_topup t where t.settle_id = s.id and t.voided_at is null),
                          'source', (select x.source from owner_data.shop_payment x where x.id = s.pay_id),
                          'payer', (select x.payer from owner_data.shop_payment x where x.id = s.pay_id)) order by s.paid_on desc)
                         from owner_data.shop_settle s where s.voided_at is null and s.paid_on >= v_from), '[]'::jsonb));
end $function$;
COMMIT;
