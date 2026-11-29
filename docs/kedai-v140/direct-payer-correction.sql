-- v140: delivered direct purchase payer-only correction; original delivery, stock, farm and salary amounts retained.
BEGIN;
DO $guard$ BEGIN
IF md5(pg_get_functiondef('public.shop_owner_purchase_history(jsonb)'::regprocedure)) IS DISTINCT FROM 'aba95face576b4459eea0c905222e06c' THEN RAISE EXCEPTION 'Live function changed: shop_owner_purchase_history'; END IF;
IF md5(pg_get_functiondef('owner_data.shop_wh_direct_edit_state(uuid)'::regprocedure)) IS DISTINCT FROM 'c22ada35f29939a19a04e447823e8cd3' THEN RAISE EXCEPTION 'Live function changed: shop_wh_direct_edit_state'; END IF;
IF md5(pg_get_functiondef('owner_data.shop_wh_edit_direct(jsonb)'::regprocedure)) IS DISTINCT FROM 'a8360a00ef8047a9debe340354f97071' THEN RAISE EXCEPTION 'Live function changed: shop_wh_edit_direct'; END IF;
END $guard$;
CREATE OR REPLACE FUNCTION owner_data.shop_wh_direct_edit_state(p_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
DECLARE r owner_data.shop_request; m owner_data.shop_payment; raw jsonb; rd date; v_item text; delivered boolean; protected_v boolean;
BEGIN
 SELECT * INTO r FROM owner_data.shop_request WHERE id=p_id;
 SELECT * INTO m FROM owner_data.shop_payment WHERE id=r.pay_id AND voided_at IS NULL;
 delivered:=r.status='CONFIRMED';
 IF r.id IS NULL OR r.status NOT IN ('BOUGHT','CONFIRMED') OR r.bottle_id IS NOT NULL OR (NOT delivered AND (r.entry_id IS NOT NULL OR r.cost_id IS NOT NULL OR r.share_id IS NOT NULL OR r.handed_at IS NOT NULL OR r.worker_paid)) OR r.wh_receipt_parent IS NOT NULL OR m.id IS NULL OR m.purpose<>'PURCHASE' OR r.buy_price IS NULL OR nullif(r.buy->>'date','') IS NULL OR coalesce(r.buy->>'fulfilled_pending','')='true' OR (SELECT count(*) FROM owner_data.shop_request WHERE pay_id=m.id)<>1 OR EXISTS(SELECT 1 FROM owner_data.shop_wh_alloc WHERE request_id=r.id) OR EXISTS(SELECT 1 FROM owner_data.shop_wh_pay WHERE payment_id=m.id) OR EXISTS(SELECT 1 FROM owner_data.shop_wh_order WHERE request_id=r.id) OR EXISTS(SELECT 1 FROM owner_data.shop_wh_receipt WHERE request_id=r.id) OR EXISTS(SELECT 1 FROM owner_data.shop_wh_phone WHERE request_id=r.id) OR EXISTS(SELECT 1 FROM owner_data.shop_wh_review_resolution WHERE request_id=r.id) OR (NOT delivered AND EXISTS(SELECT 1 FROM owner_data.shop_delivery_ack WHERE request_id=r.id)) OR (delivered AND (r.legacy OR r.kind NOT IN ('FARM','PERSONAL','SHARED','FOOD') OR NOT owner_data.shop_delivery_valid(r.id) OR r.handed_at IS NULL)) THEN RAISE EXCEPTION 'Only an ordinary direct purchase with its own payment can be edited here';END IF;
 rd:=(r.buy->>'date')::date;
 protected_v:=m.source NOT IN ('MGMT','PETTY') OR m.reimb_id IS NOT NULL OR coalesce(owner_data.shop_reimbursed_amount(m.id),0)>0 OR EXISTS(SELECT 1 FROM owner_data.shop_wh_refund WHERE payment_id=m.id) OR EXISTS(SELECT 1 FROM owner_data.shop_refund_promise WHERE payment_id=m.id) OR public.salary_month_locked(to_char(rd,'YYYY-MM')) OR public.salary_month_locked(to_char(m.paid_on,'YYYY-MM')) OR (delivered AND (public.salary_month_locked(to_char(r.handed_at AT TIME ZONE 'Asia/Kuala_Lumpur','YYYY-MM')) OR EXISTS(SELECT 1 FROM owner_data.farm_cost f WHERE f.id=r.cost_id AND public.salary_month_locked(to_char(f.buy_date,'YYYY-MM'))) OR EXISTS(SELECT 1 FROM owner_data.shop_entry e WHERE e.id=r.entry_id AND public.salary_month_locked(to_char(e.buy_date,'YYYY-MM'))) OR EXISTS(SELECT 1 FROM owner_data.shop_share sh WHERE sh.id=r.share_id AND public.salary_month_locked(to_char(sh.buy_date,'YYYY-MM')))));
 IF coalesce(protected_v,true) AND NOT delivered THEN RAISE EXCEPTION 'Original payment or salary month protected; use reconciliation';END IF;
 IF m.amount<>round(r.qty*r.buy_price,2) THEN RAISE EXCEPTION 'Original purchase and payment differ; review separately';END IF;
 SELECT label INTO v_item FROM public.hub_option WHERE id=r.option_id;
 raw:=jsonb_build_object('request',to_jsonb(r),'payment',to_jsonb(m),'delivered',delivered,'financial_protected',coalesce(protected_v,true));
 RETURN jsonb_build_object('direct',true,'token',md5(raw::text),'snapshot',raw,'restricted',delivered,'payer_editable',delivered AND NOT coalesce(protected_v,true),'reserved',0,'payer',CASE WHEN m.source='PETTY' THEN 'Petty Cash' ELSE m.payer END,'paid_amount',m.amount,'paid_on',m.paid_on,'payment_id',m.id,'batch',jsonb_build_object('option_id',r.option_id,'original_qty',r.qty,'on_hand',r.qty,'unit_cost',r.buy_price,'received_on',rd,'stock_spec',coalesce(r.detail,'')),'order',jsonb_build_object('item',coalesce(v_item,r.custom_name),'supplier',coalesce(r.buy->>'supplier',''),'ref',r.buy->>'ref'));
END; $function$;

CREATE OR REPLACE FUNCTION owner_data.shop_wh_edit_direct(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE rid uuid:=(p->>'request_id')::uuid; r owner_data.shop_request; m owner_data.shop_payment; s jsonb; z jsonb; c numeric; d date; pd date; amt numeric; norm text; sup text; rr text; today date:=(now() at time zone 'Asia/Kuala_Lumpur')::date;
BEGIN
 IF auth.uid() IS NULL OR NOT public.shop_is_manager() OR NOT coalesce((p->>'verified')::boolean,false) THEN RAISE EXCEPTION 'Confirm verified original purchase correction';END IF;
 SELECT * INTO r FROM owner_data.shop_request WHERE id=rid FOR UPDATE;
 SELECT * INTO m FROM owner_data.shop_payment WHERE id=r.pay_id FOR UPDATE;
 s:=owner_data.shop_wh_direct_edit_state(rid);
 IF p->>'expected_token' IS DISTINCT FROM s->>'token' THEN RAISE EXCEPTION 'Purchase changed — reopen edit';END IF;
 c:=(p->>'unit_cost')::numeric;d:=(p->>'received_on')::date;pd:=(p->>'paid_on')::date;amt:=(p->>'paid_amount')::numeric;norm:=owner_data.shop_payer(p->>'payer');sup:=nullif(btrim(coalesce(p->>'supplier','')),'');rr:=nullif(btrim(coalesce(p->>'receipt_ref','')),'');
 IF (p->>'qty')::numeric IS DISTINCT FROM r.qty OR coalesce(p->>'stock_spec','') IS DISTINCT FROM coalesce(r.detail,'') THEN RAISE EXCEPTION 'Original request quantity and specification protected; reconcile request separately';END IF;
 IF c IS NULL OR c<=0 OR c>5000 OR c<>round(c,2) OR d IS NULL OR d>today OR pd IS NULL OR pd>today OR norm IS NULL OR amt IS DISTINCT FROM round(r.qty*c,2) OR length(coalesce(sup,''))>100 OR length(coalesce(rr,''))>80 THEN RAISE EXCEPTION 'Verify quantity, buy price and actual full payment; partial/unpaid direct purchases require separate reconciliation';END IF;
 IF (s->>'restricted')::boolean THEN
  IF c IS DISTINCT FROM r.buy_price OR d IS DISTINCT FROM (r.buy->>'date')::date OR pd IS DISTINCT FROM m.paid_on OR amt IS DISTINCT FROM m.amount THEN RAISE EXCEPTION 'Delivered purchase: amount and dates are protected';END IF;
  IF norm IS DISTINCT FROM (CASE WHEN m.source='PETTY' THEN 'PETTY' ELSE m.payer END) AND NOT coalesce((s->>'payer_editable')::boolean,false) THEN RAISE EXCEPTION 'Original payment protected; use financial reconciliation';END IF;
 ELSE
  IF public.salary_month_locked(to_char(d,'YYYY-MM')) OR public.salary_month_locked(to_char(pd,'YYYY-MM')) THEN RAISE EXCEPTION 'Selected month is locked';END IF;
 END IF;
 IF (s->>'restricted')::boolean THEN
  UPDATE owner_data.shop_request SET buy=(coalesce(buy,'{}'::jsonb)-'supplier'-'ref')||jsonb_strip_nulls(jsonb_build_object('supplier',sup,'ref',rr)) WHERE id=rid;
  IF norm IS DISTINCT FROM (CASE WHEN m.source='PETTY' THEN 'PETTY' ELSE m.payer END) THEN
   UPDATE owner_data.shop_request SET buy=coalesce(buy,'{}'::jsonb)||jsonb_build_object('paid_by',norm) WHERE id=rid;
   UPDATE owner_data.shop_payment SET source=CASE WHEN norm='PETTY' THEN 'PETTY' ELSE 'MGMT' END,payer=nullif(norm,'PETTY') WHERE id=m.id;
  END IF;
 ELSE
 UPDATE owner_data.shop_request SET buy_price=c,buy=(coalesce(buy,'{}'::jsonb)-'supplier'-'ref')||jsonb_strip_nulls(jsonb_build_object('price',c,'date',d,'paid_by',norm,'supplier',sup,'ref',rr)) WHERE id=rid;
 UPDATE owner_data.shop_payment SET amount=amt,paid_on=pd,source=CASE WHEN norm='PETTY' THEN 'PETTY' ELSE 'MGMT' END,payer=nullif(norm,'PETTY') WHERE id=m.id;
 END IF;
 z:=owner_data.shop_wh_direct_edit_state(rid);
 RETURN jsonb_build_object('request_id',rid,'before',s->'snapshot','after',z->'snapshot','paid_amount',z->'paid_amount');
END; $function$;

CREATE OR REPLACE FUNCTION public.shop_owner_purchase_history(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_result jsonb; v_status text:=coalesce(nullif(p->>'status',''),'COMPLETED'); v_item text:=nullif(p->>'item',''); v_worker uuid:=nullif(p->>'worker','')::uuid; v_farm text:=nullif(p->>'farm',''); v_month text:=nullif(p->>'month',''); v_offset int:=greatest(0,coalesce((p->>'offset')::int,0)); 
begin
 if auth.uid() is null or not public.shop_is_manager() then raise exception 'Not allowed';end if;
 if v_status not in ('COMPLETED','CANCELLED','ALL','LEGACY','REVERSED','PURCHASED','DELIVERED') or (v_farm is not null and v_farm not in ('AD 1','AD 2','AD 3')) or (v_month is not null and v_month !~ '^[0-9]{4}-(0[1-9]|1[0-2])$') then raise exception 'Invalid history filter';end if;
 with base as (
  select r.id,r.kind,r.farm_code farm,r.option_id item_id,coalesce(o.label,r.custom_name,e.item,c.item,'—') item,
   coalesce(m.label,o.label,r.custom_name,e.item,c.item,'—') product,
   r.qty,r.detail,r.status,r.legacy,r.bottle_id,r.bottle_n,cl.closed_at as manual_closed_at,
   (select u.display_name from public.hub_app_user u where u.id=r.made_by) requested_by,
   (select u.display_name from public.hub_app_user u where u.id=r.bought_by) purchased_by,
   (select u.display_name from public.hub_app_user u where u.id=r.handed_by) delivered_by,
   (select u.display_name from public.hub_app_user u where u.id=cl.closed_by) closed_by,
   rev.actual_on reversal_date,rev.reason reversal_reason,rev.actor_name reversal_by,
   array_remove(array[r.worker_id]||r.farm_recipient_ids,null) people_ids,
   coalesce(w.name,nullif(owner_data.shop_farm_recipient_names(r.farm_recipient_ids),'')) worker,
   owner_data.shop_ask(r) asked,
   case when not r.legacy then coalesce(nullif(r.buy->>'date','')::date,ph.bought_on) end purchase_date,
   case when r.status='CONFIRMED' then coalesce(t.done_on,ph.delivered_on,e.buy_date,c.buy_date,sh.buy_date,(r.handed_at at time zone 'Asia/Kuala_Lumpur')::date) else coalesce((r.decided_at at time zone 'Asia/Kuala_Lumpur')::date,(r.created_at at time zone 'Asia/Kuala_Lumpur')::date) end closed_on,
   case when t.id is not null then 'TOPUP' when r.legacy then 'LEGACY' else 'DELIVERY' end date_type,
   coalesce(r.buy_price,ph.actual_buy) buy_price,r.sell_price,
   case when r.kind='PERSONAL' then coalesce(e.amount,ph.agreed_sell) else case when r.buy_price is not null then r.buy_price*r.qty end end amount,
   case when sp.id is not null and sp.voided_at is null then (sp.data->>'amount')::numeric end deduction,
   coalesce(case when pay.source='PETTY' then 'PETTY' else pay.payer end,wp.payer) payer,coalesce(pay.paid_on,wp.paid_on) payment_date,
   (r.status='CONFIRMED' and (not owner_data.shop_delivery_valid(r.id) or sp.voided_at is not null)) reversed,
   r.buy->>'batch_id' batch_id,r.worker_paid,
   (r.status='CONFIRMED' AND NOT r.legacy AND r.kind IN ('FARM','PERSONAL','SHARED','FOOD') AND r.handed_at IS NOT NULL AND owner_data.shop_delivery_valid(r.id) AND r.bottle_id IS NULL AND r.wh_receipt_parent IS NULL AND r.pay_id IS NOT NULL AND pay.id=r.pay_id AND pay.purpose='PURCHASE' AND r.buy_price IS NOT NULL AND nullif(r.buy->>'date','') IS NOT NULL AND coalesce(r.buy->>'fulfilled_pending','')<>'true' AND pay.amount=round(r.qty*r.buy_price,2) AND (SELECT count(*) FROM owner_data.shop_request rr WHERE rr.pay_id=r.pay_id)=1 AND NOT EXISTS(SELECT 1 FROM owner_data.shop_wh_alloc aa WHERE aa.request_id=r.id) AND NOT EXISTS(SELECT 1 FROM owner_data.shop_wh_pay ww WHERE ww.payment_id=r.pay_id) AND NOT EXISTS(SELECT 1 FROM owner_data.shop_wh_order oo WHERE oo.request_id=r.id) AND NOT EXISTS(SELECT 1 FROM owner_data.shop_wh_receipt rc2 WHERE rc2.request_id=r.id) AND NOT EXISTS(SELECT 1 FROM owner_data.shop_wh_phone pp WHERE pp.request_id=r.id) AND NOT EXISTS(SELECT 1 FROM owner_data.shop_wh_review_resolution vv WHERE vv.request_id=r.id)) AS direct_purchase_edit,
   ack.received_qty,ack.sent_qty,r.note
  from owner_data.shop_request r 
  left join public.hub_option o on o.id=r.option_id
  left join owner_data.shop_item_photo_alias pa on pa.option_id=r.option_id
  left join public.hub_option m on m.id=pa.master_id
  left join public.hub_worker w on w.id=r.worker_id
  left join owner_data.shop_entry e on e.id=r.entry_id
  left join public.salary_personal sp on sp.id=e.personal_id
  left join owner_data.farm_cost c on c.id=r.cost_id
  left join owner_data.shop_share sh on sh.id=r.share_id
  left join lateral(select x.id,x.done_on,x.pay_id from owner_data.shop_topup x where x.request_id=r.id and x.voided_at is null order by x.done_at desc limit 1) t on true
  left join owner_data.shop_wh_phone ph on ph.request_id=r.id
  left join owner_data.shop_payment pay on pay.id=coalesce(r.pay_id,ph.payment_id,t.pay_id) and pay.voided_at is null
  left join lateral(select case when count(distinct case when q.source='PETTY' then 'PETTY' else q.payer end)=1 then min(case when q.source='PETTY' then 'PETTY' else q.payer end) when count(distinct case when q.source='PETTY' then 'PETTY' else q.payer end)>1 then 'MULTIPLE' end payer,case when count(distinct q.paid_on)=1 then min(q.paid_on) end paid_on from owner_data.shop_wh_pay p2 join owner_data.shop_payment q on q.id=p2.payment_id and q.voided_at is null where p2.order_id=coalesce((select b.order_id from owner_data.shop_wh_batch b where b.id::text=r.buy->>'batch_id'),(select rr.order_id from owner_data.shop_wh_receipt rr where rr.id=r.wh_receipt_parent or rr.request_id=r.id order by rr.created_at limit 1))) wp on true
  left join owner_data.shop_delivery_ack ack on ack.request_id=r.id
  left join owner_data.shop_request_close cl on cl.request_id=r.id and cl.handed_at is not distinct from r.handed_at
  left join lateral (select z.actual_on,z.reason,u.display_name actor_name from owner_data.shop_wh_reversal z left join public.hub_app_user u on u.id=z.actor where z.action='RETURN' and (z.request_id=r.id or (r.bottle_id is not null and exists(select 1 from owner_data.shop_request br where br.id=z.request_id and br.bottle_id=r.bottle_id))) order by z.created_at desc,z.id limit 1) rev on true
  where r.status in ('BOUGHT','CONFIRMED','REJECTED','CANCELLED')
 ), filtered as (
  select * from base z where (v_status='ALL' or (v_status='PURCHASED' and z.status in ('BOUGHT','CONFIRMED') and z.purchase_date is not null) or (v_status='DELIVERED' and z.status='CONFIRMED' and z.date_type='DELIVERY') or (v_status in ('ALL','COMPLETED') and z.status='CONFIRMED' and (not z.legacy or z.manual_closed_at is not null) and not z.reversed) or (v_status in ('ALL','CANCELLED') and z.status in ('REJECTED','CANCELLED')) or (v_status in ('ALL','LEGACY') and z.status='CONFIRMED' and z.legacy and z.manual_closed_at is null and not z.reversed) or (v_status in ('ALL','REVERSED') and z.status='CONFIRMED' and z.reversed)) 
  and (v_item is null or z.product=v_item) and (v_worker is null or v_worker=any(z.people_ids)) and (v_farm is null or z.farm=v_farm) and (v_month is null or to_char(case when v_status='PURCHASED' or z.status='BOUGHT' then z.purchase_date else z.closed_on end,'YYYY-MM')=v_month)
 ), page as (select * from filtered order by (case when v_status='PURCHASED' or status='BOUGHT' then purchase_date else closed_on end) desc nulls last,id desc limit 60 offset v_offset)
 select jsonb_build_object('rows',coalesce((select jsonb_agg(to_jsonb(x)-'people_ids' order by (case when v_status='PURCHASED' or x.status='BOUGHT' then x.purchase_date else x.closed_on end) desc nulls last,x.id desc) from page x),'[]'::jsonb),
 'total',(select count(*) from filtered),'products',coalesce((select jsonb_agg(product order by product) from (select distinct product from base) z),'[]'::jsonb),
 'workers',coalesce((select jsonb_agg(jsonb_build_object('id',w.id,'name',w.name) order by w.name,w.id) from public.hub_worker w where exists(select 1 from base z where w.id=any(z.people_ids))),'[]'::jsonb)) into v_result;
 return v_result;
end $function$;
COMMIT;
