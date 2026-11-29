-- v138: completion is a derived state; no historical financial or receipt records rewritten.
BEGIN;
DO $guard$ BEGIN
IF md5(pg_get_functiondef('public.shop_leader_delivery_action(jsonb)'::regprocedure)) IS DISTINCT FROM '59693bdc055ce106a46251c8d9ec0446' THEN RAISE EXCEPTION 'Live function changed: shop_leader_delivery_action'; END IF;
IF md5(pg_get_functiondef('public.shop_owner_board(jsonb)'::regprocedure)) IS DISTINCT FROM '96dec8f84653d89379d97f4e4d1b644a' THEN RAISE EXCEPTION 'Live function changed: shop_owner_board'; END IF;
IF md5(pg_get_functiondef('public.shop_owner_purchase_history(jsonb)'::regprocedure)) IS DISTINCT FROM 'b4da8f6f8dbd34aab4aa0fca91e82c4b' THEN RAISE EXCEPTION 'Live function changed: shop_owner_purchase_history'; END IF;
END $guard$;
CREATE OR REPLACE FUNCTION public.shop_owner_board(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_today date := (now() at time zone 'Asia/Kuala_Lumpur')::date;
begin
  perform owner_data.require_shop('shop_board', '{}'::jsonb);
  return jsonb_build_object(
    'today', v_today, 'close_pending','[]'::jsonb, 'food_round', owner_data.shop_food_round(v_today), 'deliveries',owner_data.shop_delivery_json(null),
    'trip_day', (select (value)::int from owner_data.shop_setting where key = 'trip_day'),
    'me', (select jsonb_build_object('id', u.id, 'role', u.role) from public.hub_app_user u where u.id = auth.uid()),
    'items', owner_data.shop_items_json(true),
    'leaders', coalesce((select jsonb_agg(jsonb_build_object('worker_id', l.worker_id, 'name', w.name, 'role', l.role, 'farm', l.farm_code, 'pin_set', l.pin_hash is not null) order by l.role desc, l.farm_code, w.name)
                         from owner_data.shop_leader l join public.hub_worker w on w.id = l.worker_id), '[]'::jsonb),
    'phones', coalesce((select jsonb_agg(jsonb_build_object('id', d.id, 'code', upper(left(replace(d.device_key::text,'-',''), 6)), 'status', d.status,
                          'worker_id', d.worker_id, 'person', (select w.name from public.hub_worker w where w.id = d.worker_id), 'label', d.label,
                          'farms', to_jsonb(owner_data.shop_phone_farms(d)), 'requested_at', d.requested_at, 'last_seen', d.last_seen) order by d.status, d.requested_at desc)
                        from owner_data.shop_device d), '[]'::jsonb),
    'all_workers', coalesce((select jsonb_agg(jsonb_build_object('id', w.id, 'name', w.name, 'farm', owner_data.shop_worker_farm(w.id)) order by w.name)
                             from public.hub_worker w where w.voided_at is null and (w.stop_date is null or w.stop_date > v_today)
                               and owner_data.shop_worker_farm(w.id) in ('AD 1','AD 2','AD 3')), '[]'::jsonb),
    'workers', jsonb_build_object('AD 1', owner_data.shop_farm_workers('AD 1'), 'AD 2', owner_data.shop_farm_workers('AD 2'), 'AD 3', owner_data.shop_farm_workers('AD 3')),
    'lines', coalesce((select jsonb_agg(owner_data.shop_line_json(r) order by r.created_at) from owner_data.shop_request r
                       where r.status in ('REQUESTED','BOUGHT') or (r.status = 'REJECTED' and r.decided_at > now() - interval '14 days')), '[]'::jsonb),
    'written', jsonb_build_object(
       'personal', coalesce((select jsonb_agg(jsonb_build_object('id', e.id, 'farm', e.farm_code, 'worker', w.name, 'item', e.item, 'qty', e.qty, 'amount', e.amount, 'date', e.buy_date, 'void', e.voided_at is not null, 'protected_original', exists(select 1 from owner_data.shop_request_reset_audit a where a.snapshot->'request'->>'legacy'='true' and a.snapshot->'entry'->>'id'=e.id::text),
         'asked', (select owner_data.shop_ask(r) from owner_data.shop_request r where r.entry_id = e.id limit 1),
         'req_id', (select r.id from owner_data.shop_request r where r.entry_id = e.id and r.legacy limit 1)) order by e.created_at desc)
                             from owner_data.shop_entry e join public.hub_worker w on w.id = e.worker_id where (e.created_at > now() - interval '35 days' or e.buy_date >= date '2026-10-31')), '[]'::jsonb),
       'shared', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'farm', s.farm_code, 'item', s.item, 'amount', s.amount, 'date', s.buy_date, 'n', cardinality(s.worker_ids), 'void', s.voided_at is not null,
         'asked', (select min(owner_data.shop_ask(r)) from owner_data.shop_request r where r.share_id = s.id)) order by s.created_at desc)
                           from owner_data.shop_share s where (s.created_at > now() - interval '35 days' or s.buy_date >= date '2026-10-31')), '[]'::jsonb),
       'farm', coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'farm', c.farm_code, 'item', c.item, 'qty', c.qty, 'amount', c.amount, 'date', c.buy_date, 'void', c.voided_at is not null,
         'asked', (select min(owner_data.shop_ask(r)) from owner_data.shop_request r where r.cost_id = c.id), 'farm_recipients',(select owner_data.shop_farm_recipient_names(r.farm_recipient_ids) from owner_data.shop_request r where r.cost_id=c.id limit 1)) order by c.created_at desc)
                         from owner_data.farm_cost c where (c.created_at > now() - interval '35 days' or c.buy_date >= date '2026-10-31')), '[]'::jsonb)),
    'att', coalesce((select jsonb_object_agg(f, jsonb_build_object(
              'work', (select count(*) from public.salary_attendance a where a.work_date = v_today and a.code = 'ad' and owner_data.shop_worker_farm(a.worker_id) = f),
              'half', (select count(*) from public.salary_attendance a where a.work_date = v_today and a.code = 'ad_half' and owner_data.shop_worker_farm(a.worker_id) = f),
              'off',  (select count(*) from public.salary_attendance a where a.work_date = v_today and a.code = 'off' and owner_data.shop_worker_farm(a.worker_id) = f)))
            from unnest(array['AD 1','AD 2','AD 3']) f), '{}'::jsonb));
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

CREATE OR REPLACE FUNCTION public.shop_leader_delivery_action(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare who jsonb; actor_id uuid; dev uuid; farm_v text; op uuid:=(p->>'op_id')::uuid; old owner_data.shop_leader_submit; digest_v jsonb; res jsonb; action_v text:=p->>'action'; x jsonb; r owner_data.shop_request; ack owner_data.shop_delivery_ack; q numeric; expected numeric; note_v text; n int:=0;
begin
 who:=owner_data.shop_photo_actor(p);actor_id:=(who->>'actor')::uuid;dev:=(who->>'device')::uuid;farm_v:=who->>'farm';
 if op is null then raise exception 'Operation ID required';end if;
 digest_v:=jsonb_build_object('hash',md5((p-'device_key')::text));
 perform pg_advisory_xact_lock(27112026,64);
 select * into old from owner_data.shop_leader_submit where id=op;
 if found then
  if old.actor is distinct from actor_id or old.device_id is distinct from dev or old.farm<>farm_v or old.payload<>digest_v then raise exception 'Operation already used';end if;
  return old.result;
 end if;
 if action_v='EDIT_QTY' then
  select * into r from owner_data.shop_request where id=(p->>'request_id')::uuid and farm_code=farm_v for update;
  q:=(p->>'qty')::numeric;expected:=(p->>'expected_qty')::numeric;
  if r.id is null or not owner_data.shop_leader_qty_editable(r) or expected is distinct from r.qty then raise exception 'Request changed or already being purchased — refresh';end if;
  if not owner_data.shop_valid_order_qty(r.kind,r.option_id,q) or q>(case when r.kind='PERSONAL' then 20 else 999 end) then raise exception 'Invalid quantity';end if;
  if q<>r.qty then
   insert into owner_data.shop_leader_qty_change(request_id,op_id,old_qty,new_qty,device_id,actor) values(r.id,op,r.qty,q,dev,actor_id);
   update owner_data.shop_request set qty=q where id=r.id;
  end if;
  n:=1;
 elsif action_v in ('RECEIVE','REPORT_ISSUE') then
  if jsonb_typeof(p->'lines') is distinct from 'array' or jsonb_array_length(p->'lines') not between 1 and 100 then raise exception 'Select delivery lines';end if;
  for x in select value from jsonb_array_elements(p->'lines') order by value->>'id' loop
   select * into r from owner_data.shop_request where id=(x->>'id')::uuid and farm_code=farm_v for update;
   select * into ack from owner_data.shop_delivery_ack where request_id=r.id and farm_code=farm_v for update;
   q:=(x->>'qty')::numeric;expected:=(x->>'expected_received')::numeric;note_v:=nullif(btrim(coalesce(x->>'note','')),'');
   if ack.request_id is null or not owner_data.shop_delivery_valid(r.id) or expected is distinct from ack.received_qty or (action_v='RECEIVE' and ack.received_qty>=ack.sent_qty) then raise exception 'Delivery changed or already received — refresh';end if;
   if q is null or (q<>0 and not owner_data.shop_valid_order_qty(r.kind,r.option_id,q)) or q<0 or q>ack.sent_qty-ack.received_qty or length(note_v)>200 or ((action_v='REPORT_ISSUE' or q<ack.sent_qty-ack.received_qty) and note_v is null) then raise exception 'Check quantity and report missing goods';end if;
   insert into owner_data.shop_delivery_event(request_id,op_id,qty,note,device_id,actor) values(ack.request_id,op,q,note_v,dev,actor_id);
   update owner_data.shop_delivery_ack set received_qty=received_qty+q,last_received_at=case when q>0 then now() else last_received_at end,last_note=note_v where request_id=ack.request_id;
   n:=n+1;
  end loop;
 else raise exception 'Unknown leader action';end if;
 res:=jsonb_build_object('ok',true,'count',n,'op_id',op);
 insert into owner_data.shop_leader_submit(id,device_id,actor,farm,payload,result) values(op,dev,actor_id,farm_v,digest_v,res);
 return res;
end $function$;
COMMIT;
