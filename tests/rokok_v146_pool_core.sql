
-- v146 isolated pooled stock core. NOT activated by existing BUY/DELIVERY RPCs.
-- All money is integer cents. No public endpoint, no salary or payment writes.
create table owner_data.shop_rokok_pool_v146 (
 item_id uuid primary key references public.hub_option(id),
 packs bigint not null check (packs>=0),
 value_cents bigint not null check (value_cents>=0),
 reserved_packs bigint not null default 0 check(reserved_packs>=0 and reserved_packs<=packs),
 check(packs<>0 or value_cents=0)
);
create table owner_data.shop_rokok_reservation_v146 (
 request_id uuid primary key,
 item_id uuid not null references owner_data.shop_rokok_pool_v146(item_id),
 remaining_sets integer not null check(remaining_sets>=0),
 original_sets integer not null check(original_sets>0 and remaining_sets<=original_sets)
);
create table owner_data.shop_rokok_event_v146 (
 op_id uuid primary key,
 item_id uuid not null references owner_data.shop_rokok_pool_v146(item_id),
 kind text not null check(kind in ('OPEN','BUY','RESERVE','RELEASE','ISSUE','RETURN')),
 request_id uuid,
 source_id uuid,
 packs bigint not null check(packs>=0),
 cost_cents bigint not null check(cost_cents>=0),
 payload jsonb not null,
 result jsonb not null,
 created_at timestamptz not null default now()
);
-- A purchase/opening source and a return source can be imported only once.
create unique index shop_rokok_event_v146_source_once on owner_data.shop_rokok_event_v146(kind,source_id) where source_id is not null and kind in ('OPEN','BUY','RETURN');
alter table owner_data.shop_rokok_pool_v146 enable row level security;
alter table owner_data.shop_rokok_reservation_v146 enable row level security;
alter table owner_data.shop_rokok_event_v146 enable row level security;
revoke all on owner_data.shop_rokok_pool_v146,owner_data.shop_rokok_reservation_v146,owner_data.shop_rokok_event_v146 from public,anon,authenticated;
create function owner_data.shop_rokok_post_v146(p jsonb) returns jsonb
language plpgsql security invoker set search_path=pg_catalog,owner_data,public as $fn$
declare
 v_op uuid:=(p->>'op_id')::uuid; v_item uuid:=(p->>'item_id')::uuid; v_kind text:=p->>'kind';
 v_req uuid:=nullif(p->>'request_id','')::uuid; v_source uuid:=nullif(p->>'source_id','')::uuid;
 v_qty bigint:=coalesce((p->>'qty')::bigint,0); v_cents bigint:=coalesce((p->>'cost_cents')::bigint,0);
 v_packs bigint:=0; v_cost bigint:=0; v_result jsonb;
 b owner_data.shop_rokok_pool_v146; rr owner_data.shop_rokok_reservation_v146; ev owner_data.shop_rokok_event_v146;
begin
 if v_op is null or v_item is null or v_kind is null or owner_data.shop_stock_units_per_sale(v_item)<>3 or v_qty<0 or v_qty>999999 or v_cents<0 then raise exception 'Invalid ROKOK operation';end if;
 -- Serialise each product, including first opening. op_id is globally unique.
 perform pg_advisory_xact_lock(hashtextextended('rokok-v146:'||v_item::text,0));
 select * into ev from owner_data.shop_rokok_event_v146 where op_id=v_op;
 if found then
  if ev.payload is distinct from p then raise exception 'Operation ID conflict';end if;
  return ev.result;
 end if;
 select * into b from owner_data.shop_rokok_pool_v146 where item_id=v_item for update;
 if v_kind='OPEN' then
  if b.item_id is not null or v_source is null or (v_qty=0 and v_cents<>0) then raise exception 'Opening already exists or invalid source';end if;
  insert into owner_data.shop_rokok_pool_v146(item_id,packs,value_cents) values(v_item,v_qty,v_cents);
  v_packs:=v_qty;v_cost:=v_cents;
 else
  if b.item_id is null then raise exception 'Confirm opening first';end if;
  if v_kind='BUY' then
   if v_qty<=0 or v_cents<=0 or v_source is null then raise exception 'Actual purchase reference and amount required';end if;
   v_packs:=v_qty;v_cost:=v_cents;
   update owner_data.shop_rokok_pool_v146 set packs=packs+v_packs,value_cents=value_cents+v_cost where item_id=v_item;
  elsif v_kind='RESERVE' then
   if v_req is null or v_qty<=0 or v_qty*3>b.packs-b.reserved_packs then raise exception 'Insufficient available stock or invalid order';end if;
   v_packs:=v_qty*3;
   insert into owner_data.shop_rokok_reservation_v146(request_id,item_id,remaining_sets,original_sets) values(v_req,v_item,v_qty,v_qty);
   update owner_data.shop_rokok_pool_v146 set reserved_packs=reserved_packs+v_packs where item_id=v_item;
  elsif v_kind in ('ISSUE','RELEASE') then
   select * into rr from owner_data.shop_rokok_reservation_v146 where request_id=v_req for update;
   if rr.request_id is null or rr.item_id<>v_item or v_qty<=0 or v_qty>rr.remaining_sets then raise exception 'Reservation missing or quantity invalid';end if;
   v_packs:=v_qty*3;
   update owner_data.shop_rokok_reservation_v146 set remaining_sets=remaining_sets-v_qty where request_id=v_req;
   if v_kind='ISSUE' then
    v_cost:=round(b.value_cents::numeric*v_packs/b.packs)::bigint;
    update owner_data.shop_rokok_pool_v146 set packs=packs-v_packs,value_cents=value_cents-v_cost,reserved_packs=reserved_packs-v_packs where item_id=v_item;
   else
    update owner_data.shop_rokok_pool_v146 set reserved_packs=reserved_packs-v_packs where item_id=v_item;
   end if;
  elsif v_kind='RETURN' then
   -- Full return of a single actual ISSUE event; original historical cost restored.
   select * into ev from owner_data.shop_rokok_event_v146 where op_id=v_source and kind='ISSUE';
   if ev.op_id is null or ev.item_id<>v_item or ev.request_id is distinct from v_req or v_qty*3<>ev.packs then raise exception 'Original issued quantity must match';end if;
   v_packs:=ev.packs;v_cost:=ev.cost_cents;
   update owner_data.shop_rokok_pool_v146 set packs=packs+v_packs,value_cents=value_cents+v_cost where item_id=v_item;
  else raise exception 'Unknown ROKOK operation';
  end if;
 end if;
 select * into b from owner_data.shop_rokok_pool_v146 where item_id=v_item;
 v_result:=jsonb_build_object('ok',true,'packs',b.packs,'reserved_packs',b.reserved_packs,'value_cents',b.value_cents,'movement_packs',v_packs,'movement_cost_cents',v_cost);
 insert into owner_data.shop_rokok_event_v146(op_id,item_id,kind,request_id,source_id,packs,cost_cents,payload,result) values(v_op,v_item,v_kind,v_req,v_source,v_packs,v_cost,p,v_result);
 return v_result;
end;
$fn$;
revoke all on function owner_data.shop_rokok_post_v146(jsonb) from public,anon,authenticated;
-- Inactive: no triggers, no changes to existing warehouse / salary RPCs, no real-data import.
