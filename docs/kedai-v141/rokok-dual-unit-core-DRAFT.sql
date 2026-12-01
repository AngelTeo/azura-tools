-- DEVELOPMENT ONLY. INCOMPLETE. DO NOT APPLY TO PRODUCTION.
-- Manual single-batch allocation and delivery core, source-pinned to live definitions read on 2026-12-02 MYT.
-- Intentionally stops at ROLLBACK. This file does not repair historical allocations or change catalogue/policies.
BEGIN;
DO $verify$ BEGIN
 IF md5(pg_get_functiondef('owner_data.shop_fixed_sell_for(uuid)'::regprocedure)) IS DISTINCT FROM 'ccb5f9243fd00cd7c28f8f68a608b88d' THEN RAISE EXCEPTION 'Live definition changed: shop_fixed_sell_for'; END IF;
 IF md5(pg_get_functiondef('owner_data.shop_wh_allocate(uuid)'::regprocedure)) IS DISTINCT FROM 'cc3fb7dc6f145db6c757b55f84e84e1e' THEN RAISE EXCEPTION 'Live definition changed: shop_wh_allocate'; END IF;
 IF md5(pg_get_functiondef('owner_data.shop_wh_guard()'::regprocedure)) IS DISTINCT FROM '4873dd941c0dd7dbd4115d9c14b61369' THEN RAISE EXCEPTION 'Live definition changed: shop_wh_guard'; END IF;
 IF md5(pg_get_functiondef('owner_data.shop_wh_has_available(owner_data.shop_request)'::regprocedure)) IS DISTINCT FROM '216de428ae22530e168ed7ca128da187' THEN RAISE EXCEPTION 'Live definition changed: shop_wh_has_available'; END IF;
 IF md5(pg_get_functiondef('owner_data.shop_wh_pick_batch(uuid,uuid,integer,numeric)'::regprocedure)) IS DISTINCT FROM 'ef4fd35b4eeb797265e617eaabcf89f0' THEN RAISE EXCEPTION 'Live definition changed: shop_wh_pick_batch'; END IF;
 IF md5(pg_get_functiondef('owner_data.shop_wh_reserve(uuid,uuid,integer)'::regprocedure)) IS DISTINCT FROM 'cc3e0143e08b2d30d5e669f33ba46edc' THEN RAISE EXCEPTION 'Live definition changed: shop_wh_reserve'; END IF;
 IF md5(pg_get_functiondef('owner_data.shop_wh_split_ready(uuid,integer)'::regprocedure)) IS DISTINCT FROM '7addacdfd5a2530b16f5d7324d510258' THEN RAISE EXCEPTION 'Live definition changed: shop_wh_split_ready'; END IF;
END $verify$;
CREATE OR REPLACE FUNCTION owner_data.shop_stock_units_per_sale(p_item uuid)
RETURNS integer LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $factor$ SELECT CASE WHEN p_item IN ('cd479642-6c04-4d12-bcb7-3d929b6cb8a1'::uuid,'a043f4e4-5e0b-4e0a-a1d3-3b324aa3ba24'::uuid) THEN 3 ELSE 1 END $factor$;

CREATE OR REPLACE FUNCTION owner_data.shop_fixed_sell_for(p_item uuid)
 RETURNS numeric
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
 select case when owner_data.shop_stock_units_per_sale(o.id)=3 then 56::numeric when p.option_id is not null then case when p.price_mode='FIXED' then p.fixed_sell end
  when (o.code='ROKOK' and u.unit='SET') or (o.code='CIGARETTES' and u.unit='CARTON')
  then (select sp.price from owner_data.shop_price sp where sp.option_id=o.id and sp.is_default and sp.voided_at is null limit 1) end
 from public.hub_option o left join owner_data.shop_wh_policy p on p.option_id=o.id
 left join owner_data.shop_item_unit u on u.option_id=o.id where o.id=p_item and o.list_code='PERSONAL_ITEM'
$function$;

CREATE OR REPLACE FUNCTION owner_data.shop_wh_allocate(p_option uuid DEFAULT NULL::uuid)
 RETURNS integer
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare rr record; bb record; v_left int; v_take int; v_n int:=0; v_available int; gg record; member record; v_rep uuid; v_cents bigint; v_idx int; v_batch uuid; v_full numeric;
begin
 for rr in select r.id,r.option_id,r.qty,r.detail from owner_data.shop_request r join owner_data.shop_wh_policy pol on pol.option_id=r.option_id and pol.stock_managed and pol.opening_confirmed
 where r.status='REQUESTED' and r.kind<>'FOOD' and owner_data.shop_stock_units_per_sale(r.option_id)=1 and r.bottle_id is null and not exists(select 1 from public.hub_option o where o.id=r.option_id and o.code='WHISKEY') and owner_data.shop_wh_review(r) is null and (p_option is null or r.option_id=p_option) and owner_data.shop_photo_count(r.id)=0 and owner_data.shop_wh_spec_complete(r.option_id,r.detail)
 and not exists(select 1 from owner_data.shop_wh_order o where o.request_id=r.id and o.received_qty+o.cancelled_qty<o.qty)
 order by owner_data.shop_ask(r),r.created_at,r.id for update of r loop
 v_left:=rr.qty;
 for bb in select b.id from owner_data.shop_wh_batch b where b.option_id=rr.option_id and owner_data.shop_wh_spec(b.stock_spec)=owner_data.shop_wh_spec(rr.detail) and b.on_hand>0 order by b.received_on,b.created_at,b.id for update loop
  select b.on_hand-coalesce((select sum(a.qty) from owner_data.shop_wh_alloc a where a.batch_id=b.id and a.status='READY'),0) into v_available from owner_data.shop_wh_batch b where b.id=bb.id;
  v_take:=least(v_left,v_available);
  if v_take>0 then perform owner_data.shop_wh_reserve(rr.id,bb.id,v_take);v_left:=v_left-v_take;v_n:=v_n+v_take;end if;
  exit when v_left=0;
 end loop;
 end loop;
 -- A shared bottle is a single physical unit. Only the representative owns the allocation.
 for gg in select r.bottle_id,min(r.option_id::text)::uuid option_id,min(r.farm_code) farm, min(owner_data.shop_wh_spec(r.detail)) spec,min(owner_data.shop_ask(r)) asked,min(r.created_at) created
 from owner_data.shop_request r join public.hub_option o on o.id=r.option_id and o.code='WHISKEY'
 join owner_data.shop_wh_policy pol on pol.option_id=r.option_id and pol.stock_managed and pol.opening_confirmed
 where r.status='REQUESTED' and r.bottle_id is not null and (p_option is null or r.option_id=p_option)
 group by r.bottle_id order by asked,created,r.bottle_id loop
  perform 1 from owner_data.shop_request x where x.bottle_id=gg.bottle_id order by x.id for update;
  if exists(select 1 from owner_data.shop_request x where x.bottle_id=gg.bottle_id and (x.status<>'REQUESTED' or x.kind<>'PERSONAL' or x.qty<>1 or x.option_id is distinct from gg.option_id or x.farm_code is distinct from gg.farm or owner_data.shop_wh_spec(x.detail)<>gg.spec or owner_data.shop_wh_review(x) is not null or owner_data.shop_photo_count(x.id)>0 or x.bottle_n<>(select count(*) from owner_data.shop_request y where y.bottle_id=gg.bottle_id))) then continue;end if;
  if (select count(distinct worker_id) from owner_data.shop_request x where x.bottle_id=gg.bottle_id) not between 1 and 3 or (select count(distinct worker_id) from owner_data.shop_request x where x.bottle_id=gg.bottle_id)<>(select count(*) from owner_data.shop_request x where x.bottle_id=gg.bottle_id) then continue;end if;
  select b.id,b.unit_cost into v_batch,v_full from owner_data.shop_wh_batch b where b.option_id=gg.option_id and owner_data.shop_wh_spec(b.stock_spec)=gg.spec and b.on_hand>coalesce((select sum(z.qty) from owner_data.shop_wh_alloc z where z.batch_id=b.id and z.status='READY'),0) order by b.received_on,b.created_at,b.id limit 1 for update;
  if v_batch is null then continue;end if;
  select x.id into v_rep from owner_data.shop_request x where x.bottle_id=gg.bottle_id order by x.id limit 1;
  v_idx:=0;v_cents:=round(v_full*100)::bigint;
  insert into owner_data.shop_wh_alloc(request_id,batch_id,qty,fixed_sell) select v_rep,v_batch,1,owner_data.shop_whiskey_rate(x.bottle_n) from owner_data.shop_request x where x.id=v_rep;
  for member in select x.id,x.bottle_n from owner_data.shop_request x where x.bottle_id=gg.bottle_id order by x.id loop
   v_idx:=v_idx+1;
   update owner_data.shop_request set status='BOUGHT',bought_at=now(),bought_by=auth.uid(),pay_id=null,
    buy_price=((v_cents/member.bottle_n)+case when v_idx<=v_cents%member.bottle_n then 1 else 0 end)::numeric/100,
    sell_price=owner_data.shop_whiskey_rate(member.bottle_n),wh_fixed_sell=owner_data.shop_whiskey_rate(member.bottle_n),
    buy=jsonb_build_object('price',((v_cents/member.bottle_n)+case when v_idx<=v_cents%member.bottle_n then 1 else 0 end)::numeric/100,'date',(select received_on from owner_data.shop_wh_batch where id=v_batch),'warehouse',true,'warehouse_bottle',true,'batch_id',v_batch,'allocation_id',v_rep,'bottle_price',v_full)
   where id=member.id;
  end loop;
  v_n:=v_n+1;
 end loop;
 return v_n;
end $function$;

CREATE OR REPLACE FUNCTION owner_data.shop_wh_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare v_internal boolean:=coalesce(current_setting('owner_data.wh_internal',true),'')='1'; a owner_data.shop_wh_alloc; v_fixed numeric; v_review text;
begin
 if tg_op='DELETE' then
  if coalesce(old.buy->>'fulfilled_pending','')='true' then raise exception 'Actual delivery pending settlement cannot be deleted';end if;
  if coalesce(old.buy->>'warehouse_bottle','')='true' then raise exception 'Whole bottle warehouse history cannot be deleted';end if;
  if exists(select 1 from owner_data.shop_wh_root where request_id=old.id) or exists(select 1 from owner_data.shop_wh_part where request_id=old.id) or exists(select 1 from owner_data.shop_wh_order where request_id=old.id) or exists(select 1 from owner_data.shop_wh_alloc where request_id=old.id) or exists(select 1 from owner_data.shop_wh_review_resolution where request_id=old.id) then raise exception 'Warehouse history cannot be deleted'; end if;
  return old;
 end if;
 if owner_data.shop_reentry_entry(old.id) is not null and old.status in ('REQUESTED','BOUGHT') then
  if new.status in ('CANCELLED','REJECTED') then raise exception 'Original salary expense still exists; reconcile salary before cancelling this request';end if;
  if new.worker_id is distinct from old.worker_id or new.option_id is distinct from old.option_id or new.kind is distinct from old.kind or new.farm_code is distinct from old.farm_code or new.qty is distinct from old.qty or new.bottle_id is distinct from old.bottle_id then raise exception 'Original salary-linked request identity must remain unchanged';end if;
  if new.status='BOUGHT' and new.sell_price is not null and new.sell_price is distinct from owner_data.shop_reentry_sell(old.id) then raise exception 'Original worker amount must remain unchanged';end if;
  if new.status='CONFIRMED' and (new.entry_id is distinct from owner_data.shop_reentry_entry(old.id) or new.sell_price is distinct from owner_data.shop_reentry_sell(old.id) or new.worker_paid) then raise exception 'Original salary entry must be reused; do not deduct again';end if;
 end if;
 if coalesce(old.buy->>'warehouse_bottle','')='true' and (new.status is distinct from old.status or new.qty is distinct from old.qty or new.option_id is distinct from old.option_id or new.kind is distinct from old.kind or new.worker_id is distinct from old.worker_id or new.farm_code is distinct from old.farm_code or new.detail is distinct from old.detail or new.bottle_id is distinct from old.bottle_id or new.buy is distinct from old.buy) and (not v_internal or coalesce(current_setting('owner_data.wh_bottle_issue',true),'')<>old.bottle_id::text) then raise exception 'Use whole-bottle warehouse confirmation or reconciliation';end if;
 if coalesce(old.buy->>'fulfilled_pending','')='true' and (new.status is distinct from old.status or new.qty is distinct from old.qty or new.worker_id is distinct from old.worker_id or new.option_id is distinct from old.option_id or new.kind is distinct from old.kind or new.buy is distinct from old.buy or new.farm_code is distinct from old.farm_code or new.detail is distinct from old.detail) and (not v_internal or coalesce(current_setting('owner_data.wh_pending_finish',true),'')<>old.id::text) then raise exception 'Use pending-delivery settlement';end if;
 if not v_internal then
  if exists(select 1 from owner_data.shop_wh_order o where o.request_id=old.id and o.received_qty+o.cancelled_qty<o.qty) and (new.status is distinct from old.status or new.qty is distinct from old.qty or new.option_id is distinct from old.option_id or new.kind is distinct from old.kind or new.worker_id is distinct from old.worker_id or new.farm_code is distinct from old.farm_code or new.detail is distinct from old.detail or new.trip is distinct from old.trip) then raise exception 'Use Warehouse order actions for this ordered line'; end if;
  if old.status='REQUESTED' and new.status in ('BOUGHT','CONFIRMED') then
   if owner_data.shop_wh_review(old) is not null then raise exception 'Resolve the request review first'; end if;
   if exists(select 1 from owner_data.shop_wh_policy w where w.option_id=old.option_id and w.stock_managed) then raise exception 'Use Warehouse for stock-managed goods'; end if;
  end if;
  if old.status='BOUGHT' and new.status='REQUESTED' and ((old.wh_receipt_parent is not null or exists(select 1 from owner_data.shop_wh_receipt r where r.request_id=old.id)) or exists(select 1 from owner_data.shop_wh_alloc r where r.request_id=old.id)) then raise exception 'Use Warehouse reconciliation to undo receipt or reservation'; end if;
 end if;
 IF old.status='REQUESTED' AND new.status='BOUGHT' AND owner_data.shop_stock_units_per_sale(old.option_id)=3 THEN
   SELECT * INTO a FROM owner_data.shop_wh_alloc WHERE request_id=old.id FOR UPDATE;
   IF new.qty<>old.qty OR a.request_id IS NULL OR a.status<>'READY' OR a.qty<>new.qty*3 OR a.fixed_sell IS DISTINCT FROM 56::numeric OR new.sell_price IS DISTINCT FROM 56::numeric OR coalesce(new.buy->>'stock_units_per_sale','')<>'3' OR new.buy_price IS DISTINCT FROM (SELECT 3*b.unit_cost FROM owner_data.shop_wh_batch b WHERE b.id=a.batch_id AND b.option_id=old.option_id) THEN
     RAISE EXCEPTION 'Myanmar item requires verified complete-set stock allocation';
   END IF;
   new.wh_fixed_sell:=56;
 END IF;
 if old.status='REQUESTED' and new.status='BOUGHT' and old.kind='PERSONAL' and old.bottle_id is null then
  select fixed_sell into v_fixed from owner_data.shop_wh_policy where option_id=old.option_id and price_mode='FIXED';
  if v_fixed is not null then
   if new.sell_price is not null and new.sell_price<>v_fixed then raise exception 'Fixed selling price cannot change';end if;
   new.sell_price:=v_fixed;new.wh_fixed_sell:=v_fixed;
  end if;
 end if;
 if old.status='BOUGHT' and new.status='REQUESTED' then new.wh_fixed_sell:=null;end if;
 if old.status='BOUGHT' and new.status='CONFIRMED' then
  if not v_internal and (exists(select 1 from owner_data.shop_wh_alloc where request_id=old.id) or (old.wh_receipt_parent is not null or exists(select 1 from owner_data.shop_wh_receipt where request_id=old.id))) then raise exception 'Use Warehouse delivery confirmation';end if;
  v_review:=owner_data.shop_wh_review(old);
  if v_review is not null and not (v_internal and exists(select 1 from owner_data.shop_wh_review_resolution x where x.request_id=old.id)) then raise exception 'Resolve the request review first'; end if;
  if old.wh_fixed_sell is not null and new.sell_price is distinct from old.wh_fixed_sell then raise exception 'Fixed selling price cannot change';end if;
  select * into a from owner_data.shop_wh_alloc where request_id=old.id for update;
  IF owner_data.shop_stock_units_per_sale(old.option_id)=3 AND (a.request_id IS NULL OR a.qty<>old.qty*3 OR coalesce(old.buy->>'stock_units_per_sale','')<>'3' OR old.buy_price IS DISTINCT FROM (SELECT b.unit_cost*3 FROM owner_data.shop_wh_batch b WHERE b.id=a.batch_id AND b.option_id=old.option_id) OR new.sell_price IS DISTINCT FROM 56::numeric) THEN
    RAISE EXCEPTION 'Legacy or inconsistent Myanmar allocation: reconcile before delivery';
  END IF;
  if a.request_id is not null then
   if a.status<>'READY' or a.qty<>old.qty*owner_data.shop_stock_units_per_sale(old.option_id) then raise exception 'Invalid stock allocation'; end if;
   if a.fixed_sell is not null and new.sell_price is distinct from a.fixed_sell then raise exception 'Fixed selling price cannot change'; end if;
   update owner_data.shop_wh_batch set on_hand=on_hand-a.qty where id=a.batch_id and on_hand>=a.qty;
   if not found then raise exception 'Insufficient stock — refresh'; end if;
   update owner_data.shop_wh_alloc set status='ISSUED',issued_at=now() where request_id=old.id;
  end if;
 end if;
 return new;
end $function$;

CREATE OR REPLACE FUNCTION owner_data.shop_wh_has_available(r owner_data.shop_request)
 RETURNS boolean
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
select coalesce(r.id is not null and r.option_id is not null and owner_data.shop_photo_count(r.id)=0
and owner_data.shop_wh_spec_complete(r.option_id,r.detail)
and exists(select 1 from owner_data.shop_wh_policy p where p.option_id=r.option_id and p.stock_managed and p.opening_confirmed)
and exists(select 1 from owner_data.shop_wh_batch b where b.option_id=r.option_id
and (not (r.bottle_id is not null or owner_data.shop_wh_spec_required(r.option_id)) or owner_data.shop_wh_spec(b.stock_spec)=owner_data.shop_wh_spec(r.detail))
and b.on_hand-coalesce((select sum(a.qty) from owner_data.shop_wh_alloc a where a.batch_id=b.id and a.status='READY'),0)>=owner_data.shop_stock_units_per_sale(r.option_id)),false)
$function$;

CREATE OR REPLACE FUNCTION owner_data.shop_wh_pick_batch(p_request uuid, p_batch uuid, p_qty integer, p_sell numeric DEFAULT NULL::numeric)
 RETURNS integer
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare r owner_data.shop_request; b owner_data.shop_wh_batch; pol owner_data.shop_wh_policy; v_id uuid; v_rep uuid; v_idx int:=0; v_cents bigint; member record; n int; v_factor integer; v_stock_qty integer; v_unit_cost numeric; v_sell numeric;
begin
 select * into r from owner_data.shop_request where id=p_request for update;
 if r.id is null or r.status<>'REQUESTED' or r.kind='FOOD' or owner_data.shop_wh_review(r) is not null or p_qty is null or p_qty<1 or p_qty>r.qty then raise exception 'Request changed or invalid quantity';end if;
 if exists(select 1 from owner_data.shop_wh_order o where o.request_id=r.id and o.received_qty+o.cancelled_qty<o.qty) then raise exception 'Already ordered';end if;
 select * into b from owner_data.shop_wh_batch where id=p_batch for update;
 select * into pol from owner_data.shop_wh_policy where option_id=r.option_id;
 if b.id is null or b.option_id is distinct from r.option_id or not coalesce(pol.stock_managed,false) or not coalesce(pol.opening_confirmed,false) or ((r.bottle_id is not null or owner_data.shop_wh_spec_required(r.option_id)) and owner_data.shop_wh_spec(b.stock_spec)<>owner_data.shop_wh_spec(r.detail)) or owner_data.shop_photo_count(r.id)>0 or not owner_data.shop_wh_spec_complete(r.option_id,r.detail) then raise exception 'Choose matching verified stock and specification';end if;
 v_factor:=owner_data.shop_stock_units_per_sale(r.option_id);
 v_stock_qty:=p_qty*v_factor;
 v_unit_cost:=b.unit_cost*v_factor;
 IF v_factor=3 THEN
   IF r.kind<>'PERSONAL' OR r.bottle_id IS NOT NULL OR (p_sell IS NOT NULL AND p_sell<>56) OR (owner_data.shop_reentry_entry(r.id) IS NOT NULL AND (p_qty<>r.qty OR owner_data.shop_reentry_sell(r.id) IS DISTINCT FROM 56::numeric)) THEN RAISE EXCEPTION 'Original salary quantity and sale price must be preserved'; END IF;
 END IF;
 if v_stock_qty>b.on_hand-coalesce((select sum(x.qty) from owner_data.shop_wh_alloc x where x.batch_id=b.id and x.status='READY'),0) then raise exception 'Insufficient available stock';end if;
 if r.bottle_id is null then
   if exists(select 1 from public.hub_option o where o.id=r.option_id and o.code='WHISKEY') then raise exception 'Choose complete bottle group';end if;
   if r.kind='PERSONAL' and p_sell is not null and (p_sell<=0 or p_sell>5000 or p_sell<>round(p_sell,2) or (pol.price_mode='FIXED' and p_sell<>pol.fixed_sell)) then raise exception 'Invalid selling price';end if;
   v_id:=owner_data.shop_wh_split(r.id,p_qty);
   v_sell:=case when v_factor=3 then 56 else case when r.kind='PERSONAL' then coalesce(case when pol.price_mode='FIXED' then pol.fixed_sell end,p_sell) end end;
   insert into owner_data.shop_wh_alloc(request_id,batch_id,qty,fixed_sell) values(v_id,b.id,v_stock_qty,case when v_factor=3 then 56 when r.kind='PERSONAL' and pol.price_mode='FIXED' then pol.fixed_sell end);
   update owner_data.shop_request set status='BOUGHT',buy_price=v_unit_cost,sell_price=v_sell,bought_at=now(),bought_by=auth.uid(),buy=jsonb_build_object('price',v_unit_cost,'date',b.received_on,'warehouse',true,'batch_id',b.id)||case when v_factor=3 then jsonb_build_object('stock_units_per_sale',3,'stock_unit_cost',b.unit_cost,'sale_unit','SET','stock_unit','BUNDLE') else '{}'::jsonb end,pay_id=null where id=v_id;
   return p_qty; -- RPC contract: logical sale units; allocation holds physical units.
 end if;
 if p_qty<>1 or not exists(select 1 from public.hub_option o where o.id=r.option_id and o.code='WHISKEY') then raise exception 'Whole bottle only';end if;
 perform 1 from owner_data.shop_request x where x.bottle_id=r.bottle_id order by x.id for update;
 select count(*) into n from owner_data.shop_request x where x.bottle_id=r.bottle_id;
 if n not between 1 and 3 or n<>r.bottle_n or (select count(distinct worker_id) from owner_data.shop_request x where x.bottle_id=r.bottle_id)<>n or exists(select 1 from owner_data.shop_request x where x.bottle_id=r.bottle_id and (x.status<>'REQUESTED' or x.kind<>'PERSONAL' or x.qty<>1 or x.bottle_n<>n or x.option_id is distinct from r.option_id or x.farm_code is distinct from r.farm_code or owner_data.shop_wh_spec(x.detail)<>owner_data.shop_wh_spec(b.stock_spec) or owner_data.shop_wh_review(x) is not null or owner_data.shop_photo_count(x.id)>0 or exists(select 1 from owner_data.shop_wh_order o where o.request_id=x.id and o.received_qty+o.cancelled_qty<o.qty))) then raise exception 'Whole bottle group changed';end if;
 select x.id into v_rep from owner_data.shop_request x where x.bottle_id=r.bottle_id order by x.id limit 1;
 v_cents:=round(b.unit_cost*100)::bigint;
 insert into owner_data.shop_wh_alloc(request_id,batch_id,qty,fixed_sell) values(v_rep,b.id,1,owner_data.shop_whiskey_rate(n));
 for member in select x.id from owner_data.shop_request x where x.bottle_id=r.bottle_id order by x.id loop
   v_idx:=v_idx+1;
   update owner_data.shop_request set status='BOUGHT',bought_at=now(),bought_by=auth.uid(),pay_id=null,buy_price=((v_cents/n)+case when v_idx<=v_cents%n then 1 else 0 end)::numeric/100,sell_price=owner_data.shop_whiskey_rate(n),wh_fixed_sell=owner_data.shop_whiskey_rate(n),buy=jsonb_build_object('price',((v_cents/n)+case when v_idx<=v_cents%n then 1 else 0 end)::numeric/100,'date',b.received_on,'warehouse',true,'warehouse_bottle',true,'batch_id',b.id,'allocation_id',v_rep,'bottle_price',b.unit_cost) where id=member.id;
 end loop;
 return 1;
end $function$;

CREATE OR REPLACE FUNCTION owner_data.shop_wh_reserve(p_request uuid, p_batch uuid, p_qty integer)
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare r owner_data.shop_request; b owner_data.shop_wh_batch; pol owner_data.shop_wh_policy; v_id uuid; v_reserved int; v_sell numeric;
begin
 select * into r from owner_data.shop_request where id=p_request for update;
 IF owner_data.shop_stock_units_per_sale(r.option_id)=3 THEN RAISE EXCEPTION 'Use explicit Myanmar set allocation; linked receipt path not yet converted'; END IF;
 if r.id is null or r.status<>'REQUESTED' or owner_data.shop_wh_review(r) is not null then raise exception 'Request not eligible for reservation'; end if;
 select * into b from owner_data.shop_wh_batch where id=p_batch for update;
 select * into pol from owner_data.shop_wh_policy where option_id=r.option_id;
 if b.id is null or b.option_id is distinct from r.option_id or not coalesce(pol.stock_managed,false) or not pol.opening_confirmed then raise exception 'Wrong stock batch or opening stock not confirmed'; end if;
 if owner_data.shop_photo_count(r.id)>0 or owner_data.shop_wh_spec(b.stock_spec)<>owner_data.shop_wh_spec(r.detail) or not owner_data.shop_wh_spec_complete(r.option_id,r.detail) then raise exception 'Stock specification or photo requires exact verification';end if;
 select coalesce(sum(qty),0) into v_reserved from owner_data.shop_wh_alloc where batch_id=b.id and status='READY';
 if p_qty<1 or p_qty>b.on_hand-v_reserved then raise exception 'Insufficient available stock'; end if;
 v_id:=owner_data.shop_wh_split(r.id,p_qty);
 v_sell:=case when r.kind='PERSONAL' and pol.price_mode='FIXED' then pol.fixed_sell end;
 insert into owner_data.shop_wh_alloc(request_id,batch_id,qty,fixed_sell) values(v_id,b.id,p_qty,v_sell);
 update owner_data.shop_request set status='BOUGHT',buy_price=b.unit_cost,sell_price=v_sell,bought_at=now(),bought_by=auth.uid(),buy=jsonb_build_object('price',b.unit_cost,'date',b.received_on,'warehouse',true,'batch_id',b.id),pay_id=null where id=v_id;
 return v_id;
end $function$;

CREATE OR REPLACE FUNCTION owner_data.shop_wh_split_ready(p_id uuid, p_qty integer)
 RETURNS uuid
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare r owner_data.shop_request; a owner_data.shop_wh_alloc; root_id_v uuid; new_id uuid; receipt_id_v uuid;
begin
 select * into r from owner_data.shop_request where id=p_id for update;
 if r.id is null or r.status<>'BOUGHT' or r.kind='FOOD' or r.bottle_id is not null or p_qty is null or p_qty<1 or p_qty>r.qty then raise exception 'Invalid delivery quantity';end if;
 IF owner_data.shop_stock_units_per_sale(r.option_id)=3 THEN
   IF NOT EXISTS(SELECT 1 FROM owner_data.shop_wh_alloc z WHERE z.request_id=r.id AND z.status='READY' AND z.qty=r.qty*3) OR coalesce(r.buy->>'stock_units_per_sale','')<>'3' THEN RAISE EXCEPTION 'Legacy or inconsistent Myanmar allocation: reconcile before delivery'; END IF;
   IF p_qty<>r.qty AND owner_data.shop_reentry_entry(r.id) IS NOT NULL THEN RAISE EXCEPTION 'Original salary-linked request cannot be split'; END IF;
 END IF;
 if p_qty=r.qty then return r.id;end if;
 select * into a from owner_data.shop_wh_alloc where request_id=r.id and status='READY' for update;
 select coalesce(r.wh_receipt_parent,(select x.id from owner_data.shop_wh_receipt x where x.request_id=r.id order by x.created_at limit 1)) into receipt_id_v;
 if a.request_id is null and receipt_id_v is null then raise exception 'Not warehouse ready';end if;
 if r.pay_id is not null then raise exception 'Cannot split an already allocated payment';end if;
 select root_id into root_id_v from owner_data.shop_wh_part where request_id=r.id;
 root_id_v:=coalesce(root_id_v,r.id);
 insert into owner_data.shop_wh_root(request_id,original_qty) values(root_id_v,r.qty) on conflict do nothing;
 insert into owner_data.shop_wh_part(request_id,root_id) values(r.id,root_id_v) on conflict do nothing;
 update owner_data.shop_request set qty=qty-p_qty,farm_recipient_ids=coalesce(r.farm_recipient_ids[p_qty+1:cardinality(r.farm_recipient_ids)],'{}'::uuid[]) where id=r.id;
 insert into owner_data.shop_request(client_id,device_id,farm_code,worker_id,option_id,custom_name,qty,est_price,status,created_at,note,kind,made_by,trip,detail,ask_date,buy,bought_at,bought_by,buy_price,sell_price,wh_fixed_sell,wh_receipt_parent,farm_recipient_ids)
 values(gen_random_uuid(),r.device_id,r.farm_code,r.worker_id,r.option_id,r.custom_name,p_qty,r.est_price,'BOUGHT',r.created_at,r.note,r.kind,r.made_by,r.trip,r.detail,owner_data.shop_ask(r),r.buy,r.bought_at,r.bought_by,r.buy_price,r.sell_price,r.wh_fixed_sell,receipt_id_v,coalesce(r.farm_recipient_ids[1:p_qty],'{}'::uuid[])) returning id into new_id;
 insert into owner_data.shop_wh_part(request_id,root_id) values(new_id,root_id_v);
 if a.request_id is not null then
  if a.qty<>r.qty*owner_data.shop_stock_units_per_sale(r.option_id) then raise exception 'Allocation quantity mismatch';end if;
  update owner_data.shop_wh_alloc set qty=qty-p_qty*owner_data.shop_stock_units_per_sale(r.option_id) where request_id=r.id;
  insert into owner_data.shop_wh_alloc(request_id,batch_id,qty,fixed_sell) values(new_id,a.batch_id,p_qty*owner_data.shop_stock_units_per_sale(r.option_id),a.fixed_sell);
 end if;
 return new_id;
end $function$;
-- Always roll back this draft. Separate release migration required after complete integration and verification.
ROLLBACK;
