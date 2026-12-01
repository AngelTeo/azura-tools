-- v145 tested single-batch PACK/SET release. Multi-batch mixed SET not enabled.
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

DO $guard$ BEGIN
IF md5(pg_get_functiondef('owner_data.shop_edit_delivery(jsonb)'::regprocedure)) IS DISTINCT FROM 'd2f3aaecb833db365a13b7f6c124c6a3' THEN RAISE EXCEPTION 'Source changed: shop_edit_delivery'; END IF;
IF md5(pg_get_functiondef('owner_data.shop_edit_delivery_state(uuid)'::regprocedure)) IS DISTINCT FROM 'b10cd38c731a7daa856e034e22b6b46b' THEN RAISE EXCEPTION 'Source changed: shop_edit_delivery_state'; END IF;
IF md5(pg_get_functiondef('shop_owner_wh(jsonb)'::regprocedure)) IS DISTINCT FROM '565686183d89647d08849e5200aed468' THEN RAISE EXCEPTION 'Source changed: shop_owner_wh'; END IF;
END $guard$;
CREATE OR REPLACE FUNCTION owner_data.shop_edit_delivery(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE rid uuid:=(p->>'delivery_id')::uuid; r owner_data.shop_request; e owner_data.shop_entry; fc owner_data.farm_cost; sp public.salary_personal; a owner_data.shop_wh_alloc; b owner_data.shop_wh_batch; s jsonb; z jsonb; q int; diff int; d date; m text; wid uuid; recipients uuid[]; x uuid; ts timestamptz; new_id uuid; root_id_v uuid; desc_v text; worker_name_v text; old_worker uuid; today date:=(now() at time zone 'Asia/Kuala_Lumpur')::date;
BEGIN
 IF auth.uid() IS NULL OR NOT public.shop_is_manager() OR NOT coalesce((p->>'verified')::boolean,false) THEN RAISE EXCEPTION 'Verify actual delivery correction';END IF;
 SELECT * INTO r FROM owner_data.shop_request WHERE id=rid FOR UPDATE;
 PERFORM 1 FROM owner_data.shop_delivery_ack WHERE request_id=rid FOR UPDATE;
 SELECT * INTO e FROM owner_data.shop_entry WHERE id=r.entry_id FOR UPDATE;
 SELECT * INTO fc FROM owner_data.farm_cost WHERE id=r.cost_id FOR UPDATE;
 SELECT * INTO sp FROM public.salary_personal WHERE id=e.personal_id FOR UPDATE;
 SELECT * INTO a FROM owner_data.shop_wh_alloc WHERE request_id=rid FOR UPDATE;
 SELECT * INTO b FROM owner_data.shop_wh_batch WHERE id=a.batch_id FOR UPDATE;
 s:=owner_data.shop_edit_delivery_state(rid);
 IF p->>'expected_token' IS DISTINCT FROM s->>'token' THEN RAISE EXCEPTION 'Delivery changed — reopen edit';END IF;
 q:=(p->>'qty')::int;d:=(p->>'date')::date;m:=s->>'month';wid:=nullif(p->>'worker_id','')::uuid;old_worker:=r.worker_id;
 IF q IS NULL OR q<1 OR q>r.qty OR (q<r.qty AND NOT(s->>'can_reduce')::boolean) OR d IS NULL OR d>today OR to_char(d,'YYYY-MM')<>m OR d<coalesce(nullif(r.buy->>'date','')::date,'1900-01-01'::date) OR (b.id IS NOT NULL AND d<b.received_on) THEN RAISE EXCEPTION 'Quantity or delivery date requires separate reconciliation';END IF;
 IF jsonb_typeof(p->'recipients') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Invalid recipients';END IF;
 SELECT coalesce(array_agg(v::uuid),'{}'::uuid[]) INTO recipients FROM jsonb_array_elements_text(p->'recipients') v;
 IF r.kind='PERSONAL' THEN
  IF wid IS NULL OR cardinality(recipients)<>0 OR (q<r.qty AND wid IS DISTINCT FROM old_worker) OR ((q<>r.qty OR wid IS DISTINCT FROM old_worker) AND NOT coalesce((p->>'deduction_authorised')::boolean,false)) THEN RAISE EXCEPTION 'Confirm correct worker and authorised revised deduction; split recipient changes separately';END IF;
 ELSE
  IF wid IS NOT NULL OR cardinality(recipients)>q THEN RAISE EXCEPTION 'Check farm recipients against quantity';END IF;
 END IF;
 FOREACH x IN ARRAY (CASE WHEN r.kind='PERSONAL' THEN ARRAY[wid] ELSE recipients END) LOOP
  IF NOT EXISTS(SELECT 1 FROM public.hub_worker w WHERE w.id=x AND w.voided_at IS NULL AND (w.join_date IS NULL OR w.join_date<=d) AND (w.stop_date IS NULL OR w.stop_date>=d) AND (SELECT f.code FROM public.hub_worker_farm wf LEFT JOIN public.hub_farm f ON f.id=wf.farm_id WHERE wf.worker_id=w.id AND wf.voided_at IS NULL AND wf.effective_from<=m ORDER BY wf.effective_from DESC,wf.created_at DESC LIMIT 1)=r.farm_code) THEN RAISE EXCEPTION 'Recipient not assigned to this farm on delivery date';END IF;
 END LOOP;
 diff:=r.qty-q;
 IF diff>0 THEN
  IF b.on_hand+diff*owner_data.shop_stock_units_per_sale(r.option_id)>b.original_qty THEN RAISE EXCEPTION 'Stock balance inconsistent';END IF;
  SELECT root_id INTO root_id_v FROM owner_data.shop_wh_part WHERE request_id=rid;
  root_id_v:=coalesce(root_id_v,rid);
  INSERT INTO owner_data.shop_wh_root(request_id,original_qty) VALUES(root_id_v,r.qty) ON CONFLICT DO NOTHING;
  INSERT INTO owner_data.shop_wh_part(request_id,root_id) VALUES(rid,root_id_v) ON CONFLICT DO NOTHING;
  INSERT INTO owner_data.shop_request(client_id,device_id,farm_code,worker_id,option_id,custom_name,qty,est_price,status,created_at,note,kind,made_by,trip,detail,ask_date,buy,bought_at,bought_by,buy_price,sell_price,wh_fixed_sell,farm_recipient_ids)
  VALUES(gen_random_uuid(),r.device_id,r.farm_code,r.worker_id,r.option_id,r.custom_name,diff,r.est_price,'BOUGHT',r.created_at,r.note,r.kind,r.made_by,r.trip,r.detail,owner_data.shop_ask(r),r.buy,r.bought_at,r.bought_by,r.buy_price,r.sell_price,r.wh_fixed_sell,'{}'::uuid[]) RETURNING id INTO new_id;
  INSERT INTO owner_data.shop_wh_part(request_id,root_id) VALUES(new_id,root_id_v);
  INSERT INTO owner_data.shop_wh_alloc(request_id,batch_id,qty,status,fixed_sell) VALUES(new_id,b.id,diff*owner_data.shop_stock_units_per_sale(r.option_id),'READY',a.fixed_sell);
  UPDATE owner_data.shop_wh_alloc SET qty=q*owner_data.shop_stock_units_per_sale(r.option_id) WHERE request_id=rid;
  UPDATE owner_data.shop_wh_batch SET on_hand=on_hand+diff*owner_data.shop_stock_units_per_sale(r.option_id) WHERE id=b.id;
 END IF;
 ts:=(d+(r.handed_at AT TIME ZONE 'Asia/Kuala_Lumpur')::time) AT TIME ZONE 'Asia/Kuala_Lumpur';
 IF r.kind='PERSONAL' THEN
  SELECT coalesce(o.label,r.custom_name,e.item) INTO desc_v FROM public.hub_option o WHERE o.id=r.option_id;
  desc_v:=coalesce(desc_v,e.item)||CASE WHEN q>1 THEN ' × '||q ELSE '' END;
  UPDATE public.salary_personal SET worker_id=wid,data=data||jsonb_build_object('date',d,'description',desc_v,'amount',q*r.sell_price),updated_by=auth.uid() WHERE id=sp.id;
  UPDATE owner_data.shop_entry SET worker_id=wid,buy_date=d,qty=q,amount=q*r.sell_price WHERE id=e.id;
  SELECT name INTO worker_name_v FROM public.hub_worker WHERE id=wid;
 ELSE
  UPDATE owner_data.farm_cost SET qty=q,amount=q*r.buy_price,buy_date=d WHERE id=fc.id;
  worker_name_v:=owner_data.shop_farm_recipient_names(recipients);
 END IF;
 UPDATE owner_data.shop_request SET qty=q,worker_id=CASE WHEN kind='PERSONAL' THEN wid ELSE worker_id END,farm_recipient_ids=recipients,handed_at=ts WHERE id=rid;
 UPDATE owner_data.shop_delivery_ack SET sent_qty=q,worker_name=worker_name_v,handed_at=ts WHERE request_id=rid;
 z:=owner_data.shop_edit_delivery_state(rid);
 RETURN jsonb_build_object('delivery_id',rid,'before',s->'snapshot','after',z->'snapshot','remaining_ready',diff,'remaining_request_id',new_id);
END; $function$;

CREATE OR REPLACE FUNCTION owner_data.shop_edit_delivery_state(p_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
DECLARE r owner_data.shop_request; e owner_data.shop_entry; fc owner_data.farm_cost; sp public.salary_personal; ack owner_data.shop_delivery_ack; a owner_data.shop_wh_alloc; b owner_data.shop_wh_batch; d date; m text; raw jsonb; roster jsonb; v_item text; v_split boolean;
BEGIN
 SELECT * INTO r FROM owner_data.shop_request WHERE id=p_id;
 SELECT * INTO e FROM owner_data.shop_entry WHERE id=r.entry_id AND voided_at IS NULL;
 SELECT * INTO fc FROM owner_data.farm_cost WHERE id=r.cost_id AND voided_at IS NULL;
 SELECT * INTO sp FROM public.salary_personal WHERE id=e.personal_id AND voided_at IS NULL;
 SELECT * INTO ack FROM owner_data.shop_delivery_ack WHERE request_id=r.id;
 SELECT * INTO a FROM owner_data.shop_wh_alloc WHERE request_id=r.id;
 SELECT * INTO b FROM owner_data.shop_wh_batch WHERE id=a.batch_id;
 IF r.id IS NULL OR r.status<>'CONFIRMED' OR r.kind NOT IN ('FARM','PERSONAL') OR r.legacy OR r.bottle_id IS NOT NULL OR r.worker_paid OR r.handed_at IS NULL OR r.share_id IS NOT NULL OR r.wh_receipt_parent IS NOT NULL OR owner_data.shop_reentry_entry(r.id) IS NOT NULL OR NOT owner_data.shop_delivery_valid(r.id) OR EXISTS(SELECT 1 FROM owner_data.shop_request_close WHERE request_id=r.id) OR EXISTS(SELECT 1 FROM owner_data.shop_delivery_event WHERE request_id=r.id) OR EXISTS(SELECT 1 FROM owner_data.shop_wh_reversal WHERE request_id=r.id) OR EXISTS(SELECT 1 FROM owner_data.shop_wh_phone WHERE request_id=r.id) OR EXISTS(SELECT 1 FROM owner_data.shop_wh_review_resolution WHERE request_id=r.id) OR EXISTS(SELECT 1 FROM owner_data.shop_wh_receipt WHERE request_id=r.id) OR ack.request_id IS NULL OR ack.received_qty<>0 OR ack.sent_qty<>r.qty THEN RAISE EXCEPTION 'Delivery already received, closed, special or protected; use original reconciliation';END IF;
 IF r.kind='PERSONAL' THEN
  IF e.id IS NULL OR sp.id IS NULL OR e.qty<>r.qty OR e.worker_id IS DISTINCT FROM r.worker_id OR e.farm_code<>r.farm_code OR e.amount<>r.qty*r.sell_price OR sp.worker_id IS DISTINCT FROM r.worker_id OR (sp.data->>'amount')::numeric IS DISTINCT FROM e.amount OR sp.data->>'date' IS DISTINCT FROM e.buy_date::text OR (SELECT count(*) FROM owner_data.shop_request WHERE entry_id=e.id)<>1 OR (SELECT count(*) FROM owner_data.shop_entry WHERE personal_id=sp.id AND voided_at IS NULL)<>1 THEN RAISE EXCEPTION 'Original salary charge needs reconciliation';END IF;
  d:=e.buy_date;m:=sp.month;
 ELSE
  IF fc.id IS NULL OR fc.qty<>r.qty OR fc.request_id IS DISTINCT FROM r.id OR fc.farm_code<>r.farm_code OR fc.amount<>r.qty*r.buy_price OR (SELECT count(*) FROM owner_data.shop_request WHERE cost_id=fc.id)<>1 THEN RAISE EXCEPTION 'Original farm cost needs reconciliation';END IF;
  d:=fc.buy_date;m:=to_char(d,'YYYY-MM');
 END IF;
 IF m<>to_char(d,'YYYY-MM') OR public.salary_month_locked(m) OR EXISTS(SELECT 1 FROM public.salary_payslip WHERE month=m AND voided_at IS NULL) THEN RAISE EXCEPTION 'Salary month locked or payslips issued; reconcile separately';END IF;
 IF a.request_id IS NOT NULL AND (a.status<>'ISSUED' OR a.qty<>r.qty*owner_data.shop_stock_units_per_sale(r.option_id) OR b.id IS NULL) THEN RAISE EXCEPTION 'Original stock allocation changed';END IF;
 v_split:=a.request_id IS NOT NULL AND r.pay_id IS NULL AND owner_data.shop_photo_count(r.id)=0 AND cardinality(coalesce(r.farm_recipient_ids,'{}'::uuid[]))=0 AND b.on_hand<=b.original_qty;
 SELECT label INTO v_item FROM public.hub_option WHERE id=r.option_id;
 SELECT coalesce(jsonb_agg(jsonb_build_object('id',w.id,'name',w.name) ORDER BY w.name,w.id),'[]') INTO roster FROM public.hub_worker w WHERE w.voided_at IS NULL AND (w.join_date IS NULL OR w.join_date<=d) AND (w.stop_date IS NULL OR w.stop_date>=d) AND (SELECT f.code FROM public.hub_worker_farm wf LEFT JOIN public.hub_farm f ON f.id=wf.farm_id WHERE wf.worker_id=w.id AND wf.voided_at IS NULL AND wf.effective_from<=m ORDER BY wf.effective_from DESC,wf.created_at DESC LIMIT 1)=r.farm_code;
 raw:=jsonb_build_object('request',to_jsonb(r),'entry',to_jsonb(e),'salary',to_jsonb(sp),'farm_cost',to_jsonb(fc),'ack',to_jsonb(ack),'allocation',to_jsonb(a),'batch',to_jsonb(b),'roster',roster);
 RETURN jsonb_build_object('token',md5(raw::text),'snapshot',raw,'item',coalesce(v_item,r.custom_name,e.item,fc.item),'kind',r.kind,'farm',r.farm_code,'qty',r.qty,'date',d,'month',m,'worker_id',r.worker_id,'recipients',coalesce(to_jsonb(r.farm_recipient_ids),'[]'),'workers',roster,'unit_price',case when r.kind='PERSONAL' then r.sell_price else r.buy_price end,'can_reduce',v_split);
END; $function$;

CREATE OR REPLACE FUNCTION public.shop_owner_wh(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_action text:=p->>'action'; v_op uuid:=(p->>'op_id')::uuid; v_actor uuid:=auth.uid(); v_today date:=(now() at time zone 'Asia/Kuala_Lumpur')::date;
 v_date date:=coalesce(nullif(p->>'date','')::date,v_today); v_qty int; v_cost numeric; v_sell numeric; v_result jsonb:='{}'; v_id uuid; v_item uuid; v_req uuid; v_payment uuid; v_part uuid; v_batch uuid; v_take int; v_reserved int; v_reason text; v_label text; v_old owner_data.shop_wh_op; r owner_data.shop_request; o owner_data.shop_wh_order; b owner_data.shop_wh_batch; pol owner_data.shop_wh_policy; opt public.hub_option; v_flag boolean; v_mode text; v_min int; v_pack int; v_n int; v_open boolean; v_spec text; v_quick jsonb; v_received jsonb; v_paid jsonb; v_row jsonb; v_rows jsonb:='[]'::jsonb; v_group uuid; v_total numeric(12,2); v_seen uuid[]:='{}'; v_farm text; v_direct jsonb:='[]'::jsonb; v_count int:=0; v_members uuid[]; v_member owner_data.shop_request; v_cash jsonb;
begin
 if v_actor is null or not public.shop_is_manager() then raise exception 'Not allowed';end if;
 if v_op is null then raise exception 'Operation ID required';end if;
 perform pg_advisory_xact_lock(27112026,64);
 select * into v_old from owner_data.shop_wh_op where id=v_op;
 if found then
  if v_old.actor<>v_actor or v_old.payload<>p then raise exception 'Operation ID already used with different parameters';end if;
  if v_old.revoked_at is not null then raise exception 'Operation was reset; refresh and start a new operation';end if;
  return v_old.result;
 end if;
 if v_date>v_today then raise exception 'Date cannot be in the future';end if;
 perform owner_data.require_shop('shop_wh_'||coalesce(v_action,'unknown'),jsonb_build_object('op_id',v_op));
 perform set_config('owner_data.wh_internal','1',true);
 if v_action='EDIT_PAYMENT' then
  v_result:=owner_data.shop_edit_payment(p);
 elsif v_action='EDIT_REIMBURSEMENT' then
  v_result:=owner_data.shop_edit_reimbursement(p);
 elsif v_action='EDIT_RECEIPT_GROUP' then
  v_result:=owner_data.shop_edit_receipt_group(p);
 elsif v_action='EDIT_DELIVERY' then
  v_result:=owner_data.shop_edit_delivery(p);
 elsif v_action='EDIT_DIRECT' then
  v_result:=owner_data.shop_wh_edit_direct(p);
 elsif v_action='EDIT_STOCK' then
  v_result:=owner_data.shop_wh_edit_stock(p);
 elsif v_action='POLICY' then
  v_item:=(p->>'item_id')::uuid;v_flag:=coalesce((p->>'stock')::boolean,false);v_mode:=p->>'price_mode';v_sell:=nullif(p->>'fixed_sell','')::numeric;v_min:=nullif(p->>'minimum','')::int;v_pack:=nullif(p->>'pack','')::int;
  select * into opt from public.hub_option where id=v_item and list_code in ('PERSONAL_ITEM','FARM_ITEM','SHARED_ITEM') and shown;
  if opt.id is null or opt.code like 'UBAT:%' or upper(opt.code) in ('TOP UP','PINJAM','UBAT','DOCTOR','SIM CARD') then raise exception 'Special or unknown item — cannot use stock policy';end if;
  IF owner_data.shop_stock_units_per_sale(v_item)=3 AND (NOT v_flag OR v_mode IS DISTINCT FROM 'FIXED' OR v_sell IS DISTINCT FROM 56::numeric) THEN RAISE EXCEPTION 'Myanmar items require stock management and RM56 per SET'; END IF;
  if v_mode not in ('FIXED','VARIABLE') or v_mode is null then raise exception 'Choose price mode';end if;
  if opt.list_code<>'PERSONAL_ITEM' or opt.code='WHISKEY' then v_mode:='VARIABLE';v_sell:=null;end if;
  if v_mode='FIXED' and (v_sell is null or v_sell<=0 or v_sell>5000 or v_sell<>round(v_sell,2)) then raise exception 'Enter fixed selling price';end if;
  if v_mode='VARIABLE' then v_sell:=null;end if;
  select * into pol from owner_data.shop_wh_policy where option_id=v_item for update;
  if pol.option_id is not null and pol.stock_managed<>v_flag and (exists(select 1 from owner_data.shop_wh_batch where option_id=v_item and on_hand>0) or exists(select 1 from owner_data.shop_wh_order where option_id=v_item and received_qty+cancelled_qty<qty) or exists(select 1 from owner_data.shop_wh_alloc a join owner_data.shop_wh_batch z on z.id=a.batch_id where z.option_id=v_item and a.status='READY')) then raise exception 'Resolve stock and open orders before changing fulfilment mode';end if;
  insert into owner_data.shop_wh_policy(option_id,stock_managed,price_mode,fixed_sell,minimum_qty,pack_qty,opening_confirmed,updated_by)
  values(v_item,v_flag,v_mode,v_sell,v_min,v_pack,case when v_flag and coalesce(pol.stock_managed,false) then pol.opening_confirmed else false end,v_actor)
  on conflict(option_id) do update set stock_managed=excluded.stock_managed,price_mode=excluded.price_mode,fixed_sell=excluded.fixed_sell,minimum_qty=excluded.minimum_qty,pack_qty=excluded.pack_qty,opening_confirmed=excluded.opening_confirmed,updated_by=v_actor,updated_at=now();
 elsif v_action='RECEIPT_MULTI' then
  v_reason:=btrim(coalesce(p->>'ref',''));v_label:=btrim(coalesce(p->>'supplier',''));
  if jsonb_typeof(p->'rows') is distinct from 'array' or jsonb_array_length(p->'rows') not between 1 and 50 or length(v_reason) not between 1 and 80 or length(v_label) not between 1 and 100 or not coalesce((p->>'received_verified')::boolean,false) then raise exception 'Verify actual receipt, supplier and all items';end if;
  if exists(select 1 from owner_data.shop_wh_order x where lower(btrim(x.supplier))=lower(v_label) and lower(btrim(coalesce(x.ref,'')))=lower(v_reason)) then raise exception 'Supplier receipt reference already exists; reconcile original receipt';end if;
  if nullif(p->>'receipt_photo','') is not null then
   if length(p->>'receipt_photo')>600000 or (p->>'receipt_photo') !~ '^[A-Za-z0-9+/]+={0,2}$' then raise exception 'Receipt photo too large or invalid';end if;
   if substring(decode(p->>'receipt_photo','base64') from 1 for 3)<>decode('ffd8ff','hex') then raise exception 'Receipt photo must be JPEG';end if;
  end if;
  v_total:=0;
  for v_row in select value from jsonb_array_elements(p->'rows') loop
   v_item:=(v_row->>'item_id')::uuid;v_qty:=(v_row->>'qty')::int;v_cost:=nullif(v_row->>'unit_cost','')::numeric;v_req:=nullif(v_row->>'request_id','')::uuid;
   if v_qty is null or v_qty<1 or v_qty>99999 or v_cost is null or v_cost<=0 or v_cost>5000 or v_cost<>round(v_cost,2) then raise exception 'Verify actual quantity and unit buy price';end if;
   IF owner_data.shop_stock_units_per_sale(v_item)=3 AND (v_req IS NOT NULL OR coalesce(v_row->>'unit_contract','')<>'PACK_SET_V1') THEN RAISE EXCEPTION 'Myanmar receipt: use physical PACK stock receipt, then allocate SETs'; END IF;
   if v_req is not null then
    if v_req=any(v_seen) then raise exception 'Duplicate request in same receipt';end if;v_seen:=v_seen||v_req;
    select * into r from owner_data.shop_request where id=v_req for update;
    if r.id is null or r.option_id is distinct from v_item or r.status<>'REQUESTED' or r.bottle_id is not null or v_qty>r.qty or owner_data.shop_wh_review(r) is not null or not owner_data.shop_wh_spec_complete(v_item,r.detail) then raise exception 'Direct request changed or specification incomplete';end if;
    if exists(select 1 from owner_data.shop_wh_policy x where x.option_id=v_item and x.stock_managed) and owner_data.shop_photo_count(r.id)=0 then raise exception 'Use stock receipt for stock-managed items';end if;
    v_quick:=public.shop_owner_wh(jsonb_build_object('action','ORDER','op_id',gen_random_uuid(),'request_id',v_req,'qty',v_qty,'supplier',v_label,'date',v_date,'ref',v_reason));
    v_received:=public.shop_owner_wh(jsonb_build_object('action','RECEIVE','op_id',gen_random_uuid(),'order_id',v_quick->>'order_id','qty',v_qty,'unit_cost',v_cost,'sell',v_row->>'sell','date',v_date));
   else
    if not owner_data.shop_wh_spec_complete(v_item,v_row->>'stock_spec') then raise exception 'Exact stock size required';end if;
    v_quick:=public.shop_owner_wh(jsonb_build_object('action','QUICK_STOCK','op_id',gen_random_uuid(),'item_id',v_item,'qty',v_qty,'unit_cost',v_cost,'stock_spec',v_row->>'stock_spec','supplier',v_label,'date',v_date,'ref',v_reason,'received_verified',true,'payment_status','UNPAID','opening_zero',coalesce((v_row->>'opening_zero')::boolean,false),'unit_contract',v_row->>'unit_contract'));
    v_received:=v_quick;
   end if;
   update owner_data.shop_wh_order set receipt_group_id=v_op where id=(v_quick->>'order_id')::uuid;
   v_rows:=v_rows||jsonb_build_array(jsonb_build_object('order_id',v_quick->>'order_id','receipt_id',v_received->>'receipt_id','batch_id',v_received->>'batch_id','amount',v_qty*v_cost));
   v_total:=v_total+v_qty*v_cost;
  end loop;
  if nullif(p->>'payer','') is not null then
   if nullif(p->>'paid_total','')::numeric is distinct from v_total then raise exception 'Actual paid total must equal receipt line total';end if;
   v_paid:=public.shop_owner_wh(jsonb_build_object('action','PAY_RECEIPT','op_id',gen_random_uuid(),'receipt_group_id',v_op,'payer',p->>'payer','date',v_date,'ref',v_reason,'amount',v_total));
  end if;
  v_result:=jsonb_build_object('receipt_group_id',v_op,'rows',v_rows,'total',v_total,'pay_id',v_paid->>'pay_id');
 elsif v_action='PAY_RECEIPT' then
  v_group:=(p->>'receipt_group_id')::uuid;v_reason:=btrim(coalesce(p->>'ref',''));
  if v_group is null or length(v_reason) not between 1 and 80 then raise exception 'Verify original receipt and payment reference';end if;
  perform 1 from owner_data.shop_wh_order x where x.receipt_group_id=v_group order by x.id for update;
  if not found then raise exception 'Receipt group not found';end if;
  select min(supplier) into v_label from owner_data.shop_wh_order where receipt_group_id=v_group;
  if exists(select 1 from owner_data.shop_wh_order where receipt_group_id=v_group and ordered_on>v_date) then raise exception 'Payment date before receipt';end if;
  if exists(select 1 from owner_data.shop_wh_pay w join owner_data.shop_wh_order x on x.id=w.order_id join owner_data.shop_payment m on m.id=w.payment_id where x.receipt_group_id=v_group and m.voided_at is null) then raise exception 'Receipt already has payment; reconcile original payment';end if;
  if exists(select 1 from owner_data.shop_wh_pay w join owner_data.shop_wh_order x on x.id=w.order_id join owner_data.shop_payment m on m.id=w.payment_id where m.voided_at is null and lower(btrim(x.supplier))=lower(btrim(v_label)) and lower(btrim(w.ref))=lower(v_reason)) then raise exception 'Supplier payment reference already recorded';end if;
  select coalesce(sum(x.qty*x.unit_cost),0) into v_total from owner_data.shop_wh_receipt x join owner_data.shop_wh_order y on y.id=x.order_id where y.receipt_group_id=v_group;
  if v_total<=0 or nullif(p->>'amount','')::numeric is distinct from v_total then raise exception 'Confirm exact receipt payment total';end if;
  v_payment:=owner_data.shop_pay_new(p->>'payer',v_total,'PURCHASE','Receipt · '||v_label,v_date,v_reason,v_op);
  insert into owner_data.shop_wh_pay(payment_id,order_id,ref,allocated_amount)
  select v_payment,y.id,v_reason,sum(x.qty*x.unit_cost) from owner_data.shop_wh_order y join owner_data.shop_wh_receipt x on x.order_id=y.id where y.receipt_group_id=v_group group by y.id;
  v_result:=jsonb_build_object('pay_id',v_payment,'amount',v_total,'receipt_group_id',v_group);
 elsif v_action='PICK_BATCH' then
  v_n:=owner_data.shop_wh_pick_batch((p->>'request_id')::uuid,(p->>'batch_id')::uuid,(p->>'qty')::int,nullif(p->>'sell','')::numeric);
  v_result:=jsonb_build_object('reserved_qty',v_n,'batch_id',p->>'batch_id');
 elsif v_action='PURCHASE_TOGETHER' then
  -- One explicit purchase, one product. Requests retain their own original identity.
  v_item:=(p->>'item_id')::uuid;v_cost:=nullif(p->>'unit_cost','')::numeric;v_total:=0;
  IF owner_data.shop_stock_units_per_sale(v_item)=3 AND coalesce(p->>'unit_contract','')<>'PACK_SET_V1' THEN RAISE EXCEPTION 'Refresh Kedai Runcit: enter actual PACK quantity and cost'; END IF;
  if v_cost is null or v_cost<=0 or v_cost>5000 or v_cost<>round(v_cost,2) or owner_data.shop_payer(p->>'payer') is null or jsonb_typeof(p->'rows') is distinct from 'array' or jsonb_array_length(p->'rows') not between 1 and 100 then raise exception 'Select requests, actual unit price and payer';end if;
  if exists(select 1 from public.hub_option hx where hx.id=v_item and (hx.code like 'UBAT:%' or upper(hx.code) in ('TOP UP','PINJAM','UBAT','DOCTOR','PHONE','HANDPHONE','MOBILE PHONE','SMARTPHONE'))) then raise exception 'Use individual special item flow';end if;
  select * into pol from owner_data.shop_wh_policy where option_id=v_item;
  v_flag:=coalesce(pol.stock_managed,false);
  for v_row in select value from jsonb_array_elements(p->'rows') loop
   v_req:=(v_row->>'request_id')::uuid;
   select * into r from owner_data.shop_request where id=v_req for update;
   if r.id is null or r.option_id is distinct from v_item or r.kind='FOOD' or r.status<>'REQUESTED' or owner_data.shop_wh_review(r) is not null or (r.kind='PERSONAL' and r.worker_id is null) or exists(select 1 from owner_data.shop_wh_order ord where ord.request_id=r.id and ord.received_qty+ord.cancelled_qty<ord.qty) then raise exception 'One request changed or requires individual handling';end if;
   if r.bottle_id is not null then
    perform 1 from owner_data.shop_request q where q.bottle_id=r.bottle_id order by q.id for update;
    select array_agg(q.id order by q.id) into v_members from owner_data.shop_request q where q.bottle_id=r.bottle_id;
    if cardinality(v_members)<>r.bottle_n or cardinality(v_members) not between 1 and 3 or exists(select 1 from owner_data.shop_request q where q.id=any(v_members) and (q.status<>'REQUESTED' or q.worker_id is null or q.option_id is distinct from v_item or q.qty<>1 or q.farm_code<>r.farm_code or q.bottle_n<>r.bottle_n or owner_data.shop_wh_review(q) is not null or exists(select 1 from owner_data.shop_wh_order ord where ord.request_id=q.id and ord.received_qty+ord.cancelled_qty<ord.qty))) then raise exception 'Bottle group changed';end if;
    v_qty:=1;
   else
    v_members:=array[r.id];v_qty:=r.qty;
   end if;
   if v_members&&v_seen or nullif(v_row->>'qty','')::numeric is distinct from v_qty::numeric then raise exception 'Duplicate request or changed quantity';end if;
   v_seen:=v_seen||v_members;v_sell:=nullif(v_row->>'sell','')::numeric;
   if r.kind='PERSONAL' and r.bottle_id is null then
    if v_sell is null or v_sell<=0 or v_sell>5000 or v_sell<>round(v_sell,2) or (owner_data.shop_fixed_sell_for(v_item) is not null and v_sell<>owner_data.shop_fixed_sell_for(v_item)) then raise exception 'Check worker selling price';end if;
   else v_sell:=null;end if;
   if v_flag and (not coalesce(pol.opening_confirmed,false) or owner_data.shop_photo_count(r.id)>0 or not owner_data.shop_wh_spec_complete(v_item,r.detail)) then raise exception 'Verify stock specification individually';end if;
   v_spec:=case when r.bottle_id is not null or owner_data.shop_wh_spec_required(v_item) then btrim(coalesce(r.detail,'')) else '' end;
   v_rows:=v_rows||jsonb_build_array(jsonb_build_object('request_id',r.id,'qty',v_qty,'sell',v_sell,'spec',v_spec,'bottle_id',r.bottle_id));
   v_total:=v_total+v_qty*v_cost*owner_data.shop_stock_units_per_sale(v_item);
  end loop;
  if v_flag then
   for v_row in select jsonb_build_object('spec',min(q.value->>'spec'),'qty',sum((q.value->>'qty')::int),'allocations',jsonb_agg(q.value-'spec'-'bottle_id')) from jsonb_array_elements(v_rows) q group by owner_data.shop_wh_spec(q.value->>'spec') loop
    v_quick:=public.shop_owner_wh(jsonb_build_object('action','QUICK_STOCK','standard_purchase',true,'op_id',gen_random_uuid(),'item_id',v_item,'qty',(v_row->>'qty')::int*owner_data.shop_stock_units_per_sale(v_item),'unit_cost',v_cost,'unit_contract',p->>'unit_contract','stock_spec',v_row->>'spec','date',v_date,'payer',p->>'payer','received_verified',true,'allocations',v_row->'allocations'));
    if (v_quick->>'reserved_qty')::int is distinct from (v_row->>'qty')::int then raise exception 'Purchase allocation mismatch';end if;
   end loop;
  else
   -- Keep normal purchase validation active.
   perform set_config('owner_data.wh_internal','0',true);
   v_quick:=public.shop_owner_buy(jsonb_build_object('ids',to_jsonb(v_seen),'price',v_cost,'sells',coalesce((select jsonb_object_agg(q.value->>'request_id',q.value->'sell') from jsonb_array_elements(v_rows) q where q.value->>'sell' is not null),'{}'::jsonb),'bottle_prices',coalesce((select jsonb_object_agg(q.value->>'bottle_id',v_cost) from jsonb_array_elements(v_rows) q where q.value->>'bottle_id' is not null),'{}'::jsonb),'paid_by',p->>'payer','date',v_date,'client_id',v_op));
   if (v_quick->>'count')::int is distinct from cardinality(v_seen) then raise exception 'Purchase count mismatch';end if;
  end if;
  v_result:=jsonb_build_object('count',cardinality(v_seen),'physical_qty',(select sum((q.value->>'qty')::int) from jsonb_array_elements(v_rows) q)*owner_data.shop_stock_units_per_sale(v_item),'amount',v_total);
 elsif v_action='PURCHASE_PART' then
  v_req:=(p->>'request_id')::uuid;v_qty:=(p->>'qty')::int;v_cost:=nullif(p->>'unit_cost','')::numeric;v_sell:=nullif(p->>'sell','')::numeric;
  select * into r from owner_data.shop_request where id=v_req for update;
  if r.id is null or r.status<>'REQUESTED' or r.kind='FOOD' or r.bottle_id is not null or v_qty is null or v_qty<1 or v_qty>=r.qty or owner_data.shop_wh_review(r) is not null or owner_data.shop_photo_count(r.id)>0 or exists(select 1 from owner_data.shop_wh_order ord where ord.request_id=r.id and ord.received_qty+ord.cancelled_qty<ord.qty) or exists(select 1 from owner_data.shop_wh_policy w where w.option_id=r.option_id and w.stock_managed) then raise exception 'Partial direct purchase not eligible';end if;
  if exists(select 1 from public.hub_option opx where opx.id=r.option_id and (opx.code like 'UBAT:%' or upper(opx.code) in ('TOP UP','PHONE','HANDPHONE','MOBILE PHONE','SMARTPHONE','WHISKEY'))) or v_cost is null or v_cost<=0 or v_cost>5000 or v_cost<>round(v_cost,2) or length(coalesce(p->>'supplier',''))>100 or length(coalesce(p->>'ref',''))>80 then raise exception 'Check actual purchase quantity and price';end if;
  v_part:=owner_data.shop_wh_split(r.id,v_qty);
  v_result:=public.shop_owner_buy(jsonb_build_object('ids',jsonb_build_array(v_part),'price',v_cost,'sells',jsonb_build_object(v_part::text,v_sell),'paid_by',p->>'payer','date',v_date,'client_id',v_op,'supplier',p->>'supplier','ref',p->>'ref'))||jsonb_build_object('request_id',v_part,'purchased_qty',v_qty);
 elsif v_action='QUICK_STOCK' then
  -- Require an actual payer or an explicit unpaid choice. A lost/blank form field is never unpaid.
  IF coalesce(p->>'payment_status','')='UNPAID' THEN
   IF nullif(btrim(coalesce(p->>'payer','')),'') IS NOT NULL THEN RAISE EXCEPTION 'Unpaid choice conflicts with a selected payer';END IF;
  ELSIF owner_data.shop_payer(p->>'payer') IS NULL OR coalesce(p->>'payment_status','PAID')<>'PAID' THEN
   RAISE EXCEPTION 'Select who actually paid or explicitly select supplier unpaid';
  END IF;
  v_item:=(p->>'item_id')::uuid; v_qty:=(p->>'qty')::int; v_cost:=nullif(p->>'unit_cost','')::numeric;
  IF owner_data.shop_stock_units_per_sale(v_item)=3 AND coalesce(p->>'unit_contract','')<>'PACK_SET_V1' THEN RAISE EXCEPTION 'Refresh Kedai Runcit: enter actual PACK quantity and cost'; END IF;
  v_spec:=btrim(coalesce(p->>'stock_spec',''));
  select * into opt from public.hub_option where id=v_item and shown and list_code in ('FARM_ITEM','PERSONAL_ITEM','SHARED_ITEM') and code not like 'UBAT:%' and upper(code) not in ('TOP UP','PINJAM','UBAT','DOCTOR','SIM CARD');
  if opt.id is null or v_qty is null or v_qty<1 or v_qty>99999 or v_cost is null or v_cost<=0 or v_cost>5000 or v_cost<>round(v_cost,2) or length(v_spec)>80 or not owner_data.shop_wh_spec_complete(v_item,v_spec) then raise exception 'Verify item, exact specification, actual quantity and unit cost';end if;
  v_label:=btrim(coalesce(p->>'supplier',''));v_reason:=btrim(coalesce(p->>'ref',''));
  -- Standard one-request purchase: supplier and external receipt are optional.
  -- A missing supplier is explicitly recorded as unknown; an internal reference is not a receipt.
  if coalesce((p->>'standard_purchase')::boolean,false) and p ? 'allocations' then
   if v_label='' then v_label:='Supplier not recorded';end if;
   if v_reason='' then v_reason:='INTERNAL-'||v_op::text;end if;
  end if;
  if length(v_label) not between 1 and 100 then raise exception 'Enter actual supplier';end if;
  if not coalesce((p->>'received_verified')::boolean,false) then raise exception 'Confirm actual physical receipt';end if;
  select * into pol from owner_data.shop_wh_policy where option_id=v_item;
  if not coalesce(pol.stock_managed,false) or not pol.opening_confirmed then
   if not coalesce((p->>'opening_zero')::boolean,false) then raise exception 'Confirm opening stock first (zero only after actual count)';end if;
   if exists(select 1 from owner_data.shop_wh_batch where option_id=v_item and on_hand>0) or exists(select 1 from owner_data.shop_wh_order where option_id=v_item and received_qty+cancelled_qty<qty) then raise exception 'Resolve existing stock and orders first';end if;
   if not coalesce(pol.stock_managed,false) then
    v_sell:=owner_data.shop_fixed_sell_for(v_item);
    perform public.shop_owner_wh(jsonb_build_object('action','POLICY','op_id',gen_random_uuid(),'item_id',v_item,'stock',true,'price_mode',case when v_sell is null then 'VARIABLE' else 'FIXED' end,'fixed_sell',v_sell,'minimum',pol.minimum_qty,'pack',pol.pack_qty));
   end if;
   perform public.shop_owner_wh(jsonb_build_object('action','OPENING','op_id',gen_random_uuid(),'item_id',v_item,'qty',0,'date',v_date,'reason','Manager verified zero opening stock before actual purchase','unit_contract',p->>'unit_contract'));
  end if;
  -- Check actual available stock before creating any new receipt or payment for a request.
  if p ? 'allocations' then
   if jsonb_typeof(p->'allocations') is distinct from 'array' or jsonb_array_length(p->'allocations')>100 then raise exception 'Invalid selected requests';end if;
   for v_row in select value from jsonb_array_elements(p->'allocations') loop
    select * into r from owner_data.shop_request where id=(v_row->>'request_id')::uuid for update;
    if r.id is null or r.status<>'REQUESTED' or r.option_id is distinct from v_item then raise exception 'Request changed; refresh';end if;
    if owner_data.shop_wh_has_available(r) then raise exception 'Available stock exists — refresh and reserve before purchasing';end if;
   end loop;
  end if;
  v_quick:=public.shop_owner_wh(jsonb_build_object('action','ORDER','op_id',gen_random_uuid(),'item_id',v_item,'qty',v_qty,'supplier',v_label,'date',v_date,'ref',v_reason,'stock_spec',v_spec,'unit_contract',p->>'unit_contract'));
  v_received:=public.shop_owner_wh(jsonb_build_object('action','RECEIVE','op_id',gen_random_uuid(),'order_id',v_quick->>'order_id','qty',v_qty,'unit_cost',v_cost,'date',v_date,'unit_contract',p->>'unit_contract'));
  if coalesce(p->>'payment_status','PAID')<>'UNPAID' then
   if length(v_reason) not between 1 and 80 then raise exception 'Actual payment reference required';end if;
   v_paid:=public.shop_owner_wh(jsonb_build_object('action','PAY','op_id',gen_random_uuid(),'order_id',v_quick->>'order_id','amount',v_qty*v_cost,'payer',p->>'payer','date',v_date,'ref',v_reason));
  end if;
  -- Reserve only the explicitly selected requests against this newly purchased batch.
  v_n:=0;v_batch:=(v_received->>'batch_id')::uuid;
  if p ? 'allocations' then
   if jsonb_typeof(p->'allocations') is distinct from 'array' or jsonb_array_length(p->'allocations')>100 then raise exception 'Invalid selected requests';end if;
   perform set_config('owner_data.wh_internal','1',true);
   for v_row in select value from jsonb_array_elements(p->'allocations') loop
    v_n:=v_n+owner_data.shop_wh_pick_batch((v_row->>'request_id')::uuid,v_batch,(v_row->>'qty')::int,nullif(v_row->>'sell','')::numeric);
   end loop;
  end if;
  v_result:=jsonb_build_object('order_id',v_quick->>'order_id','batch_id',v_received->>'batch_id','receipt_id',v_received->>'receipt_id','pay_id',v_paid->>'pay_id','received_qty',v_qty,'amount',v_qty*v_cost,'reserved_qty',v_n);
 elsif v_action='OPENING' then
  v_item:=(p->>'item_id')::uuid;v_qty:=(p->>'qty')::int;v_cost:=nullif(p->>'unit_cost','')::numeric;v_reason:=btrim(coalesce(p->>'reason',''));v_spec:=btrim(coalesce(p->>'stock_spec',''));
  IF owner_data.shop_stock_units_per_sale(v_item)=3 AND coalesce(p->>'unit_contract','')<>'PACK_SET_V1' THEN RAISE EXCEPTION 'Refresh Kedai Runcit: enter actual PACK quantity and cost'; END IF;
  select * into pol from owner_data.shop_wh_policy where option_id=v_item for update;
  if not coalesce(pol.stock_managed,false) or pol.opening_confirmed then raise exception 'Opening stock already confirmed or item not stock-managed';end if;
  if v_qty is null or v_qty<0 or v_qty>99999 or length(v_reason)<1 then raise exception 'Enter verified opening quantity and evidence';end if;
  if v_qty>0 then
   if length(v_spec)>80 or not owner_data.shop_wh_spec_complete(v_item,v_spec) then raise exception 'Enter exact opening stock specification';end if;
   if v_cost is null or v_cost<=0 or v_cost>5000 or v_cost<>round(v_cost,2) then raise exception 'Verified actual opening unit cost required';end if;
   insert into owner_data.shop_wh_batch(option_id,received_on,original_qty,on_hand,unit_cost,source,ref,created_by,stock_spec) values(v_item,v_date,v_qty,v_qty,v_cost,'OPENING',left(v_reason,300),v_actor,v_spec) returning id into v_batch;
  end if;
  update owner_data.shop_wh_policy set opening_confirmed=true,updated_at=now(),updated_by=v_actor where option_id=v_item;
  null; -- Manual batch choice.
  v_result:=jsonb_build_object('batch_id',v_batch);
 elsif v_action='SYNC' then
  v_result:=jsonb_build_object('reserved_qty',0,'manual_batch_selection',true);
 elsif v_action='ORDER' then
  v_req:=nullif(p->>'request_id','')::uuid;v_item:=nullif(p->>'item_id','')::uuid;v_qty:=(p->>'qty')::int;
  if v_qty is null or v_qty<1 or v_qty>99999 or length(btrim(coalesce(p->>'supplier',''))) not between 1 and 100 then raise exception 'Enter order quantity and supplier';end if;
  if v_req is not null then
   select * into r from owner_data.shop_request where id=v_req for update;
   if r.id is null or r.status<>'REQUESTED' or r.kind='FOOD' or r.bottle_id is not null or owner_data.shop_wh_review(r) is not null then raise exception 'Request not eligible for supplier order';end if;
   v_item:=r.option_id;
   IF owner_data.shop_stock_units_per_sale(v_item)=3 THEN RAISE EXCEPTION 'Order Myanmar items by PACK as warehouse replenishment'; END IF;
   if exists(select 1 from public.hub_option where id=v_item and (code like 'UBAT:%' or code in ('TOP UP','WHISKEY'))) then raise exception 'Use existing special-item flow';end if;
   if exists(select 1 from owner_data.shop_wh_order where request_id=r.id and received_qty+cancelled_qty<qty) then raise exception 'Already ordered';end if;
   if v_qty>r.qty then raise exception 'Order the shortage only; extra stock is separate replenishment';end if;
   v_req:=owner_data.shop_wh_split(r.id,v_qty);
   v_label:=coalesce((select label from public.hub_option where id=v_item),r.custom_name);
  else
   select label into v_label from public.hub_option where id=v_item and shown;
   if v_label is null then raise exception 'Unknown item';end if;
  end if;
  IF owner_data.shop_stock_units_per_sale(v_item)=3 AND coalesce(p->>'unit_contract','')<>'PACK_SET_V1' THEN RAISE EXCEPTION 'Refresh Kedai Runcit: enter actual PACK quantity and cost'; END IF;
  select * into pol from owner_data.shop_wh_policy where option_id=v_item;
  v_flag:=coalesce(pol.stock_managed,false);
  v_spec:=btrim(coalesce(case when v_req is not null then r.detail else p->>'stock_spec' end,''));
  if v_req is not null and owner_data.shop_photo_count(r.id)>0 then v_flag:=false;end if;
  if v_flag and (length(v_spec)>80 or not owner_data.shop_wh_spec_complete(v_item,v_spec)) then raise exception 'Enter exact stock specification';end if;
  if v_req is null and not v_flag then raise exception 'Only stock-managed goods can be replenished without a request';end if;
  if v_flag and not pol.opening_confirmed then raise exception 'Confirm actual opening stock first';end if;
  if v_flag and v_req is not null and owner_data.shop_wh_has_available(r) then raise exception 'Available stock exists — refresh and reserve before ordering';end if;
  insert into owner_data.shop_wh_order(option_id,request_id,item,supplier,ordered_on,qty,ref,created_by,stock_order,stock_spec)
  values(v_item,v_req,v_label,btrim(p->>'supplier'),v_date,v_qty,nullif(left(btrim(coalesce(p->>'ref','')),100),''),v_actor,v_flag,v_spec) returning id into v_id;
  v_result:=jsonb_build_object('order_id',v_id,'request_id',v_req);
 elsif v_action='RECEIVE' then
  select * into o from owner_data.shop_wh_order where id=(p->>'order_id')::uuid for update;
  IF owner_data.shop_stock_units_per_sale(o.option_id)=3 AND coalesce(p->>'unit_contract','')<>'PACK_SET_V1' THEN RAISE EXCEPTION 'Refresh Kedai Runcit: enter actual PACK quantity and cost'; END IF;
  IF owner_data.shop_stock_units_per_sale(o.option_id)=3 AND o.request_id IS NOT NULL THEN RAISE EXCEPTION 'Legacy linked order requires stock reconciliation'; END IF;
  v_qty:=(p->>'qty')::int;v_cost:=nullif(p->>'unit_cost','')::numeric;v_sell:=nullif(p->>'sell','')::numeric;
  if o.id is null or v_qty is null or v_qty<1 or v_qty>o.qty-o.received_qty-o.cancelled_qty then raise exception 'Receipt exceeds outstanding order';end if;
  if v_date<o.ordered_on or v_cost is null or v_cost<=0 or v_cost>5000 or v_cost<>round(v_cost,2) then raise exception 'Check receipt date and actual unit cost';end if;
  if o.request_id is not null then
   select * into r from owner_data.shop_request where id=o.request_id for update;
   if r.status<>'REQUESTED' or r.qty<v_qty or owner_data.shop_wh_review(r) is not null then raise exception 'Request changed or needs review';end if;
  end if;
  select * into pol from owner_data.shop_wh_policy where option_id=o.option_id;
  if o.stock_order then
   if not coalesce(pol.stock_managed,false) or not pol.opening_confirmed then raise exception 'Stock policy changed';end if;
   insert into owner_data.shop_wh_batch(option_id,order_id,received_on,original_qty,on_hand,unit_cost,source,ref,created_by,stock_spec) values(o.option_id,o.id,v_date,v_qty,v_qty,v_cost,'RECEIPT',o.ref,v_actor,o.stock_spec) returning id into v_batch;
   if o.request_id is not null then v_part:=owner_data.shop_wh_reserve(o.request_id,v_batch,v_qty);end if;
  else
   if o.request_id is null or (coalesce(pol.stock_managed,false) and owner_data.shop_photo_count(r.id)=0) then raise exception 'Request or stock policy changed';end if;
   if r.kind='PERSONAL' then
    if owner_data.shop_fixed_sell_for(o.option_id) is not null then
     if v_sell is not null and v_sell<>owner_data.shop_fixed_sell_for(o.option_id) then raise exception 'Fixed selling price cannot change';end if;
     v_sell:=owner_data.shop_fixed_sell_for(o.option_id);
    end if;
    if v_sell is null or v_sell<=0 or v_sell>5000 or v_sell<>round(v_sell,2) then raise exception 'Enter agreed selling price';end if;
   else v_sell:=null;end if;
   v_part:=owner_data.shop_wh_split(r.id,v_qty);
   update owner_data.shop_request set status='BOUGHT',bought_at=now(),bought_by=v_actor,buy_price=v_cost,sell_price=v_sell,pay_id=null,buy=jsonb_build_object('price',v_cost,'date',v_date,'warehouse_order',o.id) where id=v_part;
  end if;
  update owner_data.shop_wh_order set received_qty=received_qty+v_qty where id=o.id;
  insert into owner_data.shop_wh_receipt(order_id,request_id,batch_id,received_on,qty,unit_cost,sell_price,created_by) values(o.id,v_part,v_batch,v_date,v_qty,v_cost,v_sell,v_actor) returning id into v_id;
  -- Manual batch choice: leave remaining stock available.
  v_result:=jsonb_build_object('receipt_id',v_id,'batch_id',v_batch,'request_id',v_part);
 elsif v_action='PAY' then
  select * into o from owner_data.shop_wh_order where id=(p->>'order_id')::uuid for update;
  v_cost:=nullif(p->>'amount','')::numeric;v_reason:=btrim(coalesce(p->>'ref',''));
  if o.id is null or v_cost is null or v_cost<=0 or v_cost>99999999 or v_cost<>round(v_cost,2) or length(v_reason) not between 1 and 80 or v_date<o.ordered_on then raise exception 'Enter verified actual payment, date and reference';end if;
  if o.receipt_group_id is not null then raise exception 'Use receipt group payment instead';end if;
  if owner_data.shop_wh_pending_refund(o.id)>0 then raise exception 'Classify actual warehouse refunds before recording further payment';end if;
  if exists(select 1 from owner_data.shop_wh_pay x join owner_data.shop_wh_order y on y.id=x.order_id join owner_data.shop_payment m on m.id=x.payment_id where m.voided_at is null and lower(btrim(y.supplier))=lower(btrim(o.supplier)) and lower(btrim(x.ref))=lower(v_reason)) then raise exception 'Payment reference already recorded for this supplier; use the original payment or receipt reconciliation';end if;
  v_payment:=owner_data.shop_pay_new(p->>'payer',v_cost,'PURCHASE',o.item||' · '||o.supplier,v_date,v_reason,v_op);
  insert into owner_data.shop_wh_pay(payment_id,order_id,ref) values(v_payment,o.id,v_reason);
  v_result:=jsonb_build_object('pay_id',v_payment,'amount',v_cost);
 elsif v_action='CANCEL_ORDER' then
  select * into o from owner_data.shop_wh_order where id=(p->>'order_id')::uuid for update;
  v_qty:=(p->>'qty')::int;v_reason:=btrim(coalesce(p->>'reason',''));
  if o.id is null or v_qty is null or v_qty<1 or v_qty>o.qty-o.received_qty-o.cancelled_qty or length(v_reason)<1 then raise exception 'Invalid cancellation';end if;
  if owner_data.shop_wh_pending_refund(o.id)>0 then raise exception 'Classify actual warehouse refunds before cancelling remainder';end if;
  if coalesce((select sum(owner_data.shop_wh_order_payment_net(m.id,w.order_id)) from owner_data.shop_wh_pay w join owner_data.shop_payment m on m.id=w.payment_id where w.order_id=o.id and m.voided_at is null),0)>(coalesce((select sum(x.qty*x.unit_cost) from owner_data.shop_wh_receipt x where x.order_id=o.id),0)-owner_data.shop_wh_order_rebate(o.id)) then raise exception 'Unreconciled supplier advance — actual refund required before cancellation';end if;
  if o.request_id is not null and v_qty<o.qty-o.received_qty-o.cancelled_qty then
   -- Split the cancelled portion so only the remaining ordered quantity retains the order.
   perform owner_data.shop_wh_split(o.request_id,v_qty);
  end if;
  update owner_data.shop_wh_order set cancelled_qty=cancelled_qty+v_qty where id=o.id;
  -- Manual batch choice: leave remaining stock available.
 elsif v_action='ADJUST' then
  v_qty:=(p->>'qty')::int;v_reason:=btrim(coalesce(p->>'reason',''));v_item:=nullif(p->>'item_id','')::uuid;
  if v_qty is null or v_qty=0 or abs(v_qty)>99999 or length(v_reason) not between 1 and 300 then raise exception 'Enter adjustment quantity and reason';end if;
  if v_qty<0 then
   select * into b from owner_data.shop_wh_batch where id=(p->>'batch_id')::uuid for update;
   if b.id is null then raise exception 'Unknown batch';end if;
   IF owner_data.shop_stock_units_per_sale(b.option_id)=3 AND coalesce(p->>'unit_contract','')<>'PACK_SET_V1' THEN RAISE EXCEPTION 'Refresh Kedai Runcit: enter actual PACK quantity and cost'; END IF;
   select coalesce(sum(qty),0) into v_reserved from owner_data.shop_wh_alloc where batch_id=b.id and status='READY';
   if -v_qty>b.on_hand-v_reserved then raise exception 'Adjustment conflicts with reserved stock';end if;
   update owner_data.shop_wh_batch set on_hand=on_hand+v_qty where id=b.id;v_batch:=b.id;
  else
   IF owner_data.shop_stock_units_per_sale(v_item)=3 AND coalesce(p->>'unit_contract','')<>'PACK_SET_V1' THEN RAISE EXCEPTION 'Refresh Kedai Runcit: enter actual PACK quantity and cost'; END IF;
   select * into pol from owner_data.shop_wh_policy where option_id=v_item for update;
   v_cost:=nullif(p->>'unit_cost','')::numeric;
   if not coalesce(pol.stock_managed,false) or not pol.opening_confirmed or v_cost is null or v_cost<=0 or v_cost>5000 or v_cost<>round(v_cost,2) then raise exception 'Confirmed stock policy and verified cost required';end if;
   v_spec:=btrim(coalesce(p->>'stock_spec',''));
   if length(v_spec)>80 or not owner_data.shop_wh_spec_complete(v_item,v_spec) then raise exception 'Enter exact stock specification';end if;
   insert into owner_data.shop_wh_batch(option_id,received_on,original_qty,on_hand,unit_cost,source,ref,created_by,stock_spec) values(v_item,v_date,v_qty,v_qty,v_cost,'ADJUST_UP',left(v_reason,300),v_actor,v_spec) returning id into v_batch;
   null; -- Manual batch choice.
  end if;
  insert into owner_data.shop_wh_adjust(batch_id,delta,reason,actual_on,created_by) values(v_batch,v_qty,v_reason,v_date,v_actor);
 elsif v_action='DELIVER_FARM' then
  v_farm:=p->>'farm';
  if coalesce(v_farm,'') not in ('AD 1','AD 2','AD 3') or nullif(p->>'date','') is null or jsonb_typeof(p->'rows') is distinct from 'array' or jsonb_array_length(p->'rows') not between 1 and 100 or not coalesce((p->>'physical_verified')::boolean,false) then raise exception 'Confirm actual delivery, farm, date and selected goods';end if;
  if to_char(v_date,'YYYY-MM')<'2026-11' then raise exception 'Use historical handover for older months';end if;
  for v_row in select value from jsonb_array_elements(p->'rows') loop
   v_req:=(v_row->>'request_id')::uuid;
   select * into r from owner_data.shop_request where id=v_req for update;
   if r.id is null or r.farm_code is distinct from v_farm or r.status<>'BOUGHT' or owner_data.shop_wh_review(r) is not null or coalesce(r.buy->>'fulfilled_pending','')='true' then raise exception 'Selected goods changed or require review';end if;
   if v_req=any(v_seen) or (v_row->>'qty')::numeric is distinct from r.qty then raise exception 'Duplicate item or changed quantity — refresh';end if;
   if nullif(r.buy->>'date','') is not null and v_date<(r.buy->>'date')::date then raise exception 'Delivery date precedes recorded purchase';end if;
   if r.kind='PERSONAL' and owner_data.shop_reentry_entry(r.id) is null and public.salary_month_locked(to_char(v_date,'YYYY-MM')) then raise exception 'Salary month is locked';end if;
   if r.bottle_id is not null then
    perform 1 from owner_data.shop_request x where x.bottle_id=r.bottle_id order by x.id for update;
    select array_agg(x.id order by x.id) into v_members from owner_data.shop_request x where x.bottle_id=r.bottle_id;
    if cardinality(v_members) is distinct from r.bottle_n or v_seen&&v_members or exists(select 1 from owner_data.shop_request x where x.id=any(v_members) and (x.farm_code is distinct from v_farm or x.status<>'BOUGHT' or owner_data.shop_wh_review(x) is not null or coalesce(x.buy->>'fulfilled_pending','')='true' or x.qty<>1 or x.bottle_n<>r.bottle_n)) then raise exception 'Whole group changed or already selected';end if;
    v_cash:=coalesce(v_row->'cash_ids','[]'::jsonb);
    if jsonb_typeof(v_cash) is distinct from 'array' or exists(select 1 from jsonb_array_elements_text(v_cash) y where not (y::uuid=any(v_members))) then raise exception 'Invalid actual cash members';end if;
    if not coalesce((p->>'deduction_authorised')::boolean,false) and exists(select 1 from unnest(v_members) as mem(id) where owner_data.shop_reentry_entry(mem.id) is null and not (v_cash ? mem.id::text)) then raise exception 'Confirm lawful deductions for unpaid members';end if;
    v_seen:=v_seen||v_members;
    if coalesce(r.buy->>'warehouse_bottle','')='true' then
     v_quick:=public.shop_owner_wh(jsonb_build_object('action','ISSUE_BOTTLE','op_id',gen_random_uuid(),'request_id',r.id,'date',v_date,'cash_ids',v_cash,'physical_verified',true,'deduction_authorised',coalesce((p->>'deduction_authorised')::boolean,false)));
     v_count:=v_count+coalesce((v_quick->>'count')::int,0);
    else
     for v_member in select * from owner_data.shop_request x where x.id=any(v_members) order by x.id loop
      v_direct:=v_direct||jsonb_build_array(jsonb_build_object('id',v_member.id,'worker_paid',v_cash ? v_member.id::text));
     end loop;
    end if;
   else
    v_seen:=v_seen||r.id;
    if r.kind='PERSONAL' and owner_data.shop_reentry_entry(r.id) is null and not coalesce((v_row->>'worker_paid')::boolean,false) and not coalesce((p->>'deduction_authorised')::boolean,false) then raise exception 'Confirm lawful deduction or actual worker cash payment';end if;
    if r.kind='PERSONAL' and (nullif(v_row->>'sell','')::numeric is null or nullif(v_row->>'sell','')::numeric<=0) then raise exception 'Confirm agreed selling price';end if;
    if exists(select 1 from owner_data.shop_wh_alloc x where x.request_id=r.id and x.status='READY') or r.wh_receipt_parent is not null or exists(select 1 from owner_data.shop_wh_receipt x where x.request_id=r.id) then
     v_quick:=public.shop_owner_wh(jsonb_build_object('action','ISSUE','op_id',gen_random_uuid(),'request_id',r.id,'qty',r.qty,'date',v_date,'sell',v_row->>'sell','worker_paid',coalesce((v_row->>'worker_paid')::boolean,false),'deduction_authorised',coalesce((p->>'deduction_authorised')::boolean,false)));
     v_count:=v_count+coalesce((v_quick->>'count')::int,0);
    else
     v_direct:=v_direct||jsonb_build_array(jsonb_build_object('id',r.id,'sell',v_row->>'sell','worker_paid',coalesce((v_row->>'worker_paid')::boolean,false),'share_ids','[]'::jsonb));
    end if;
   end if;
  end loop;
  if jsonb_array_length(v_direct)>0 then
   perform set_config('owner_data.wh_internal','0',true);
   v_quick:=public.shop_owner_hand(jsonb_build_object('lines',v_direct,'date',v_date,'deduction_authorised',p->'deduction_authorised'));v_count:=v_count+coalesce((v_quick->>'count')::int,0);
  end if;
  if v_count<>cardinality(v_seen) then raise exception 'Delivery result count differs from selection';end if;
  v_result:=jsonb_build_object('count',v_count,'farm',v_farm,'month',to_char(v_date,'YYYY-MM'),'physical_groups',jsonb_array_length(p->'rows'));
 elsif v_action='ISSUE_BOTTLE' then
  if not coalesce((p->>'physical_verified')::boolean,false) then raise exception 'Confirm actual whole unit delivery';end if;
  select * into r from owner_data.shop_request where id=(p->>'request_id')::uuid for update;
  if r.id is null or r.bottle_id is null or r.status<>'BOUGHT' or coalesce(r.buy->>'warehouse_bottle','')<>'true' then raise exception 'Not a reserved whole-bottle group';end if;
  select * into b from owner_data.shop_wh_batch where id=(r.buy->>'batch_id')::uuid for update;
  if b.id is null or v_date<b.received_on then raise exception 'Check physical delivery date';end if;
  if not exists(select 1 from owner_data.shop_wh_alloc z where z.request_id=(r.buy->>'allocation_id')::uuid and z.batch_id=b.id and z.status='READY' and z.qty=1) then raise exception 'Reservation unavailable';end if;
  perform 1 from owner_data.shop_request x where x.bottle_id=r.bottle_id order by x.id for update;
  if (select count(*) from owner_data.shop_request x where x.bottle_id=r.bottle_id)<>r.bottle_n or exists(select 1 from owner_data.shop_request x where x.bottle_id=r.bottle_id and (x.status<>'BOUGHT' or x.buy->>'allocation_id' is distinct from r.buy->>'allocation_id' or owner_data.shop_wh_review(x) is not null)) then raise exception 'Whole group changed or needs review';end if;
  if jsonb_typeof(p->'cash_ids') is distinct from 'array' or exists(select 1 from jsonb_array_elements_text(p->'cash_ids') y where not exists(select 1 from owner_data.shop_request x where x.bottle_id=r.bottle_id and x.id=y::uuid)) then raise exception 'Invalid cash confirmation';end if;
  if not coalesce((p->>'deduction_authorised')::boolean,false) and exists(select 1 from owner_data.shop_request x where x.bottle_id=r.bottle_id and owner_data.shop_reentry_entry(x.id) is null and not (p->'cash_ids' ? x.id::text)) then raise exception 'Confirm authorised deductions or actual cash receipts for every member';end if;
  perform set_config('owner_data.wh_bottle_issue',r.bottle_id::text,true);
  select jsonb_agg(jsonb_build_object('id',x.id,'worker_paid',p->'cash_ids' ? x.id::text) order by x.id) into v_quick from owner_data.shop_request x where x.bottle_id=r.bottle_id;
  v_result:=public.shop_owner_hand(jsonb_build_object('lines',v_quick,'date',v_date,'deduction_authorised',p->'deduction_authorised'));
  perform set_config('owner_data.wh_bottle_issue','',true);
 elsif v_action='ISSUE' then
  select * into r from owner_data.shop_request where id=(p->>'request_id')::uuid for update;
  if r.bottle_id is not null then raise exception 'Confirm whole-bottle group together';end if;
  if r.id is null or r.status<>'BOUGHT' or not (exists(select 1 from owner_data.shop_wh_alloc where request_id=r.id and status='READY') or r.wh_receipt_parent is not null or exists(select 1 from owner_data.shop_wh_receipt where request_id=r.id)) then raise exception 'Not a warehouse-ready line';end if;
  if r.kind='PERSONAL' and owner_data.shop_reentry_entry(r.id) is null and not(coalesce((p->>'worker_paid')::boolean,false) or coalesce((p->>'deduction_authorised')::boolean,false)) then raise exception 'Confirm authorised deduction or worker cash payment';end if;
  v_qty:=coalesce(nullif(p->>'qty','')::int,r.qty);
  v_part:=owner_data.shop_wh_split_ready(r.id,v_qty);
  v_result:=public.shop_owner_hand(jsonb_build_object('lines',jsonb_build_array(jsonb_build_object('id',v_part,'share_ids',coalesce(p->'share_ids','[]'::jsonb),'sell',coalesce(nullif(p->>'sell','')::numeric,r.wh_fixed_sell,r.sell_price),'worker_paid',coalesce((p->>'worker_paid')::boolean,false))),'date',v_date,'deduction_authorised',p->'deduction_authorised'));
 elsif v_action='LINK_ITEM' then
  v_req:=(p->>'request_id')::uuid;v_item:=(p->>'item_id')::uuid;
  select * into r from owner_data.shop_request where id=v_req for update;
  if r.id is null or r.status<>'REQUESTED' or r.option_id is not null or r.kind<>'PERSONAL' then raise exception 'Only unlinked personal request can be linked';end if;
  select * into opt from public.hub_option where id=v_item and list_code='PERSONAL_ITEM' and shown and code not like 'UBAT:%' and code not in ('TOP UP','WHISKEY','PINJAM','DOCTOR','UBAT');
  if opt.id is null then raise exception 'Choose the actual matching catalogue item';end if;
  if owner_data.shop_wh_review(r) in ('INSTALMENT','MEDICAL','WORKER') then raise exception 'Resolve special case first';end if;
  v_reason:=btrim(coalesce(p->>'reason',''));if length(v_reason)<1 then raise exception 'Confirm the actual item match';end if;
  update owner_data.shop_request set option_id=v_item where id=v_req;
  insert into owner_data.shop_wh_review_resolution(request_id,mode,reason,created_by) values(v_req,'LINKED',left(v_reason,300),v_actor);
  null; -- Manual batch choice.
 else raise exception 'Unknown Warehouse action';
 end if;
 perform set_config('owner_data.wh_internal','0',true);
 v_result:=jsonb_build_object('ok',true,'op_id',v_op)||v_result;
 insert into owner_data.shop_wh_op(id,actor,payload,result) values(v_op,v_actor,p,v_result);
 return v_result;
end $function$;
REVOKE ALL ON FUNCTION owner_data.shop_stock_units_per_sale(uuid) FROM PUBLIC,anon,authenticated;

-- v145: book reservation correction only. No change to physical stock, payments or Salary.
DO $migration$
DECLARE
 r owner_data.shop_request; a owner_data.shop_wh_alloc; b owner_data.shop_wh_batch;
 k constant uuid:='cd479642-6c04-4d12-bcb7-3d929b6cb8a1';
 blue constant uuid:='a043f4e4-5e0b-4e0a-a1d3-3b324aa3ba24';
 rid constant uuid:='3f17d003-84e1-4364-a9e6-819f04e1e5d3';
 bid constant uuid:='2e38dc72-f223-4763-9d3a-8296688ecb7c';
BEGIN
 PERFORM pg_advisory_xact_lock(27112026,64);
 IF (SELECT count(*) FROM public.hub_option WHERE list_code='PERSONAL_ITEM' AND ((id=k AND code='ROKOK') OR (id=blue AND code='ROKOK MYANMAR BLUE')) AND shown)<>2 THEN RAISE EXCEPTION 'Catalogue changed; stop'; END IF;
 IF EXISTS(SELECT 1 FROM owner_data.shop_wh_order WHERE option_id IN(k,blue) AND request_id IS NOT NULL AND received_qty+cancelled_qty<qty) THEN RAISE EXCEPTION 'Linked supplier order requires review'; END IF;
 IF NOT EXISTS(SELECT 1 FROM owner_data.shop_wh_policy WHERE option_id=k AND stock_managed AND opening_confirmed AND price_mode='FIXED' AND fixed_sell=56) THEN RAISE EXCEPTION 'King Star policy changed'; END IF;
 INSERT INTO owner_data.shop_item_unit(option_id,unit) VALUES(blue,'SET') ON CONFLICT(option_id) DO NOTHING;
 -- BLUE policy is created by the authenticated manager at first verified receipt/opening. Do not invent an updated_by actor.
 IF EXISTS(SELECT 1 FROM owner_data.shop_wh_policy WHERE option_id IN(k,blue) AND (NOT stock_managed OR price_mode IS DISTINCT FROM 'FIXED' OR fixed_sell IS DISTINCT FROM 56::numeric)) OR EXISTS(SELECT 1 FROM owner_data.shop_item_unit WHERE option_id IN(k,blue) AND unit IS DISTINCT FROM 'SET') THEN RAISE EXCEPTION 'Expected SET and fixed price'; END IF;
 SELECT * INTO r FROM owner_data.shop_request WHERE id=rid FOR UPDATE;
 SELECT * INTO a FROM owner_data.shop_wh_alloc WHERE request_id=rid FOR UPDATE;
 SELECT * INTO b FROM owner_data.shop_wh_batch WHERE id=bid FOR UPDATE;
 IF r.id IS NULL OR a.request_id IS NULL OR b.id IS NULL OR r.option_id<>k OR r.status<>'BOUGHT' OR r.qty<>1 OR r.pay_id IS NOT NULL OR r.sell_price IS DISTINCT FROM 56::numeric OR r.wh_fixed_sell IS DISTINCT FROM 56::numeric OR a.status<>'READY' OR a.batch_id<>bid OR a.fixed_sell IS DISTINCT FROM 56::numeric OR b.option_id<>k OR b.original_qty<>4 OR b.on_hand<>4 OR b.unit_cost IS DISTINCT FROM 17.5::numeric OR r.buy->>'batch_id' IS DISTINCT FROM bid::text OR NOT EXISTS(
 SELECT 1 FROM owner_data.shop_entry e JOIN public.salary_personal s ON s.id=e.personal_id WHERE e.id=owner_data.shop_reentry_entry(rid) AND e.worker_id=r.worker_id AND s.worker_id=r.worker_id AND e.voided_at IS NULL AND s.voided_at IS NULL AND e.qty=1 AND e.unit_price=56 AND e.amount=56 AND (s.data->>'amount')::numeric=56
 ) OR owner_data.shop_reentry_sell(rid) IS DISTINCT FROM 56::numeric THEN RAISE EXCEPTION 'Original reservation or payroll changed; stop'; END IF;
 IF a.qty=3 AND r.buy_price=b.unit_cost*3 AND r.buy->>'stock_units_per_sale'='3' THEN RETURN; END IF;
 IF a.qty<>1 OR r.buy_price IS DISTINCT FROM b.unit_cost OR (r.buy->>'price')::numeric IS DISTINCT FROM b.unit_cost OR b.on_hand-coalesce((SELECT sum(qty) FROM owner_data.shop_wh_alloc WHERE batch_id=bid AND status='READY' AND request_id<>rid),0)<3 THEN RAISE EXCEPTION 'Original reservation not safely correctable'; END IF;
 UPDATE owner_data.shop_wh_alloc SET qty=3 WHERE request_id=rid;
 UPDATE owner_data.shop_request SET buy_price=b.unit_cost*3,
 buy=r.buy||jsonb_build_object('price',b.unit_cost*3,'stock_units_per_sale',3,'stock_unit_cost',b.unit_cost,'sale_unit','SET','stock_unit','PACK','unit_correction_v145',jsonb_build_object('previous_reserved_qty',a.qty,'previous_buy_price',r.buy_price,'previous_buy',r.buy,'corrected_at',now(),'physical_stock_not_changed',true,'original_salary_preserved',true))
 WHERE id=rid;
END $migration$;
