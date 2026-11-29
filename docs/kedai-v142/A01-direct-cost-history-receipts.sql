-- v142 candidate A01. NOT applied. Only test on isolated database.
BEGIN;
DO $guard$ BEGIN
IF md5(pg_get_functiondef('public.shop_owner_month_card(jsonb)'::regprocedure)) IS DISTINCT FROM 'a97afd4b1234899e5c12d7e3c6995cd2' THEN RAISE EXCEPTION 'Baseline function changed: shop_owner_month_card'; END IF;
IF md5(pg_get_functiondef('public.shop_owner_month_close(jsonb)'::regprocedure)) IS DISTINCT FROM 'c1d3e8ecc546e75a8b56d1c73ee1de5b' THEN RAISE EXCEPTION 'Baseline function changed: shop_owner_month_close'; END IF;
IF md5(pg_get_functiondef('public.shop_owner_purchase_history(jsonb)'::regprocedure)) IS DISTINCT FROM '7f3bf5a0859a8da7bb7303f5b3732788' THEN RAISE EXCEPTION 'Baseline function changed: shop_owner_purchase_history'; END IF;
IF md5(pg_get_functiondef('owner_data.shop_wh_direct_edit_state(uuid)'::regprocedure)) IS DISTINCT FROM 'bd4b6b0f3c8007ea1aba961c4a324710' THEN RAISE EXCEPTION 'Baseline function changed: shop_wh_direct_edit_state'; END IF;
IF md5(pg_get_functiondef('owner_data.shop_wh_edit_direct(jsonb)'::regprocedure)) IS DISTINCT FROM 'da022203b88f9d9f6aa4474792e5962d' THEN RAISE EXCEPTION 'Baseline function changed: shop_wh_edit_direct'; END IF;
END $guard$;
CREATE OR REPLACE FUNCTION public.shop_owner_month_card(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare m text:=p->>'month'; wid uuid:=nullif(p->>'worker_id','')::uuid; w record; personal jsonb; cash jsonb; shared jsonb; loans jsonb; pending jsonb; pt numeric; ct numeric; ft numeric; fr numeric; shown numeric; locked boolean; snap jsonb; issues text[]:='{}'; shared_review jsonb:='[]'::jsonb; today date:=(now() at time zone 'Asia/Kuala_Lumpur')::date;
begin
if auth.uid() is null or not public.shop_is_manager() then raise exception 'Not allowed';end if;
if m is null or m !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' or m<'2026-11' or m>to_char(today,'YYYY-MM') then raise exception 'Select a month from November 2026 to current month';end if;
locked:=public.salary_month_locked(m);
if wid is null then return jsonb_build_object('month',m,'locked',locked,'today',today,'workers',coalesce((select jsonb_agg(to_jsonb(z) order by z.farm,z.worker_name) from owner_data.shop_month_workers(m) z),'[]'::jsonb));end if;
select * into w from owner_data.shop_month_workers(m) where worker_id=wid;if not found then raise exception 'Worker not in the AD monthly roster';end if;
select coalesce(jsonb_agg(jsonb_build_object('date',s.data->>'date','item',coalesce(nullif(s.data->>'description',''),e.item,'Salary personal expense'),'qty',e.qty,'unit_price',e.unit_price,'item_id',coalesce(e.option_id,r.option_id),'request_id',r.id,'amount',(s.data->>'amount')::numeric,'source',case when e.id is null then 'SALARY' else 'KEDAI' end,'detail',r.detail,'receipt_pending',false,'receipt_issue',exists(select 1 from owner_data.shop_delivery_ack a where a.request_id=r.id and nullif(btrim(a.last_note),'') is not null and owner_data.shop_delivery_valid(a.request_id))) order by s.data->>'date',s.id),'[]'::jsonb),coalesce(sum((s.data->>'amount')::numeric),0)
into personal,pt from public.salary_personal s
left join lateral(select e.* from owner_data.shop_entry e where e.personal_id=s.id and e.voided_at is null order by e.created_at,e.id limit 1) e on true
left join lateral(select r.* from owner_data.shop_request r where r.entry_id=e.id and r.worker_id=wid order by r.created_at,r.id limit 1) r on true
where s.worker_id=wid and s.month=m and s.voided_at is null;
select coalesce(jsonb_agg(jsonb_build_object('date',e.buy_date,'item',e.item,'qty',e.qty,'amount',e.amount,'detail',r.detail,'item_id',coalesce(e.option_id,r.option_id),'request_id',r.id) order by e.buy_date,e.id),'[]'::jsonb),coalesce(sum(e.amount),0) into cash,ct
from owner_data.shop_entry e join lateral(select r.* from owner_data.shop_request r where r.entry_id=e.id and r.worker_paid and r.status='CONFIRMED' order by r.created_at limit 1) r on true where e.worker_id=wid and e.voided_at is null and e.personal_id is null and to_char(e.buy_date,'YYYY-MM')=m;
with f as(select s.*,owner_data.shop_month_food_ids(m,s.data) ids from public.salary_food s where s.month=m and s.voided_at is null),
mine as(select f.*,(f.data->>'total')::numeric/cardinality(f.ids) share from f where wid=any(f.ids))
select coalesce(jsonb_agg(jsonb_build_object('date',f.data->>'date','item',concat_ws(' · ',nullif(f.data->>'vendor',''),nullif(f.data->>'description','')),'amount',round(f.share,2),'n',cardinality(f.ids),'items',coalesce((select jsonb_agg(jsonb_build_object('item',coalesce(o.label,r.custom_name),'qty',r.qty) order by r.id) from owner_data.shop_share sh join owner_data.shop_request r on r.share_id=sh.id left join public.hub_option o on o.id=r.option_id where sh.food_id=f.id and sh.voided_at is null and r.status='CONFIRMED'),'[]'::jsonb)) order by f.data->>'date',f.id),'[]'::jsonb),coalesce(sum(f.share),0),coalesce(sum(round(f.share,2)),0)
into shared,fr,shown from mine f;
ft:=ceil((round(fr*100000)/1000)/10-0.000001)/10;
-- A stored recipient list and live Salary membership may legitimately differ as rosters change.
-- Do not turn a discrepancy into a final worker charge. Preserve the source, show a separate management review.
if m < '2026-11' or locked then
with f as(select s.*,owner_data.shop_month_food_ids(m,s.data) live, array(select value::uuid from jsonb_array_elements_text(coalesce(s.data->'workerIds','[]'::jsonb)) order by value::uuid) stored from public.salary_food s where s.month=m and s.voided_at is null and jsonb_typeof(s.data->'workerIds')='array') select coalesce(jsonb_agg(jsonb_build_object('date',data->>'date','item',concat_ws(' · ',nullif(data->>'vendor',''),nullif(data->>'description','')),'stored_count',cardinality(stored),'live_count',cardinality(live)) order by data->>'date',id),'[]'::jsonb) into shared_review from f where (wid=any(live) or wid=any(stored)) and (not(live @> stored and stored @> live));
end if;
if jsonb_array_length(shared_review)>0 then shared:='[]'::jsonb;ft:=0;shown:=0;issues:=array_append(issues,'SHARED_MEMBERSHIP_REVIEW');end if;
if locked then
select data into snap from public.salary_payslip where worker_id=wid and month=m and voided_at is null order by created_at desc limit 1;
if snap is null or not(snap?'persD') or not(snap?'food') then issues:=array_append(issues,'LOCKED_PAYSLIP_MISSING');
elsif abs((snap->>'persD')::numeric-round(pt,2))>0.005 or (jsonb_array_length(shared_review)=0 and abs((snap->>'food')::numeric-ft)>0.005) then issues:=array_append(issues,'LOCKED_TOTAL_MISMATCH');end if;
end if;
if exists(select 1 from owner_data.shop_entry e join public.salary_personal s on s.id=e.personal_id where e.worker_id=wid and e.voided_at is null and s.month=m and (s.voided_at is not null or s.worker_id<>wid)) then issues:=array_append(issues,'LINKED_DEDUCTION_CHANGED');end if;
select coalesce(jsonb_agg(jsonb_build_object('date',ph.delivered_on,'item',ph.model,'item_id',r.option_id,'request_id',r.id,'amount',ph.agreed_sell,'deposit',ph.deposit,'principal',ph.agreed_sell-ph.deposit,'monthly',ph.monthly,'start_month',ph.start_month) order by ph.delivered_on),'[]'::jsonb) into loans
from owner_data.shop_wh_phone ph join owner_data.shop_request r on r.id=ph.request_id join public.salary_loan_txn t on t.id=ph.loan_id and t.voided_at is null where r.worker_id=wid and ph.stage='DELIVERED' and to_char(ph.delivered_on,'YYYY-MM')=m;
select coalesce(jsonb_agg(jsonb_build_object('date',owner_data.shop_ask(r),'item',coalesce(o.label,r.custom_name),'qty',r.qty,'status',case when coalesce(r.buy->>'fulfilled_pending','')='true' then 'AMOUNT_PENDING' else r.status end,'item_id',r.option_id,'request_id',r.id,'detail',r.detail,'ordered',exists(select 1 from owner_data.shop_wh_order a where a.request_id=r.id and a.received_qty+a.cancelled_qty<a.qty)) order by owner_data.shop_ask(r),r.created_at),'[]'::jsonb) into pending
from owner_data.shop_request r left join public.hub_option o on o.id=r.option_id where r.worker_id=wid and r.status in ('REQUESTED','BOUGHT') and owner_data.shop_ask(r)<((m||'-01')::date+interval '1 month')::date;
if exists(select 1 from jsonb_array_elements(personal) z where coalesce((z->>'receipt_issue')::boolean,false)) then issues:=array_append(issues,'RECEIPT_DISCREPANCY');end if;
if exists(select 1 from owner_data.shop_request r where r.worker_id=wid and r.status='BOUGHT' and r.buy->>'fulfilled_pending'='true' and r.buy->>'salary_month'=m) then issues:=array_append(issues,'DELIVERED_AMOUNT_PENDING');end if;
if exists(select 1 from owner_data.shop_entry e join public.salary_personal s on s.id=e.personal_id where e.worker_id=wid and e.voided_at is null and s.month=m and s.voided_at is null and e.amount is distinct from (s.data->>'amount')::numeric) then issues:=array_append(issues,'LINKED_AMOUNT_MISMATCH');end if;
return jsonb_build_object('month',m,'today',today,'locked',locked,'worker',to_jsonb(w),'personal',personal,'cash',cash,'shared',shared,'instalments',loans,'pending',pending,'personal_total',round(pt,2),'cash_total',round(ct,2),'shared_total',case when jsonb_array_length(shared_review)>0 then null else ft end,'shared_review',shared_review,'shared_rounding',round(ft-shown,2),'salary_total',case when jsonb_array_length(shared_review)>0 then null else round(pt,2)+ft end,'locked_personal',snap->'persD','locked_shared',snap->'food','issues',to_jsonb(issues));
end $function$;

CREATE OR REPLACE FUNCTION public.shop_owner_month_close(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare m text:=p->>'month'; today date:=(now() at time zone 'Asia/Kuala_Lumpur')::date; wr record; c jsonb; cards jsonb:='[]'::jsonb; personal_total numeric:=0; shared_total numeric:=0; cash_total numeric:=0; salary_n int; salary_sum numeric; outside_n int; pending_n int; amount_n int; ack_n int; issue_n int; shared_cost numeric; bad_n int:=0; locked boolean; pending_rows jsonb;
begin
 if auth.uid() is null or not public.shop_is_manager() then raise exception 'Not allowed';end if;
 perform owner_data.require_shop('shop_month_close',jsonb_build_object('month',m));
 if m is null or m !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' or m<'2026-11' or m>to_char(today,'YYYY-MM') then raise exception 'Select valid month';end if;
 locked:=public.salary_month_locked(m);
 for wr in select * from owner_data.shop_month_workers(m) order by farm,worker_name loop
  c:=public.shop_owner_month_card(jsonb_build_object('month',m,'worker_id',wr.worker_id));
  personal_total:=personal_total+coalesce((c->>'personal_total')::numeric,0);shared_total:=shared_total+coalesce((c->>'shared_total')::numeric,0);cash_total:=cash_total+coalesce((c->>'cash_total')::numeric,0);
  if jsonb_array_length(c->'issues')>0 then bad_n:=bad_n+1;end if;
  cards:=cards||jsonb_build_array(to_jsonb(wr)||jsonb_build_object('personal_total',c->'personal_total','shared_total',c->'shared_total','salary_total',c->'salary_total','cash_total',c->'cash_total','personal_count',jsonb_array_length(c->'personal'),'pending_count',jsonb_array_length(c->'pending'),'issues',c->'issues'));
 end loop;
 select count(*),coalesce(sum((s.data->>'amount')::numeric),0),count(*) filter(where not exists(select 1 from owner_data.shop_month_workers(m) x where x.worker_id=s.worker_id)) into salary_n,salary_sum,outside_n from public.salary_personal s where s.month=m and s.voided_at is null;
 select coalesce(sum((f.data->>'total')::numeric),0) into shared_cost from public.salary_food f where f.month=m and f.voided_at is null;
 select count(*) into pending_n from owner_data.shop_request r where r.status in ('REQUESTED','BOUGHT') and owner_data.shop_ask(r)<((m||'-01')::date+interval '1 month')::date and not coalesce(r.buy->>'fulfilled_pending'='true',false);
 select count(*),coalesce(jsonb_agg(jsonb_build_object('id',r.id,'worker',w.name,'farm',r.farm_code,'item',coalesce(o.label,r.custom_name),'date',owner_data.shop_ask(r)) order by w.name),'[]'::jsonb) into amount_n,pending_rows from owner_data.shop_request r join public.hub_worker w on w.id=r.worker_id left join public.hub_option o on o.id=r.option_id where r.status='BOUGHT' and r.buy->>'fulfilled_pending'='true' and r.buy->>'salary_month'=m;
 select 0,count(*) into ack_n,issue_n from owner_data.shop_delivery_ack a join owner_data.shop_request r on r.id=a.request_id where nullif(btrim(a.last_note),'') is not null and owner_data.shop_delivery_valid(a.request_id) and (exists(select 1 from owner_data.shop_entry e join public.salary_personal s on s.id=e.personal_id where e.id=r.entry_id and s.month=m and s.voided_at is null) or exists(select 1 from owner_data.shop_share sh join public.salary_food f on f.id=sh.food_id where sh.id=r.share_id and f.month=m and f.voided_at is null));
 return jsonb_build_object('month',m,'locked',locked,'workers',cards,'worker_count',jsonb_array_length(cards),'salary_personal_count',salary_n,'salary_personal_total',salary_sum,'card_personal_total',personal_total,'outside_roster_count',outside_n,'shared_actual_cost',shared_cost,'shared_charged_total',shared_total,'cash_total',cash_total,'pending_requests',pending_n,'amount_pending',amount_n,'amount_pending_rows',pending_rows,'receipt_pending',ack_n,'receipt_issues',issue_n,'workers_with_issues',bad_n,'personal_reconciled',outside_n=0 and abs(salary_sum-personal_total)<0.005,'review_required',bad_n>0 or amount_n>0 or issue_n>0 or outside_n>0 or abs(salary_sum-personal_total)>=0.005);
end $function$;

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
   hroute.batch_id as stock_edit_batch_id,hroute.group_id as receipt_edit_group_id,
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
  left join lateral (
   select case when b.source='RECEIPT' and oo.stock_order and oo.receipt_group_id is null and oo.request_id is null
      and (select count(*) from owner_data.shop_wh_batch bb where bb.order_id=oo.id)=1
      and (select count(*) from owner_data.shop_wh_receipt rr where rr.order_id=oo.id)=1
      and exists(select 1 from owner_data.shop_wh_receipt rr where rr.order_id=oo.id and rr.batch_id=b.id and rr.request_id is null)
      then b.id end batch_id,oo.receipt_group_id group_id
   from owner_data.shop_wh_order oo left join owner_data.shop_wh_batch b on b.order_id=oo.id and b.id::text=r.buy->>'batch_id'
   where oo.id=coalesce((select b2.order_id from owner_data.shop_wh_batch b2 where b2.id::text=r.buy->>'batch_id'),
      (select case when count(distinct rr.order_id)=1 then (array_agg(distinct rr.order_id))[1] end from owner_data.shop_wh_receipt rr where rr.id=r.wh_receipt_parent or rr.request_id=r.id))
  ) hroute on true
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

CREATE OR REPLACE FUNCTION owner_data.shop_wh_direct_edit_state(p_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
DECLARE r owner_data.shop_request; m owner_data.shop_payment; raw jsonb; rd date; v_item text; delivered boolean; protected_v boolean; fc owner_data.farm_cost; amount_editable boolean;
BEGIN
 SELECT * INTO r FROM owner_data.shop_request WHERE id=p_id;
 SELECT * INTO m FROM owner_data.shop_payment WHERE id=r.pay_id AND voided_at IS NULL;
 delivered:=r.status='CONFIRMED';
 IF r.id IS NULL OR r.status NOT IN ('BOUGHT','CONFIRMED') OR r.bottle_id IS NOT NULL OR (NOT delivered AND (r.entry_id IS NOT NULL OR r.cost_id IS NOT NULL OR r.share_id IS NOT NULL OR r.handed_at IS NOT NULL OR r.worker_paid)) OR r.wh_receipt_parent IS NOT NULL OR m.id IS NULL OR m.purpose<>'PURCHASE' OR r.buy_price IS NULL OR nullif(r.buy->>'date','') IS NULL OR coalesce(r.buy->>'fulfilled_pending','')='true' OR (SELECT count(*) FROM owner_data.shop_request WHERE pay_id=m.id)<>1 OR EXISTS(SELECT 1 FROM owner_data.shop_wh_alloc WHERE request_id=r.id) OR EXISTS(SELECT 1 FROM owner_data.shop_wh_pay WHERE payment_id=m.id) OR EXISTS(SELECT 1 FROM owner_data.shop_wh_order WHERE request_id=r.id) OR EXISTS(SELECT 1 FROM owner_data.shop_wh_receipt WHERE request_id=r.id) OR EXISTS(SELECT 1 FROM owner_data.shop_wh_phone WHERE request_id=r.id) OR EXISTS(SELECT 1 FROM owner_data.shop_wh_review_resolution WHERE request_id=r.id) OR (NOT delivered AND EXISTS(SELECT 1 FROM owner_data.shop_delivery_ack WHERE request_id=r.id)) OR (delivered AND (r.legacy OR r.kind NOT IN ('FARM','PERSONAL','SHARED','FOOD') OR NOT owner_data.shop_delivery_valid(r.id) OR r.handed_at IS NULL)) THEN RAISE EXCEPTION 'Only an ordinary direct purchase with its own payment can be edited here';END IF;
 rd:=(r.buy->>'date')::date;
 protected_v:=m.source NOT IN ('MGMT','PETTY') OR m.reimb_id IS NOT NULL OR coalesce(owner_data.shop_reimbursed_amount(m.id),0)>0 OR EXISTS(SELECT 1 FROM owner_data.shop_wh_refund WHERE payment_id=m.id) OR EXISTS(SELECT 1 FROM owner_data.shop_refund_promise WHERE payment_id=m.id) OR public.salary_month_locked(to_char(rd,'YYYY-MM')) OR public.salary_month_locked(to_char(m.paid_on,'YYYY-MM')) OR (delivered AND (public.salary_month_locked(to_char(r.handed_at AT TIME ZONE 'Asia/Kuala_Lumpur','YYYY-MM')) OR EXISTS(SELECT 1 FROM owner_data.farm_cost f WHERE f.id=r.cost_id AND public.salary_month_locked(to_char(f.buy_date,'YYYY-MM'))) OR EXISTS(SELECT 1 FROM owner_data.shop_entry e WHERE e.id=r.entry_id AND public.salary_month_locked(to_char(e.buy_date,'YYYY-MM'))) OR EXISTS(SELECT 1 FROM owner_data.shop_share sh WHERE sh.id=r.share_id AND public.salary_month_locked(to_char(sh.buy_date,'YYYY-MM')))));
 IF coalesce(protected_v,true) AND NOT delivered THEN RAISE EXCEPTION 'Original payment or salary month protected; use reconciliation';END IF;
 IF m.amount<>round(r.qty*r.buy_price,2) THEN RAISE EXCEPTION 'Original purchase and payment differ; review separately';END IF;
 SELECT * INTO fc FROM owner_data.farm_cost WHERE id=r.cost_id AND voided_at IS NULL;
 amount_editable:=delivered AND NOT coalesce(protected_v,true) AND r.kind='FARM' AND r.entry_id IS NULL AND r.share_id IS NULL AND NOT r.worker_paid
 AND fc.id IS NOT NULL AND fc.request_id=r.id AND fc.farm_code=r.farm_code AND fc.qty=r.qty AND fc.unit_price=r.buy_price AND fc.amount=round(r.qty*r.buy_price,2)
 AND (SELECT count(*) FROM owner_data.shop_request x WHERE x.cost_id=fc.id)=1 AND rd<=fc.buy_date;
 SELECT label INTO v_item FROM public.hub_option WHERE id=r.option_id;
 raw:=jsonb_build_object('request',to_jsonb(r),'payment',to_jsonb(m),'delivered',delivered,'financial_protected',coalesce(protected_v,true),'farm_cost',to_jsonb(fc),'amount_date_editable',coalesce(amount_editable,false));
 RETURN jsonb_build_object('direct',true,'token',md5(raw::text),'snapshot',raw,'restricted',delivered,'amount_date_editable',coalesce(amount_editable,false),'delivery_date',fc.buy_date,'payer_editable',delivered AND NOT coalesce(protected_v,true),'reserved',0,'payer',CASE WHEN m.source='PETTY' THEN 'Petty Cash' ELSE m.payer END,'paid_amount',m.amount,'paid_on',m.paid_on,'payment_id',m.id,'batch',jsonb_build_object('option_id',r.option_id,'original_qty',r.qty,'on_hand',r.qty,'unit_cost',r.buy_price,'received_on',rd,'stock_spec',coalesce(r.detail,'')),'order',jsonb_build_object('item',coalesce(v_item,r.custom_name),'supplier',coalesce(r.buy->>'supplier',''),'ref',r.buy->>'ref'));
END; $function$;

CREATE OR REPLACE FUNCTION owner_data.shop_wh_edit_direct(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE rid uuid:=(p->>'request_id')::uuid; r owner_data.shop_request; m owner_data.shop_payment; s jsonb; z jsonb; c numeric; d date; pd date; amt numeric; norm text; sup text; rr text; fc owner_data.farm_cost; fin_changed boolean; today date:=(now() at time zone 'Asia/Kuala_Lumpur')::date;
BEGIN
 IF auth.uid() IS NULL OR NOT public.shop_is_manager() OR NOT coalesce((p->>'verified')::boolean,false) THEN RAISE EXCEPTION 'Confirm verified original purchase correction';END IF;
 SELECT * INTO r FROM owner_data.shop_request WHERE id=rid FOR UPDATE;
 SELECT * INTO m FROM owner_data.shop_payment WHERE id=r.pay_id FOR UPDATE;
 IF r.cost_id IS NOT NULL THEN SELECT * INTO fc FROM owner_data.farm_cost WHERE id=r.cost_id FOR UPDATE;END IF;
 s:=owner_data.shop_wh_direct_edit_state(rid);
 IF p->>'expected_token' IS DISTINCT FROM s->>'token' THEN RAISE EXCEPTION 'Purchase changed — reopen edit';END IF;
 c:=(p->>'unit_cost')::numeric;d:=(p->>'received_on')::date;pd:=(p->>'paid_on')::date;amt:=(p->>'paid_amount')::numeric;norm:=owner_data.shop_payer(p->>'payer');sup:=nullif(btrim(coalesce(p->>'supplier','')),'');rr:=nullif(btrim(coalesce(p->>'receipt_ref','')),'');
 IF (p->>'qty')::numeric IS DISTINCT FROM r.qty OR coalesce(p->>'stock_spec','') IS DISTINCT FROM coalesce(r.detail,'') THEN RAISE EXCEPTION 'Original request quantity and specification protected; reconcile request separately';END IF;
 IF c IS NULL OR c<=0 OR c>5000 OR c<>round(c,2) OR d IS NULL OR d>today OR pd IS NULL OR pd>today OR norm IS NULL OR amt IS DISTINCT FROM round(r.qty*c,2) OR length(coalesce(sup,''))>100 OR length(coalesce(rr,''))>80 THEN RAISE EXCEPTION 'Verify quantity, buy price and actual full payment; partial/unpaid direct purchases require separate reconciliation';END IF;
 IF (s->>'restricted')::boolean THEN
  fin_changed:=c IS DISTINCT FROM r.buy_price OR d IS DISTINCT FROM (r.buy->>'date')::date OR pd IS DISTINCT FROM m.paid_on OR amt IS DISTINCT FROM m.amount;
  IF fin_changed THEN
   IF NOT coalesce((s->>'amount_date_editable')::boolean,false) THEN RAISE EXCEPTION 'Delivered purchase: amount and dates require reconciliation';END IF;
   IF d>fc.buy_date OR public.salary_month_locked(to_char(d,'YYYY-MM')) OR public.salary_month_locked(to_char(pd,'YYYY-MM')) THEN RAISE EXCEPTION 'Check purchase date against actual delivery and open months';END IF;
  END IF;
  IF norm IS DISTINCT FROM (CASE WHEN m.source='PETTY' THEN 'PETTY' ELSE m.payer END) AND NOT coalesce((s->>'payer_editable')::boolean,false) THEN RAISE EXCEPTION 'Original payment protected; use financial reconciliation';END IF;
 ELSE
  IF public.salary_month_locked(to_char(d,'YYYY-MM')) OR public.salary_month_locked(to_char(pd,'YYYY-MM')) THEN RAISE EXCEPTION 'Selected month is locked';END IF;
 END IF;
 IF (s->>'restricted')::boolean THEN
  IF fin_changed THEN
   UPDATE owner_data.shop_request SET buy_price=c,buy=(coalesce(buy,'{}'::jsonb)-'supplier'-'ref')||jsonb_strip_nulls(jsonb_build_object('price',c,'date',d,'supplier',sup,'ref',rr)) WHERE id=rid;
   IF c IS DISTINCT FROM r.buy_price THEN UPDATE owner_data.farm_cost SET unit_price=c,amount=round(fc.qty*c,2) WHERE id=fc.id;END IF;
   UPDATE owner_data.shop_payment SET amount=amt,paid_on=pd WHERE id=m.id;
  ELSE
   UPDATE owner_data.shop_request SET buy=(coalesce(buy,'{}'::jsonb)-'supplier'-'ref')||jsonb_strip_nulls(jsonb_build_object('supplier',sup,'ref',rr)) WHERE id=rid;
  END IF;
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
COMMIT;
