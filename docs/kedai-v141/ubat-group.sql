-- v141 UBAT medicine variants. Existing root/doctor and expense records retained.
BEGIN;
DO $guard$ BEGIN
IF md5(pg_get_functiondef('owner_data.shop_delivery_capture()'::regprocedure)) IS DISTINCT FROM 'a0d25b279d940038ee379e471736d933' THEN RAISE EXCEPTION 'Live function changed: shop_delivery_capture'; END IF;
IF md5(pg_get_functiondef('public.shop_owner_buy(jsonb)'::regprocedure)) IS DISTINCT FROM '956d561108366c1d427cfa7158eebded' THEN RAISE EXCEPTION 'Live function changed: shop_owner_buy'; END IF;
IF md5(pg_get_functiondef('public.shop_owner_item_add(jsonb)'::regprocedure)) IS DISTINCT FROM '6082b6183635f1d3607697806b67632c' THEN RAISE EXCEPTION 'Live function changed: shop_owner_item_add'; END IF;
IF md5(pg_get_functiondef('public.shop_owner_item_flag(jsonb)'::regprocedure)) IS DISTINCT FROM '33cf700c54a93000787f439a6d73abcc' THEN RAISE EXCEPTION 'Live function changed: shop_owner_item_flag'; END IF;
IF md5(pg_get_functiondef('public.shop_owner_item_move(jsonb)'::regprocedure)) IS DISTINCT FROM '10503be3f5cfaefd183415b805f94e85' THEN RAISE EXCEPTION 'Live function changed: shop_owner_item_move'; END IF;
IF md5(pg_get_functiondef('public.shop_owner_medical(jsonb)'::regprocedure)) IS DISTINCT FROM '947c9c35e116af23de7c9624783b8a85' THEN RAISE EXCEPTION 'Live function changed: shop_owner_medical'; END IF;
IF md5(pg_get_functiondef('public.shop_owner_wh(jsonb)'::regprocedure)) IS DISTINCT FROM '130c1a3120fea68edea14719b5fb5ad4' THEN RAISE EXCEPTION 'Live function changed: shop_owner_wh'; END IF;
END $guard$;
CREATE OR REPLACE FUNCTION owner_data.shop_delivery_capture()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare code_v text; label_v text;
begin
 if old.status<>'BOUGHT' or new.status<>'CONFIRMED' then return new;end if;
 if exists(select 1 from owner_data.shop_payment m where m.id=new.pay_id and m.purpose='MEDICAL') then return new;end if;
 select code,label into code_v,label_v from public.hub_option where id=new.option_id;
 if upper(coalesce(code_v,new.custom_name,'')) in ('TOP UP','UBAT','DOCTOR','PINJAM') or coalesce(new.legacy,false) or exists(select 1 from owner_data.shop_wh_review_resolution z where z.request_id=new.id and z.mode in ('MEDICAL_NEW','MEDICAL_EXISTING','HISTORICAL','COMPANY')) then return new;end if;
 insert into owner_data.shop_delivery_ack(request_id,farm_code,kind,item,worker_name,detail,round,sent_qty,handed_at)
 values(new.id,new.farm_code,new.kind,coalesce(label_v,new.custom_name,'Item'),(select name from public.hub_worker where id=new.worker_id),new.detail,new.round,new.qty,coalesce(new.handed_at,now()))
 on conflict(request_id) do nothing;
 return new;
end $function$;

CREATE OR REPLACE FUNCTION public.shop_owner_buy(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_ids uuid[]; v_price numeric(10,2); v_n int; v_by text := owner_data.shop_payer(p->>'paid_by'); v_pay uuid; v_total numeric(12,2) := 0;
  r owner_data.shop_request; v_p numeric(10,2); v_label text; v_client uuid; v_date date; v_today date := (now() at time zone 'Asia/Kuala_Lumpur')::date;
  v_bottles uuid[] := '{}'; v_bp numeric(10,2); v_purpose text := coalesce(nullif(p->>'purpose',''), 'PURCHASE'); v_s numeric(10,2); v_fixed numeric;
begin
  perform owner_data.require_shop('shop_buy', p);
  perform pg_advisory_xact_lock(27112026,64);
  begin v_client := nullif(p->>'client_id','')::uuid; v_date := coalesce(nullif(p->>'date','')::date, v_today);
  exception when others then raise exception 'Bad request'; end;
  if v_client is not null and exists (select 1 from owner_data.shop_payment where client_id=v_client and voided_at is not null) then raise exception 'Operation was reset; refresh and start a new operation';end if;
  if v_client is not null and exists (select 1 from owner_data.shop_payment where client_id = v_client) then
    return jsonb_build_object('ok', true, 'repeat', true);
  end if;
  if v_date > v_today or v_date < v_today - 60 then raise exception 'Date must be within the last 60 days'; end if;
  if v_by is null then raise exception 'Pick who paid: TBF, LEX, LZF or Petty Cash'; end if;
  if v_purpose not in ('PURCHASE','MEDICAL') then raise exception 'Bad request'; end if;
  select array_agg(distinct (x)::uuid) into v_ids from jsonb_array_elements_text(coalesce(p->'ids','[]'::jsonb)) x;
  if coalesce(array_length(v_ids,1),0) = 0 then raise exception 'Tick at least one'; end if;
  -- a bottle is bought whole
  select array_agg(distinct r2.id) into v_ids from owner_data.shop_request r2
   where r2.id = any(v_ids) or (r2.bottle_id is not null and r2.status = 'REQUESTED'
         and r2.bottle_id in (select r3.bottle_id from owner_data.shop_request r3 where r3.id = any(v_ids)));
  v_price := round(nullif(p->>'price','')::numeric, 2);
  v_pay := owner_data.shop_pay_new(v_by, 0, v_purpose, null, v_date, p->>'ref', v_client);
  for r in select * from owner_data.shop_request where id = any(v_ids) order by created_at for update loop
    v_s := null;
    if r.status <> 'REQUESTED' then raise exception 'Some lines were already handled — reload'; end if;
    if exists (select 1 from public.hub_option o where o.id = r.option_id and o.code = 'TOP UP') then
      raise exception 'TOP UP is confirmed on the TOP UP page';
    end if;
    if v_purpose<>'MEDICAL' and exists(select 1 from public.hub_option o where o.id=r.option_id and o.code like 'UBAT:%') then raise exception 'Use medical expense flow';end if;
    if r.bottle_id is not null then
      v_bp := round(coalesce(nullif(p->'bottle_prices'->>(r.bottle_id::text),'')::numeric, v_price), 2);
      if v_bp is null or v_bp <= 0 or v_bp > 5000 then raise exception 'Enter the actual price of each bottle'; end if;
      v_p := round(v_bp / r.bottle_n, 2);
      if not (r.bottle_id = any(v_bottles)) then v_bottles := v_bottles || r.bottle_id; v_total := v_total + v_bp; end if;
    else
      v_p := round(coalesce(nullif(p->'prices'->>(r.id::text),'')::numeric, v_price), 2);
      if v_p is null or v_p <= 0 or v_p > 5000 then raise exception 'Enter the actual price'; end if;
      v_total := v_total + r.qty * v_p; v_bp := null;
      if r.kind = 'PERSONAL' then
        v_s := coalesce(owner_data.shop_reentry_sell(r.id),round(nullif(p->'sells'->>(r.id::text),'')::numeric, 2));
        v_fixed := owner_data.shop_fixed_sell_for(r.option_id);
        if v_fixed is not null then
          if v_s is not null and v_s <> v_fixed then raise exception 'Fixed selling price cannot change'; end if;
          v_s := v_fixed;
        elsif v_s is null and v_purpose='MEDICAL' and exists(select 1 from public.hub_option o where o.id=r.option_id and o.code in ('UBAT','DOCTOR')) then
          v_s := v_p;
        end if;
        if v_s is null or v_s <= 0 or v_s > 5000 then raise exception 'Enter the sell price (what the worker pays)'; end if;
      end if;
    end if;
    v_label := coalesce((select o.label from public.hub_option o where o.id = r.option_id), r.custom_name);
    update owner_data.shop_request
       set status = 'BOUGHT', bought_at = now(), bought_by = auth.uid(), buy_price = v_p, pay_id = v_pay, sell_price = v_s,
           buy = jsonb_build_object('price', v_p, 'paid_by', v_by, 'date', v_date,
                                    'default', (select sp.price from owner_data.shop_price sp where sp.option_id = r.option_id and sp.voided_at is null and sp.is_default limit 1))
                 || case when v_bp is not null then jsonb_build_object('bottle_price', v_bp) else '{}'::jsonb end
                 || jsonb_strip_nulls(jsonb_build_object('supplier',nullif(left(btrim(coalesce(p->>'supplier','')),100),''),'ref',nullif(left(btrim(coalesce(p->>'ref','')),80),'')))
     where id = r.id;
  end loop;
  update owner_data.shop_payment set amount = v_total,
         label = (select string_agg(distinct coalesce(o.label, q.custom_name), ', ') from owner_data.shop_request q left join public.hub_option o on o.id = q.option_id where q.pay_id = v_pay)
   where id = v_pay;
  return jsonb_build_object('ok', true, 'count', array_length(v_ids,1), 'pay_id', v_pay, 'amount', v_total);
end $function$;

CREATE OR REPLACE FUNCTION public.shop_owner_item_add(p jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_name text := upper(regexp_replace(trim(coalesce(p->>'label','')), '\s+', ' ', 'g')); v_id uuid;
  v_kind text := coalesce(nullif(p->>'kind',''), 'PERSONAL'); v_list text;
begin
  perform owner_data.require_owner_shop('shop_item_add', p);
  if v_kind not in ('PERSONAL','SHARED','FARM') then raise exception 'Bad request'; end if;
  v_list := owner_data.shop_list(v_kind);
  if v_name = '' or length(v_name) > 30 then raise exception 'Name 1 to 30 letters'; end if;
  if p->>'group'='UBAT' then
    if v_kind<>'PERSONAL' or v_name in ('UBAT','DOCTOR') or v_name like 'UBAT:%' then raise exception 'Enter the actual medicine name';end if;
    perform pg_advisory_xact_lock(27112026,64);
    if not exists(select 1 from public.hub_option o join owner_data.shop_item_flag f on f.option_id=o.id and f.mgr_only where o.list_code='PERSONAL_ITEM' and o.code='UBAT' and o.shown) then raise exception 'UBAT parent unavailable';end if;
    select id into v_id from public.hub_option where list_code='PERSONAL_ITEM' and code like 'UBAT:%' and upper(label)=v_name order by shown desc,created_at limit 1;
    if v_id is null then
      insert into public.hub_option(list_code,code,label,sort,shown) values('PERSONAL_ITEM','UBAT:'||gen_random_uuid()::text,v_name,(select coalesce(max(sort),0)+1 from public.hub_option where list_code='PERSONAL_ITEM'),true) returning id into v_id;
    else update public.hub_option set shown=true where id=v_id;end if;
    insert into owner_data.shop_item_flag(option_id,mgr_only,updated_by) values(v_id,true,auth.uid()) on conflict(option_id) do update set mgr_only=true,updated_at=now(),updated_by=excluded.updated_by;
    return v_id;
  end if;
  if p ? 'group' or v_name like 'UBAT:%' then raise exception 'Bad request';end if;
  select id into v_id from public.hub_option where list_code = v_list and code = v_name;
  if v_id is null then
    insert into public.hub_option (list_code, code, label, sort, shown)
    values (v_list, v_name, v_name, (select coalesce(max(sort),0)+1 from public.hub_option where list_code = v_list), true)
    returning id into v_id;
  else
    update public.hub_option set shown = true where id = v_id;
  end if;
  return v_id;
end $function$;

CREATE OR REPLACE FUNCTION public.shop_owner_item_flag(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_id uuid;
begin
  perform owner_data.require_shop('shop_item_flag', p);
  select o.id into v_id from public.hub_option o where o.id = (p->>'item_id')::uuid and o.list_code in ('PERSONAL_ITEM','SHARED_ITEM','FARM_ITEM');
  if v_id is null then raise exception 'Unknown item'; end if;
  if exists(select 1 from public.hub_option where id=v_id and code like 'UBAT:%') and not coalesce((p->>'mgr_only')::boolean,false) then raise exception 'Medicine is management only';end if;
  insert into owner_data.shop_item_flag (option_id, mgr_only, updated_by) values (v_id, coalesce((p->>'mgr_only')::boolean, false), auth.uid())
  on conflict (option_id) do update set mgr_only = excluded.mgr_only, updated_at = now(), updated_by = excluded.updated_by;
  return jsonb_build_object('ok', true);
end $function$;

CREATE OR REPLACE FUNCTION public.shop_owner_item_move(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare o public.hub_option; v_to text;
begin
  perform owner_data.require_shop('shop_item_move', p);
  if coalesce(p->>'kind','') not in ('PERSONAL','SHARED','FARM') then raise exception 'Bad request'; end if;
  v_to := owner_data.shop_list(p->>'kind');
  select * into o from public.hub_option where id = (p->>'item_id')::uuid and list_code in ('PERSONAL_ITEM','SHARED_ITEM','FARM_ITEM');
  if o.id is null then raise exception 'Unknown item'; end if;
  if o.list_code = v_to then return jsonb_build_object('ok', true); end if;
  if o.code like 'UBAT:%' then raise exception 'Medicine belongs to UBAT';end if;
  if exists (select 1 from owner_data.shop_request where option_id = o.id and status in ('REQUESTED','BOUGHT')) then
    raise exception 'Hand over or take away its open lines first';
  end if;
  if exists (select 1 from public.hub_option where list_code = v_to and code = o.code) then raise exception 'That list already has %', o.code; end if;
  update public.hub_option set list_code = v_to, sort = (select coalesce(max(sort),0)+1 from public.hub_option where list_code = v_to) where id = o.id;
  return jsonb_build_object('ok', true);
end $function$;

CREATE OR REPLACE FUNCTION public.shop_owner_medical(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_today date := (now() at time zone 'Asia/Kuala_Lumpur')::date; v_farm text := p->>'farm'; v_wid uuid; v_date date;
  v_amt numeric(10,2); v_mode text := p->>'mode'; o public.hub_option; v_name text; v_id uuid; v_op uuid:=nullif(p->>'op_id','')::uuid; v_old owner_data.shop_wh_op; v_result jsonb; v_buy jsonb; v_payload jsonb:=p||jsonb_build_object('action','MEDICAL_EXPENSE');
begin
  perform owner_data.require_shop('shop_medical', p);
  perform pg_advisory_xact_lock(27112026,64);
  if v_op is not null then
    select * into v_old from owner_data.shop_wh_op where id=v_op;
    if found then
      if v_old.actor is distinct from auth.uid() or v_old.payload is distinct from v_payload then raise exception 'Operation ID already used with different parameters';end if;
      if v_old.revoked_at is not null or exists(select 1 from owner_data.shop_payment where id=(v_old.result->>'pay_id')::uuid and voided_at is not null) then raise exception 'Operation was reset; refresh and start a new operation';end if;
      return v_old.result;
    end if;
  end if;
  if coalesce(v_farm,'') not in ('AD 1','AD 2','AD 3') then raise exception 'Pick a farm'; end if;
  if coalesce(v_mode,'') not in ('DEDUCT','COMPANY') then raise exception 'Bad request'; end if;
  begin v_wid := (p->>'worker_id')::uuid; v_date := coalesce(nullif(p->>'date','')::date, v_today); v_amt := round((p->>'amount')::numeric, 2);
  exception when others then raise exception 'Bad request'; end;
  if v_date > v_today or v_date < v_today - 60 then raise exception 'Date must be within the last 60 days'; end if;
  if v_amt is null or v_amt <= 0 or v_amt > 5000 then raise exception 'Enter the amount'; end if;
  select w.name into v_name from public.hub_worker w where w.id = v_wid and w.voided_at is null;
  if v_name is null or owner_data.shop_worker_farm(v_wid) is distinct from v_farm then raise exception 'Worker is not on %', v_farm; end if;
  select * into o from public.hub_option where id = (p->>'item_id')::uuid and list_code = 'PERSONAL_ITEM' and shown;
  if o.id is null or not exists (select 1 from owner_data.shop_item_flag f where f.option_id = o.id and f.mgr_only) then raise exception 'Unknown item'; end if;

  if v_mode = 'DEDUCT' then
    insert into owner_data.shop_request (client_id, device_id, made_by, farm_code, worker_id, option_id, qty, kind)
    values (gen_random_uuid(), null, auth.uid(), v_farm, v_wid, o.id, 1, 'PERSONAL') returning id into v_id;
  else
    insert into owner_data.shop_request (client_id, device_id, made_by, farm_code, custom_name, qty, kind)
    values (gen_random_uuid(), null, auth.uid(), v_farm, left(o.label || ' · ' || v_name, 40), 1, 'FARM') returning id into v_id;
  end if;
  if o.code like 'UBAT:%' then
    update owner_data.shop_request set detail='UBAT · '||o.label||case when v_mode='COMPANY' then ' · '||v_name else '' end where id=v_id;
  end if;
  v_buy:=public.shop_owner_buy(jsonb_build_object('ids', jsonb_build_array(v_id), 'price', v_amt, 'paid_by', p->>'paid_by',
                                                   'date', v_date, 'purpose', 'MEDICAL','sells',jsonb_build_object(v_id::text,v_amt)));
  if not coalesce((v_buy->>'ok')::boolean,false) or nullif(v_buy->>'pay_id','') is null then raise exception 'Medical payment not confirmed';end if;
  v_result:=public.shop_owner_hand(jsonb_build_object('lines', jsonb_build_array(jsonb_build_object('id', v_id, 'sell', v_amt)), 'date', v_date,'deduction_authorised',p->'deduction_authorised'));
  if not coalesce((v_result->>'ok')::boolean,false) then raise exception 'Medical expense not confirmed';end if;
  v_result:=v_result||jsonb_build_object('request_id',v_id,'pay_id',v_buy->>'pay_id','op_id',v_op);
  if v_op is not null then insert into owner_data.shop_wh_op(id,actor,payload,result) values(v_op,auth.uid(),v_payload,v_result);end if;
  return v_result;
end $function$;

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
   if v_req is not null then
    if v_req=any(v_seen) then raise exception 'Duplicate request in same receipt';end if;v_seen:=v_seen||v_req;
    select * into r from owner_data.shop_request where id=v_req for update;
    if r.id is null or r.option_id is distinct from v_item or r.status<>'REQUESTED' or r.bottle_id is not null or v_qty>r.qty or owner_data.shop_wh_review(r) is not null or not owner_data.shop_wh_spec_complete(v_item,r.detail) then raise exception 'Direct request changed or specification incomplete';end if;
    if exists(select 1 from owner_data.shop_wh_policy x where x.option_id=v_item and x.stock_managed) and owner_data.shop_photo_count(r.id)=0 then raise exception 'Use stock receipt for stock-managed items';end if;
    v_quick:=public.shop_owner_wh(jsonb_build_object('action','ORDER','op_id',gen_random_uuid(),'request_id',v_req,'qty',v_qty,'supplier',v_label,'date',v_date,'ref',v_reason));
    v_received:=public.shop_owner_wh(jsonb_build_object('action','RECEIVE','op_id',gen_random_uuid(),'order_id',v_quick->>'order_id','qty',v_qty,'unit_cost',v_cost,'sell',v_row->>'sell','date',v_date));
   else
    if not owner_data.shop_wh_spec_complete(v_item,v_row->>'stock_spec') then raise exception 'Exact stock size required';end if;
    v_quick:=public.shop_owner_wh(jsonb_build_object('action','QUICK_STOCK','op_id',gen_random_uuid(),'item_id',v_item,'qty',v_qty,'unit_cost',v_cost,'stock_spec',v_row->>'stock_spec','supplier',v_label,'date',v_date,'ref',v_reason,'received_verified',true,'payment_status','UNPAID','opening_zero',coalesce((v_row->>'opening_zero')::boolean,false)));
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
   v_total:=v_total+v_qty*v_cost;
  end loop;
  if v_flag then
   for v_row in select jsonb_build_object('spec',min(q.value->>'spec'),'qty',sum((q.value->>'qty')::int),'allocations',jsonb_agg(q.value-'spec'-'bottle_id')) from jsonb_array_elements(v_rows) q group by owner_data.shop_wh_spec(q.value->>'spec') loop
    v_quick:=public.shop_owner_wh(jsonb_build_object('action','QUICK_STOCK','standard_purchase',true,'op_id',gen_random_uuid(),'item_id',v_item,'qty',(v_row->>'qty')::int,'unit_cost',v_cost,'stock_spec',v_row->>'spec','date',v_date,'payer',p->>'payer','received_verified',true,'allocations',v_row->'allocations'));
    if (v_quick->>'reserved_qty')::int is distinct from (v_row->>'qty')::int then raise exception 'Purchase allocation mismatch';end if;
   end loop;
  else
   -- Keep normal purchase validation active.
   perform set_config('owner_data.wh_internal','0',true);
   v_quick:=public.shop_owner_buy(jsonb_build_object('ids',to_jsonb(v_seen),'price',v_cost,'sells',coalesce((select jsonb_object_agg(q.value->>'request_id',q.value->'sell') from jsonb_array_elements(v_rows) q where q.value->>'sell' is not null),'{}'::jsonb),'bottle_prices',coalesce((select jsonb_object_agg(q.value->>'bottle_id',v_cost) from jsonb_array_elements(v_rows) q where q.value->>'bottle_id' is not null),'{}'::jsonb),'paid_by',p->>'payer','date',v_date,'client_id',v_op));
   if (v_quick->>'count')::int is distinct from cardinality(v_seen) then raise exception 'Purchase count mismatch';end if;
  end if;
  v_result:=jsonb_build_object('count',cardinality(v_seen),'physical_qty',(select sum((q.value->>'qty')::int) from jsonb_array_elements(v_rows) q),'amount',v_total);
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
   perform public.shop_owner_wh(jsonb_build_object('action','OPENING','op_id',gen_random_uuid(),'item_id',v_item,'qty',0,'date',v_date,'reason','Manager verified zero opening stock before actual purchase'));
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
  v_quick:=public.shop_owner_wh(jsonb_build_object('action','ORDER','op_id',gen_random_uuid(),'item_id',v_item,'qty',v_qty,'supplier',v_label,'date',v_date,'ref',v_reason,'stock_spec',v_spec));
  v_received:=public.shop_owner_wh(jsonb_build_object('action','RECEIVE','op_id',gen_random_uuid(),'order_id',v_quick->>'order_id','qty',v_qty,'unit_cost',v_cost,'date',v_date));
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
   if exists(select 1 from public.hub_option where id=v_item and (code like 'UBAT:%' or code in ('TOP UP','WHISKEY'))) then raise exception 'Use existing special-item flow';end if;
   if exists(select 1 from owner_data.shop_wh_order where request_id=r.id and received_qty+cancelled_qty<qty) then raise exception 'Already ordered';end if;
   if v_qty>r.qty then raise exception 'Order the shortage only; extra stock is separate replenishment';end if;
   v_req:=owner_data.shop_wh_split(r.id,v_qty);
   v_label:=coalesce((select label from public.hub_option where id=v_item),r.custom_name);
  else
   select label into v_label from public.hub_option where id=v_item and shown;
   if v_label is null then raise exception 'Unknown item';end if;
  end if;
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
   select coalesce(sum(qty),0) into v_reserved from owner_data.shop_wh_alloc where batch_id=b.id and status='READY';
   if -v_qty>b.on_hand-v_reserved then raise exception 'Adjustment conflicts with reserved stock';end if;
   update owner_data.shop_wh_batch set on_hand=on_hand+v_qty where id=b.id;v_batch:=b.id;
  else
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
COMMIT;
