-- v142 C01 candidate only. Ordinary delivered FARM/PERSONAL; actual receipt evidence preserved.
BEGIN;
DO $guard$ BEGIN
IF md5(pg_get_functiondef('owner_data.shop_edit_delivery(jsonb)'::regprocedure)) IS DISTINCT FROM 'd2f3aaecb833db365a13b7f6c124c6a3' THEN RAISE EXCEPTION 'Baseline function changed: shop_edit_delivery'; END IF;
IF md5(pg_get_functiondef('owner_data.shop_edit_delivery_state(uuid)'::regprocedure)) IS DISTINCT FROM 'b10cd38c731a7daa856e034e22b6b46b' THEN RAISE EXCEPTION 'Baseline function changed: shop_edit_delivery_state'; END IF;
IF md5(pg_get_functiondef('owner_data.shop_edit_history_summary(text,jsonb)'::regprocedure)) IS DISTINCT FROM 'bafce583d6550c9c475009e1e965b5ac' THEN RAISE EXCEPTION 'Baseline function changed: shop_edit_history_summary'; END IF;
END $guard$;

CREATE OR REPLACE FUNCTION owner_data.shop_edit_shared_delivery_state(p_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' AS $function$
DECLARE r owner_data.shop_request; sh owner_data.shop_share; sf public.salary_food; reqs jsonb; acks jsonb; closes jsonb; live uuid[]; stored uuid[]; raw jsonb; m text; n int; total_v numeric; protected_v boolean; earliest date; ids uuid[];
BEGIN
 SELECT * INTO r FROM owner_data.shop_request WHERE id=p_id;
 SELECT * INTO sh FROM owner_data.shop_share WHERE id=r.share_id AND voided_at IS NULL;
 SELECT * INTO sf FROM public.salary_food WHERE id=sh.food_id AND voided_at IS NULL;
 IF r.id IS NULL OR r.kind NOT IN ('SHARED','FOOD') OR r.status<>'CONFIRMED' OR sh.id IS NULL OR sf.id IS NULL OR r.legacy THEN RAISE EXCEPTION 'Original shared expense not verified';END IF;
 m:=sf.month;
 IF m<'2026-11' OR m IS DISTINCT FROM to_char(sh.buy_date,'YYYY-MM') OR sf.data->>'date' IS DISTINCT FROM sh.buy_date::text OR public.salary_month_locked(m) OR EXISTS(SELECT 1 FROM public.salary_payslip WHERE month=m AND voided_at IS NULL) THEN RAISE EXCEPTION 'Original shared expense month is protected';END IF;
 SELECT array_agg(q.id ORDER BY q.id),count(*),sum(round(q.qty*q.buy_price,2)),max(nullif(q.buy->>'date','')::date),jsonb_agg(to_jsonb(q) ORDER BY q.id) INTO ids,n,total_v,earliest,reqs FROM owner_data.shop_request q WHERE q.share_id=sh.id;
 IF n<1 OR total_v IS DISTINCT FROM sh.amount OR (sf.data->>'total')::numeric IS DISTINCT FROM sh.amount OR (sf.data->>'unitPrice')::numeric IS DISTINCT FROM sh.amount OR (sf.data->>'qty')::numeric IS DISTINCT FROM 1::numeric OR (SELECT count(*) FROM owner_data.shop_share x WHERE x.food_id=sf.id AND x.voided_at IS NULL)<>1 OR EXISTS(SELECT 1 FROM owner_data.shop_request q WHERE q.id=ANY(ids) AND (q.kind IS DISTINCT FROM r.kind OR q.status<>'CONFIRMED' OR q.farm_code IS DISTINCT FROM sh.farm_code OR q.legacy OR q.bottle_id IS NOT NULL OR q.buy_price IS NULL OR q.handed_at IS NULL OR q.entry_id IS NOT NULL OR q.cost_id IS NOT NULL OR NOT owner_data.shop_delivery_valid(q.id) OR EXISTS(SELECT 1 FROM owner_data.shop_wh_reversal z WHERE z.request_id=q.id))) THEN RAISE EXCEPTION 'Original shared expense links need reconciliation';END IF;
 IF r.kind='SHARED' AND n<>1 THEN RAISE EXCEPTION 'Shared expense has multiple original requests';END IF;
 IF jsonb_typeof(sf.data->'workerIds') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Original shared roster unavailable';END IF;
 SELECT coalesce(array_agg(DISTINCT value::uuid ORDER BY value::uuid),'{}') INTO stored FROM jsonb_array_elements_text(sf.data->'workerIds') value;
 IF sh.worker_ids IS NULL OR NOT (stored @> sh.worker_ids AND sh.worker_ids @> stored) THEN RAISE EXCEPTION 'Original shared roster differs between records';END IF;
 live:=owner_data.shop_month_food_ids(m,sf.data);
 SELECT coalesce(jsonb_agg(to_jsonb(a) ORDER BY a.request_id),'[]') INTO acks FROM owner_data.shop_delivery_ack a WHERE a.request_id=ANY(ids);
 SELECT coalesce(jsonb_agg(to_jsonb(c) ORDER BY c.request_id),'[]') INTO closes FROM owner_data.shop_request_close c WHERE c.request_id=ANY(ids);
 protected_v:=jsonb_array_length(acks)<>n OR EXISTS(SELECT 1 FROM owner_data.shop_delivery_ack a JOIN owner_data.shop_request q ON q.id=a.request_id WHERE a.request_id=ANY(ids) AND (a.sent_qty IS DISTINCT FROM q.qty OR a.received_qty IS DISTINCT FROM 0 OR a.last_received_at IS NOT NULL OR nullif(btrim(a.last_note),'') IS NOT NULL)) OR EXISTS(SELECT 1 FROM owner_data.shop_delivery_event e WHERE e.request_id=ANY(ids)) OR EXISTS(SELECT 1 FROM owner_data.shop_request_close c JOIN owner_data.shop_request q ON q.id=c.request_id WHERE c.request_id=ANY(ids) AND c.handed_at IS DISTINCT FROM q.handed_at);
 raw:=jsonb_build_object('request',to_jsonb(r),'share',to_jsonb(sh),'salary_food',to_jsonb(sf),'requests',reqs,'acks',acks,'closes',closes,'live_roster',to_jsonb(live),'protected',protected_v);
 RETURN jsonb_build_object('token',md5(raw::text),'snapshot',raw,'shared_group',true,'item',sh.item,'farm',sh.farm_code,'kind',r.kind,'qty',r.qty,'date',sh.buy_date,'month',m,'workers','[]'::jsonb,'recipients','[]'::jsonb,'unit_price',r.buy_price,'amount',sh.amount,'line_count',n,'member_count',cardinality(stored),'live_member_count',cardinality(live),'roster_changed',NOT(stored @> live AND live @> stored),'min_date',earliest,'delivery_details_editable',NOT protected_v,'can_reduce',false);
END; $function$;
CREATE OR REPLACE FUNCTION owner_data.shop_edit_shared_delivery(p jsonb)
RETURNS jsonb LANGUAGE plpgsql SET search_path TO '' AS $function$
DECLARE rid uuid:=(p->>'delivery_id')::uuid; sh owner_data.shop_share; sf public.salary_food; r owner_data.shop_request; s jsonb; z jsonb; d date; m text; live uuid[]; old_ids uuid[]; all_ids uuid[]; ids uuid[]; today date:=(now() AT TIME ZONE 'Asia/Kuala_Lumpur')::date;
BEGIN
 IF auth.uid() IS NULL OR NOT public.shop_is_manager() OR NOT coalesce((p->>'verified')::boolean,false) THEN RAISE EXCEPTION 'Verify actual shared expense correction';END IF;
 SELECT * INTO r FROM owner_data.shop_request WHERE id=rid;
 SELECT * INTO sh FROM owner_data.shop_share WHERE id=r.share_id FOR UPDATE;
 SELECT * INTO sf FROM public.salary_food WHERE id=sh.food_id FOR UPDATE;
 SELECT array_agg(id ORDER BY id) INTO ids FROM owner_data.shop_request WHERE share_id=sh.id;
 PERFORM 1 FROM owner_data.shop_request WHERE id=ANY(ids) ORDER BY id FOR UPDATE;
 PERFORM 1 FROM owner_data.shop_delivery_ack WHERE request_id=ANY(ids) ORDER BY request_id FOR UPDATE;
 PERFORM 1 FROM owner_data.shop_request_close WHERE request_id=ANY(ids) ORDER BY request_id FOR UPDATE;
 s:=owner_data.shop_edit_shared_delivery_state(rid);
 IF p->>'expected_token' IS DISTINCT FROM s->>'token' THEN RAISE EXCEPTION 'Shared expense changed — reopen edit';END IF;
 d:=nullif(p->>'date','')::date;m:=s->>'month';
 IF d IS NULL OR d>today OR to_char(d,'YYYY-MM')<>m OR (extract(day from d)<=15) IS DISTINCT FROM (extract(day from sh.buy_date)<=15) OR (s->>'min_date' IS NOT NULL AND d<(s->>'min_date')::date) THEN RAISE EXCEPTION 'Date must remain in the original open half-month and follow purchase';END IF;
 IF d IS DISTINCT FROM sh.buy_date AND NOT coalesce((s->>'delivery_details_editable')::boolean,false) THEN RAISE EXCEPTION 'Actual receipt evidence protected';END IF;
 IF (p->>'qty')::numeric IS DISTINCT FROM r.qty THEN RAISE EXCEPTION 'Edit original purchase quantity separately';END IF;
 live:=owner_data.shop_month_food_ids(m,sf.data||jsonb_build_object('date',d));
 old_ids:=sh.worker_ids;
 IF cardinality(live)=0 THEN RAISE EXCEPTION 'No eligible attendance for shared expense';END IF;
 IF NOT(old_ids @> live AND live @> old_ids) AND NOT coalesce((p->>'deduction_authorised')::boolean,false) THEN RAISE EXCEPTION 'Verify revised actual-attendance allocation';END IF;
 SELECT coalesce(array_agg(w.id ORDER BY w.id),'{}') INTO all_ids FROM public.hub_worker w WHERE w.voided_at IS NULL AND NOT(w.id=ANY(live));
 UPDATE owner_data.shop_share SET buy_date=d,worker_ids=live WHERE id=sh.id;
 UPDATE public.salary_food SET data=data||jsonb_build_object('date',d,'workerIds',to_jsonb(live),'addIds',to_jsonb(live),'removeIds',to_jsonb(all_ids),'autoSel',false),updated_by=auth.uid() WHERE id=sf.id;
 IF d IS DISTINCT FROM sh.buy_date THEN
  UPDATE owner_data.shop_request SET handed_at=(d+(handed_at AT TIME ZONE 'Asia/Kuala_Lumpur')::time) AT TIME ZONE 'Asia/Kuala_Lumpur' WHERE id=ANY(ids);
  UPDATE owner_data.shop_delivery_ack a SET handed_at=q.handed_at FROM owner_data.shop_request q WHERE a.request_id=q.id AND q.id=ANY(ids);
  UPDATE owner_data.shop_request_close c SET handed_at=q.handed_at FROM owner_data.shop_request q WHERE c.request_id=q.id AND q.id=ANY(ids);
 END IF;
 z:=owner_data.shop_edit_shared_delivery_state(rid);
 RETURN jsonb_build_object('delivery_id',rid,'before',s->'snapshot','after',z->'snapshot','remaining_ready',0);
END; $function$;

CREATE OR REPLACE FUNCTION owner_data.shop_edit_delivery(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE rid uuid:=(p->>'delivery_id')::uuid; r owner_data.shop_request; e owner_data.shop_entry; fc owner_data.farm_cost; sp public.salary_personal; a owner_data.shop_wh_alloc; b owner_data.shop_wh_batch; s jsonb; z jsonb; q int; diff int; d date; m text; wid uuid; recipients uuid[]; x uuid; ts timestamptz; new_id uuid; root_id_v uuid; desc_v text; worker_name_v text; old_worker uuid; v_sell numeric; today date:=(now() at time zone 'Asia/Kuala_Lumpur')::date;
BEGIN
 IF auth.uid() IS NULL OR NOT public.shop_is_manager() OR NOT coalesce((p->>'verified')::boolean,false) THEN RAISE EXCEPTION 'Verify actual delivery correction';END IF;
 SELECT * INTO r FROM owner_data.shop_request WHERE id=rid;
 IF r.kind IN ('SHARED','FOOD') THEN RETURN owner_data.shop_edit_shared_delivery(p);END IF;
 SELECT * INTO r FROM owner_data.shop_request WHERE id=rid FOR UPDATE;
 PERFORM 1 FROM owner_data.shop_delivery_ack WHERE request_id=rid FOR UPDATE;
 PERFORM 1 FROM owner_data.shop_request_close WHERE request_id=rid FOR UPDATE;
 SELECT * INTO e FROM owner_data.shop_entry WHERE id=r.entry_id FOR UPDATE;
 SELECT * INTO fc FROM owner_data.farm_cost WHERE id=r.cost_id FOR UPDATE;
 SELECT * INTO sp FROM public.salary_personal WHERE id=e.personal_id FOR UPDATE;
 SELECT * INTO a FROM owner_data.shop_wh_alloc WHERE request_id=rid FOR UPDATE;
 SELECT * INTO b FROM owner_data.shop_wh_batch WHERE id=a.batch_id FOR UPDATE;
 s:=owner_data.shop_edit_delivery_state(rid);
 IF p->>'expected_token' IS DISTINCT FROM s->>'token' THEN RAISE EXCEPTION 'Delivery changed — reopen edit';END IF;
 q:=(p->>'qty')::int;d:=(p->>'date')::date;m:=s->>'month';wid:=nullif(p->>'worker_id','')::uuid;old_worker:=r.worker_id;
 v_sell:=CASE WHEN p ? 'unit_sell' THEN nullif(p->>'unit_sell','')::numeric ELSE r.sell_price END;
 IF r.kind='PERSONAL' AND (v_sell IS NULL OR v_sell<=0 OR v_sell>5000 OR v_sell<>round(v_sell,2) OR (v_sell IS DISTINCT FROM r.sell_price AND NOT coalesce((s->>'sell_editable')::boolean,false))) THEN RAISE EXCEPTION 'Verify actual agreed worker selling price; fixed prices are protected';END IF;
 IF q IS NULL OR q<1 OR q>r.qty OR (q<r.qty AND NOT(s->>'can_reduce')::boolean) OR d IS NULL OR d>today OR to_char(d,'YYYY-MM')<>m OR d<coalesce(nullif(r.buy->>'date','')::date,'1900-01-01'::date) OR (b.id IS NOT NULL AND d<b.received_on) THEN RAISE EXCEPTION 'Quantity or delivery date requires separate reconciliation';END IF;
 IF jsonb_typeof(p->'recipients') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Invalid recipients';END IF;
 SELECT coalesce(array_agg(v::uuid),'{}'::uuid[]) INTO recipients FROM jsonb_array_elements_text(p->'recipients') v;
 IF NOT coalesce((s->>'delivery_details_editable')::boolean,false) AND (q IS DISTINCT FROM r.qty OR d IS DISTINCT FROM (s->>'date')::date OR wid IS DISTINCT FROM r.worker_id OR recipients IS DISTINCT FROM coalesce(r.farm_recipient_ids,'{}'::uuid[])) THEN RAISE EXCEPTION 'Actual receipt evidence protected; only eligible worker fee can be corrected';END IF;
 IF r.kind='PERSONAL' THEN
  IF wid IS NULL OR cardinality(recipients)<>0 OR (q<r.qty AND wid IS DISTINCT FROM old_worker) OR ((q<>r.qty OR wid IS DISTINCT FROM old_worker OR v_sell IS DISTINCT FROM r.sell_price) AND NOT coalesce((p->>'deduction_authorised')::boolean,false)) THEN RAISE EXCEPTION 'Confirm correct worker and authorised revised deduction; split recipient changes separately';END IF;
 ELSE
  IF wid IS NOT NULL OR cardinality(recipients)>q THEN RAISE EXCEPTION 'Check farm recipients against quantity';END IF;
 END IF;
 FOREACH x IN ARRAY (CASE WHEN r.kind='PERSONAL' THEN ARRAY[wid] ELSE recipients END) LOOP
  IF NOT EXISTS(SELECT 1 FROM public.hub_worker w WHERE w.id=x AND w.voided_at IS NULL AND (w.join_date IS NULL OR w.join_date<=d) AND (w.stop_date IS NULL OR w.stop_date>=d) AND (SELECT f.code FROM public.hub_worker_farm wf LEFT JOIN public.hub_farm f ON f.id=wf.farm_id WHERE wf.worker_id=w.id AND wf.voided_at IS NULL AND wf.effective_from<=m ORDER BY wf.effective_from DESC,wf.created_at DESC LIMIT 1)=r.farm_code) THEN RAISE EXCEPTION 'Recipient not assigned to this farm on delivery date';END IF;
 END LOOP;
 diff:=r.qty-q;
 IF diff>0 THEN
  IF b.on_hand+diff>b.original_qty THEN RAISE EXCEPTION 'Stock balance inconsistent';END IF;
  SELECT root_id INTO root_id_v FROM owner_data.shop_wh_part WHERE request_id=rid;
  root_id_v:=coalesce(root_id_v,rid);
  INSERT INTO owner_data.shop_wh_root(request_id,original_qty) VALUES(root_id_v,r.qty) ON CONFLICT DO NOTHING;
  INSERT INTO owner_data.shop_wh_part(request_id,root_id) VALUES(rid,root_id_v) ON CONFLICT DO NOTHING;
  INSERT INTO owner_data.shop_request(client_id,device_id,farm_code,worker_id,option_id,custom_name,qty,est_price,status,created_at,note,kind,made_by,trip,detail,ask_date,buy,bought_at,bought_by,buy_price,sell_price,wh_fixed_sell,farm_recipient_ids)
  VALUES(gen_random_uuid(),r.device_id,r.farm_code,r.worker_id,r.option_id,r.custom_name,diff,r.est_price,'BOUGHT',r.created_at,r.note,r.kind,r.made_by,r.trip,r.detail,owner_data.shop_ask(r),r.buy,r.bought_at,r.bought_by,r.buy_price,r.sell_price,r.wh_fixed_sell,'{}'::uuid[]) RETURNING id INTO new_id;
  INSERT INTO owner_data.shop_wh_part(request_id,root_id) VALUES(new_id,root_id_v);
  INSERT INTO owner_data.shop_wh_alloc(request_id,batch_id,qty,status,fixed_sell) VALUES(new_id,b.id,diff,'READY',a.fixed_sell);
  UPDATE owner_data.shop_wh_alloc SET qty=q WHERE request_id=rid;
  UPDATE owner_data.shop_wh_batch SET on_hand=on_hand+diff WHERE id=b.id;
 END IF;
 ts:=CASE WHEN d IS DISTINCT FROM (s->>'date')::date THEN (d+(r.handed_at AT TIME ZONE 'Asia/Kuala_Lumpur')::time) AT TIME ZONE 'Asia/Kuala_Lumpur' ELSE r.handed_at END;
 IF r.kind='PERSONAL' THEN
  SELECT coalesce(o.label,r.custom_name,e.item) INTO desc_v FROM public.hub_option o WHERE o.id=r.option_id;
  desc_v:=CASE WHEN q=r.qty THEN coalesce(sp.data->>'description',e.item) ELSE coalesce(desc_v,e.item)||CASE WHEN q>1 THEN ' × '||q ELSE '' END END;
  UPDATE public.salary_personal SET worker_id=wid,data=data||jsonb_build_object('date',d,'description',desc_v,'amount',q*v_sell),updated_by=auth.uid() WHERE id=sp.id;
  UPDATE owner_data.shop_entry SET worker_id=wid,buy_date=d,qty=q,unit_price=v_sell,amount=q*v_sell WHERE id=e.id;
  SELECT name INTO worker_name_v FROM public.hub_worker WHERE id=wid;
 ELSE
  UPDATE owner_data.farm_cost SET qty=q,amount=q*r.buy_price,buy_date=d WHERE id=fc.id;
  worker_name_v:=owner_data.shop_farm_recipient_names(recipients);
 END IF;
 UPDATE owner_data.shop_request SET qty=q,sell_price=CASE WHEN kind='PERSONAL' THEN v_sell ELSE sell_price END,worker_id=CASE WHEN kind='PERSONAL' THEN wid ELSE worker_id END,farm_recipient_ids=recipients,handed_at=ts WHERE id=rid;
 IF coalesce((s->>'delivery_details_editable')::boolean,false) THEN
  UPDATE owner_data.shop_delivery_ack SET sent_qty=q,worker_name=worker_name_v,handed_at=ts WHERE request_id=rid;
  UPDATE owner_data.shop_request_close SET handed_at=ts WHERE request_id=rid;
 END IF;
 z:=owner_data.shop_edit_delivery_state(rid);
 RETURN jsonb_build_object('delivery_id',rid,'before',s->'snapshot','after',z->'snapshot','remaining_ready',diff,'remaining_request_id',new_id);
END; $function$;

CREATE OR REPLACE FUNCTION owner_data.shop_edit_delivery_state(p_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
DECLARE r owner_data.shop_request; e owner_data.shop_entry; fc owner_data.farm_cost; sp public.salary_personal; ack owner_data.shop_delivery_ack; a owner_data.shop_wh_alloc; b owner_data.shop_wh_batch; d date; m text; raw jsonb; roster jsonb; v_item text; v_split boolean; v_sell_editable boolean; close_row owner_data.shop_request_close; v_ack_protected boolean;
BEGIN
 SELECT * INTO r FROM owner_data.shop_request WHERE id=p_id;
 IF r.kind IN ('SHARED','FOOD') THEN RETURN owner_data.shop_edit_shared_delivery_state(p_id);END IF;
 SELECT * INTO e FROM owner_data.shop_entry WHERE id=r.entry_id AND voided_at IS NULL;
 SELECT * INTO fc FROM owner_data.farm_cost WHERE id=r.cost_id AND voided_at IS NULL;
 SELECT * INTO sp FROM public.salary_personal WHERE id=e.personal_id AND voided_at IS NULL;
 SELECT * INTO ack FROM owner_data.shop_delivery_ack WHERE request_id=r.id;
 SELECT * INTO close_row FROM owner_data.shop_request_close WHERE request_id=r.id;
 SELECT * INTO a FROM owner_data.shop_wh_alloc WHERE request_id=r.id;
 SELECT * INTO b FROM owner_data.shop_wh_batch WHERE id=a.batch_id;
 IF r.id IS NULL OR r.status<>'CONFIRMED' OR r.kind NOT IN ('FARM','PERSONAL') OR r.legacy OR r.bottle_id IS NOT NULL OR r.worker_paid OR r.handed_at IS NULL OR r.share_id IS NOT NULL OR r.wh_receipt_parent IS NOT NULL OR owner_data.shop_reentry_entry(r.id) IS NOT NULL OR NOT owner_data.shop_delivery_valid(r.id) OR EXISTS(SELECT 1 FROM owner_data.shop_wh_reversal WHERE request_id=r.id) OR EXISTS(SELECT 1 FROM owner_data.shop_wh_phone WHERE request_id=r.id) OR EXISTS(SELECT 1 FROM owner_data.shop_wh_review_resolution WHERE request_id=r.id) OR EXISTS(SELECT 1 FROM owner_data.shop_wh_receipt WHERE request_id=r.id) OR ack.request_id IS NULL OR ack.sent_qty<>r.qty OR ack.received_qty<0 OR ack.received_qty>ack.sent_qty OR (close_row.request_id IS NOT NULL AND close_row.handed_at IS DISTINCT FROM r.handed_at) THEN RAISE EXCEPTION 'Delivery already received, closed, special or protected; use original reconciliation';END IF;
 IF r.kind='PERSONAL' THEN
  IF e.id IS NULL OR sp.id IS NULL OR e.qty<>r.qty OR e.worker_id IS DISTINCT FROM r.worker_id OR e.farm_code<>r.farm_code OR e.unit_price IS DISTINCT FROM r.sell_price OR e.amount<>r.qty*r.sell_price OR sp.worker_id IS DISTINCT FROM r.worker_id OR (sp.data->>'amount')::numeric IS DISTINCT FROM e.amount OR sp.data->>'date' IS DISTINCT FROM e.buy_date::text OR (SELECT count(*) FROM owner_data.shop_request WHERE entry_id=e.id)<>1 OR (SELECT count(*) FROM owner_data.shop_entry WHERE personal_id=sp.id AND voided_at IS NULL)<>1 THEN RAISE EXCEPTION 'Original salary charge needs reconciliation';END IF;
  d:=e.buy_date;m:=sp.month;
 ELSE
  IF fc.id IS NULL OR fc.qty<>r.qty OR fc.request_id IS DISTINCT FROM r.id OR fc.farm_code<>r.farm_code OR fc.amount<>r.qty*r.buy_price OR (SELECT count(*) FROM owner_data.shop_request WHERE cost_id=fc.id)<>1 THEN RAISE EXCEPTION 'Original farm cost needs reconciliation';END IF;
  d:=fc.buy_date;m:=to_char(d,'YYYY-MM');
 END IF;
 IF m<>to_char(d,'YYYY-MM') OR public.salary_month_locked(m) OR EXISTS(SELECT 1 FROM public.salary_payslip WHERE month=m AND voided_at IS NULL) THEN RAISE EXCEPTION 'Salary month locked or payslips issued; reconcile separately';END IF;
 IF a.request_id IS NOT NULL AND (a.status<>'ISSUED' OR a.qty<>r.qty OR b.id IS NULL) THEN RAISE EXCEPTION 'Original stock allocation changed';END IF;
 v_ack_protected:=ack.received_qty IS DISTINCT FROM 0 OR ack.last_received_at IS NOT NULL OR nullif(btrim(ack.last_note),'') IS NOT NULL OR EXISTS(SELECT 1 FROM owner_data.shop_delivery_event WHERE request_id=r.id);
 v_sell_editable:=r.kind='PERSONAL' AND r.wh_fixed_sell IS NULL AND a.fixed_sell IS NULL AND NOT coalesce(r.worker_paid,false);
 v_split:=NOT v_ack_protected AND close_row.request_id IS NULL AND a.request_id IS NOT NULL AND r.pay_id IS NULL AND owner_data.shop_photo_count(r.id)=0 AND cardinality(coalesce(r.farm_recipient_ids,'{}'::uuid[]))=0 AND b.on_hand<=b.original_qty;
 SELECT label INTO v_item FROM public.hub_option WHERE id=r.option_id;
 SELECT coalesce(jsonb_agg(jsonb_build_object('id',w.id,'name',w.name) ORDER BY w.name,w.id),'[]') INTO roster FROM public.hub_worker w WHERE w.voided_at IS NULL AND (w.join_date IS NULL OR w.join_date<=d) AND (w.stop_date IS NULL OR w.stop_date>=d) AND (SELECT f.code FROM public.hub_worker_farm wf LEFT JOIN public.hub_farm f ON f.id=wf.farm_id WHERE wf.worker_id=w.id AND wf.voided_at IS NULL AND wf.effective_from<=m ORDER BY wf.effective_from DESC,wf.created_at DESC LIMIT 1)=r.farm_code;
 raw:=jsonb_build_object('request',to_jsonb(r),'entry',to_jsonb(e),'salary',to_jsonb(sp),'farm_cost',to_jsonb(fc),'ack',to_jsonb(ack),'allocation',to_jsonb(a),'batch',to_jsonb(b),'roster',roster,'close',to_jsonb(close_row),'ack_protected',v_ack_protected,'sell_editable',v_sell_editable);
 RETURN jsonb_build_object('token',md5(raw::text),'snapshot',raw,'item',coalesce(v_item,r.custom_name,e.item,fc.item),'kind',r.kind,'farm',r.farm_code,'qty',r.qty,'date',d,'month',m,'worker_id',r.worker_id,'recipients',coalesce(to_jsonb(r.farm_recipient_ids),'[]'),'workers',roster,'unit_price',case when r.kind='PERSONAL' then r.sell_price else r.buy_price end,'can_reduce',v_split,'delivery_details_editable',NOT v_ack_protected,'sell_editable',v_sell_editable,'manual_closed',close_row.request_id IS NOT NULL);
END; $function$;

CREATE OR REPLACE FUNCTION owner_data.shop_edit_history_summary(a text, s jsonb)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
SELECT CASE a
WHEN 'EDIT_STOCK' THEN jsonb_strip_nulls(jsonb_build_object('item',s#>>'{order,item}','supplier',s#>>'{order,supplier}','ref',s#>>'{order,ref}','date',s#>>'{batch,received_on}','qty',s#>'{batch,original_qty}','unit_cost',s#>'{batch,unit_cost}','payments',(SELECT coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object('payer',CASE WHEN x->>'source'='PETTY' THEN 'Petty Cash' ELSE x->>'payer' END,'amount',x->'amount','date',x->>'paid_on'))),'[]') FROM jsonb_array_elements(coalesce(s->'payments','[]')) x)))
WHEN 'EDIT_DIRECT' THEN jsonb_strip_nulls(jsonb_build_object('item',coalesce(nullif(s#>>'{request,custom_name}',''),s#>>'{payment,label}'),'farm',s#>>'{request,farm_code}','qty',s#>'{request,qty}','unit_cost',s#>'{request,buy_price}','supplier',s#>>'{request,buy,supplier}','ref',s#>>'{request,buy,ref}','date',s#>>'{request,buy,date}','payer',CASE WHEN s#>>'{payment,source}'='PETTY' THEN 'Petty Cash' ELSE s#>>'{payment,payer}' END,'amount',s#>'{payment,amount}','paid_on',s#>>'{payment,paid_on}'))
WHEN 'EDIT_DELIVERY' THEN CASE WHEN s#>>'{share,id}' IS NOT NULL THEN jsonb_strip_nulls(jsonb_build_object('item',s#>>'{share,item}','farm',s#>>'{share,farm_code}','date',s#>>'{share,buy_date}','amount',s#>'{share,amount}','member_count',jsonb_array_length(coalesce(s#>'{share,worker_ids}','[]')))) ELSE jsonb_strip_nulls(jsonb_build_object('item',s#>>'{ack,item}','farm',s#>>'{request,farm_code}','worker',s#>>'{ack,worker_name}','qty',s#>'{request,qty}','date',coalesce(s#>>'{entry,buy_date}',s#>>'{farm_cost,buy_date}',((s#>>'{ack,handed_at}')::timestamptz AT TIME ZONE 'Asia/Kuala_Lumpur')::date::text),'unit_price',coalesce(s#>'{entry,unit_price}',s#>'{farm_cost,unit_price}'),'amount',coalesce(s#>'{entry,amount}',s#>'{farm_cost,amount}'),'recipients',(SELECT coalesce(jsonb_agg(w->>'name' ORDER BY w->>'name'),'[]') FROM jsonb_array_elements(coalesce(s->'roster','[]')) w WHERE coalesce(s#>'{request,farm_recipient_ids}','[]') ? (w->>'id')))) END
WHEN 'EDIT_PAYMENT' THEN jsonb_strip_nulls(jsonb_build_object('item',s#>>'{payment,label}','date',s#>>'{payment,paid_on}','payer',CASE WHEN s#>>'{payment,source}'='PETTY' THEN 'Petty Cash' ELSE s#>>'{payment,payer}' END,'amount',s#>'{payment,amount}','ref',s#>>'{payment,ref}'))
WHEN 'EDIT_REIMBURSEMENT' THEN jsonb_strip_nulls(jsonb_build_object('date',s#>>'{reimbursement,paid_on}','payer',s#>>'{reimbursement,payer}','amount',s#>'{reimbursement,amount}','ref',s#>>'{reimbursement,ref}','payments',(SELECT coalesce(jsonb_agg(jsonb_build_object('item',x#>>'{payment,label}','amount',x->'amount')),'[]') FROM jsonb_array_elements(coalesce(s->'allocations','[]')) x)))
WHEN 'EDIT_RECEIPT_GROUP' THEN jsonb_build_object('items',(SELECT coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object('item',o->>'item','supplier',o->>'supplier','ref',o->>'ref','date',o->>'ordered_on','qty',r->'qty','unit_cost',r->'unit_cost')) ORDER BY o->>'id'),'[]') FROM jsonb_array_elements(coalesce(s->'orders','[]')) o LEFT JOIN LATERAL (SELECT v FROM jsonb_array_elements(coalesce(s->'receipts','[]')) v WHERE v->>'order_id'=o->>'id' LIMIT 1) q ON true CROSS JOIN LATERAL (SELECT q.v AS r) j),'payments',(SELECT coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object('payer',CASE WHEN x#>>'{payment,source}'='PETTY' THEN 'Petty Cash' ELSE x#>>'{payment,payer}' END,'amount',x#>'{payment,amount}','date',x#>>'{payment,paid_on}'))),'[]') FROM (SELECT DISTINCT ON (v#>>'{payment,id}') v AS x FROM jsonb_array_elements(coalesce(s->'payments','[]')) v ORDER BY v#>>'{payment,id}') q))
ELSE '{}'::jsonb END
$function$;
REVOKE ALL ON FUNCTION owner_data.shop_edit_shared_delivery_state(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION owner_data.shop_edit_shared_delivery(jsonb) FROM PUBLIC;
COMMIT;
