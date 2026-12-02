-- v146 transactional compatibility bridge while v145 remains authoritative.
-- It mirrors existing warehouse receipts, reservations, delivery and returns into the staged pool.
-- Unsupported edits/refunds invalidate the staged mirror rather than change active accounting.
ALTER TABLE owner_data.shop_rokok_cutover_v146
 ADD COLUMN bridge_status text NOT NULL DEFAULT 'CURRENT' CHECK(bridge_status IN ('CURRENT','REVIEW_REQUIRED')),
 ADD COLUMN bridge_note text,
 ADD COLUMN bridge_updated_at timestamptz;
UPDATE owner_data.shop_rokok_cutover_v146 SET bridge_status='REVIEW_REQUIRED',bridge_note='Opening stock not verified' WHERE state='OPENING_UNVERIFIED';
CREATE FUNCTION owner_data.shop_rokok_shadow_batch_v146() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER SET search_path=pg_catalog,owner_data,public AS $fn$
DECLARE i uuid; c owner_data.shop_rokok_cutover_v146; res jsonb;
BEGIN
 i:=CASE WHEN TG_OP='DELETE' THEN OLD.option_id ELSE NEW.option_id END;
 IF owner_data.shop_stock_units_per_sale(i) IS DISTINCT FROM 3 THEN RETURN NULL; END IF;
 SELECT * INTO c FROM owner_data.shop_rokok_cutover_v146 WHERE item_id=i FOR UPDATE;
 IF c.item_id IS NULL OR c.bridge_status<>'CURRENT' THEN RETURN NULL; END IF;
 BEGIN
  IF TG_OP='INSERT' AND NEW.source='RECEIPT' AND NEW.on_hand=NEW.original_qty AND c.state='STAGED_NOT_LIVE' THEN
   res:=owner_data.shop_rokok_post_v146(jsonb_build_object('op_id',gen_random_uuid(),'item_id',i,'kind','BUY','qty',NEW.original_qty,'cost_cents',round(NEW.original_qty*NEW.unit_cost*100)::bigint,'source_id',NEW.id));
   UPDATE owner_data.shop_rokok_cutover_v146 SET bridge_updated_at=now() WHERE item_id=i;
  ELSIF TG_OP='UPDATE' AND NEW.option_id=OLD.option_id AND NEW.original_qty=OLD.original_qty AND NEW.unit_cost=OLD.unit_cost THEN
   -- The allocation trigger accounts for delivery or return. Deferred check validates final physical count.
   NULL;
  ELSE
   UPDATE owner_data.shop_rokok_cutover_v146 SET bridge_status='REVIEW_REQUIRED',bridge_note='Stock adjustment or original purchase edited',bridge_updated_at=now() WHERE item_id=i;
  END IF;
 EXCEPTION WHEN OTHERS THEN
  UPDATE owner_data.shop_rokok_cutover_v146 SET bridge_status='REVIEW_REQUIRED',bridge_note='Receipt mirror failed; existing receipt remains authoritative',bridge_updated_at=now() WHERE item_id=i;
 END;
 RETURN NULL;
END;
$fn$;
REVOKE ALL ON FUNCTION owner_data.shop_rokok_shadow_batch_v146() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER rokok_v146_shadow_batch AFTER INSERT OR UPDATE OR DELETE ON owner_data.shop_wh_batch FOR EACH ROW EXECUTE FUNCTION owner_data.shop_rokok_shadow_batch_v146();
CREATE FUNCTION owner_data.shop_rokok_shadow_alloc_v146() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER SET search_path=pg_catalog,owner_data,public AS $fn$
DECLARE i uuid; c owner_data.shop_rokok_cutover_v146; v_kind text; v_qty bigint; v_req uuid; v_source uuid; res jsonb;
BEGIN
 SELECT option_id INTO i FROM owner_data.shop_wh_batch WHERE id=CASE WHEN TG_OP='DELETE' THEN OLD.batch_id ELSE NEW.batch_id END;
 IF owner_data.shop_stock_units_per_sale(i) IS DISTINCT FROM 3 THEN RETURN NULL; END IF;
 SELECT * INTO c FROM owner_data.shop_rokok_cutover_v146 WHERE item_id=i FOR UPDATE;
 IF c.item_id IS NULL OR c.bridge_status<>'CURRENT' THEN RETURN NULL; END IF;
 BEGIN
  IF TG_OP='INSERT' AND NEW.status='READY' THEN
   v_kind:='RESERVE';v_qty:=NEW.qty;v_req:=NEW.request_id;
  ELSIF TG_OP='UPDATE' AND NEW.request_id=OLD.request_id AND NEW.batch_id=OLD.batch_id AND NEW.fixed_sell IS NOT DISTINCT FROM OLD.fixed_sell THEN
   v_req:=NEW.request_id;
   IF NEW.status=OLD.status AND NEW.qty=OLD.qty THEN RETURN NULL;
   ELSIF OLD.status='READY' AND NEW.status='READY' AND NEW.qty<OLD.qty THEN v_kind:='RELEASE';v_qty:=OLD.qty-NEW.qty;
   ELSIF OLD.status='READY' AND NEW.status='ISSUED' AND NEW.qty=OLD.qty THEN v_kind:='ISSUE';v_qty:=NEW.qty;
   ELSIF OLD.status='READY' AND NEW.status='RELEASED' AND NEW.qty=OLD.qty THEN v_kind:='RELEASE';v_qty:=NEW.qty;
   ELSIF OLD.status='ISSUED' AND NEW.status='RELEASED' AND NEW.qty=OLD.qty THEN
    v_kind:='RETURN';v_qty:=NEW.qty;
    SELECT op_id INTO v_source FROM owner_data.shop_rokok_event_v146 WHERE item_id=i AND request_id=v_req AND kind='ISSUE' ORDER BY created_at DESC LIMIT 1;
   END IF;
  END IF;
  IF v_kind IS NULL OR v_qty IS NULL OR v_qty<=0 OR v_qty%3<>0 OR (v_kind='RETURN' AND v_source IS NULL) THEN
   UPDATE owner_data.shop_rokok_cutover_v146 SET bridge_status='REVIEW_REQUIRED',bridge_note='Historical allocation edited; review before activation',bridge_updated_at=now() WHERE item_id=i;
   RETURN NULL;
  END IF;
  res:=owner_data.shop_rokok_post_v146(jsonb_build_object('op_id',gen_random_uuid(),'item_id',i,'kind',v_kind,'qty',v_qty/3,'request_id',v_req)||CASE WHEN v_source IS NOT NULL THEN jsonb_build_object('source_id',v_source) ELSE '{}'::jsonb END);
  UPDATE owner_data.shop_rokok_cutover_v146 SET bridge_updated_at=now() WHERE item_id=i;
 EXCEPTION WHEN OTHERS THEN
  UPDATE owner_data.shop_rokok_cutover_v146 SET bridge_status='REVIEW_REQUIRED',bridge_note='Allocation mirror failed; existing allocation remains authoritative',bridge_updated_at=now() WHERE item_id=i;
 END;
 RETURN NULL;
END;
$fn$;
REVOKE ALL ON FUNCTION owner_data.shop_rokok_shadow_alloc_v146() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER rokok_v146_shadow_alloc AFTER INSERT OR UPDATE OR DELETE ON owner_data.shop_wh_alloc FOR EACH ROW EXECUTE FUNCTION owner_data.shop_rokok_shadow_alloc_v146();
CREATE FUNCTION owner_data.shop_rokok_shadow_validate_v146() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER SET search_path=pg_catalog,owner_data,public AS $fn$
DECLARE i uuid; c owner_data.shop_rokok_cutover_v146; b owner_data.shop_rokok_pool_v146; n bigint; res bigint;
BEGIN
 IF TG_TABLE_NAME='shop_wh_batch' THEN i:=CASE WHEN TG_OP='DELETE' THEN OLD.option_id ELSE NEW.option_id END;
 ELSE SELECT option_id INTO i FROM owner_data.shop_wh_batch WHERE id=CASE WHEN TG_OP='DELETE' THEN OLD.batch_id ELSE NEW.batch_id END; END IF;
 IF owner_data.shop_stock_units_per_sale(i) IS DISTINCT FROM 3 THEN RETURN NULL;END IF;
 SELECT * INTO c FROM owner_data.shop_rokok_cutover_v146 WHERE item_id=i FOR UPDATE;
 IF c.item_id IS NULL OR c.bridge_status<>'CURRENT' THEN RETURN NULL;END IF;
 SELECT * INTO b FROM owner_data.shop_rokok_pool_v146 WHERE item_id=i;
 SELECT coalesce(sum(on_hand),0) INTO n FROM owner_data.shop_wh_batch WHERE option_id=i;
 SELECT coalesce(sum(a.qty),0) INTO res FROM owner_data.shop_wh_alloc a JOIN owner_data.shop_wh_batch x ON x.id=a.batch_id WHERE x.option_id=i AND a.status='READY';
 IF b.item_id IS NULL OR n<>b.packs OR res<>b.reserved_packs OR res<>(SELECT coalesce(sum(remaining_sets::bigint*3),0) FROM owner_data.shop_rokok_reservation_v146 WHERE item_id=i) THEN
  UPDATE owner_data.shop_rokok_cutover_v146 SET bridge_status='REVIEW_REQUIRED',bridge_note='Physical balance differs from staged pool; reconcile before activation',bridge_updated_at=now() WHERE item_id=i;
 END IF;
 RETURN NULL;
END;
$fn$;
REVOKE ALL ON FUNCTION owner_data.shop_rokok_shadow_validate_v146() FROM PUBLIC,anon,authenticated;
CREATE CONSTRAINT TRIGGER rokok_v146_validate_batch AFTER INSERT OR UPDATE OR DELETE ON owner_data.shop_wh_batch DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION owner_data.shop_rokok_shadow_validate_v146();
CREATE CONSTRAINT TRIGGER rokok_v146_validate_alloc AFTER INSERT OR UPDATE OR DELETE ON owner_data.shop_wh_alloc DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION owner_data.shop_rokok_shadow_validate_v146();
CREATE FUNCTION owner_data.shop_rokok_shadow_rebate_v146() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER SET search_path=pg_catalog,owner_data,public AS $fn$
DECLARE i uuid;
BEGIN
 SELECT option_id INTO i FROM owner_data.shop_wh_batch WHERE id=CASE WHEN TG_OP='DELETE' THEN OLD.batch_id ELSE NEW.batch_id END;
 IF owner_data.shop_stock_units_per_sale(i)=3 THEN
  UPDATE owner_data.shop_rokok_cutover_v146 SET bridge_status='REVIEW_REQUIRED',bridge_note='Purchase rebate changed; reconcile before activation',bridge_updated_at=now() WHERE item_id=i AND bridge_status='CURRENT';
 END IF;RETURN NULL;
END;
$fn$;
REVOKE ALL ON FUNCTION owner_data.shop_rokok_shadow_rebate_v146() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER rokok_v146_shadow_rebate AFTER INSERT OR UPDATE OR DELETE ON owner_data.shop_wh_refund_cost_alloc FOR EACH ROW EXECUTE FUNCTION owner_data.shop_rokok_shadow_rebate_v146();
-- No pooled issue routing, no changes to existing salary or payment routines.


DO $test$
DECLARE i uuid; actor uuid; req uuid; existing_req uuid; batch uuid; who owner_data.shop_request; x jsonb; buy_op uuid:=gen_random_uuid(); d date:=(now() at time zone 'Asia/Kuala_Lumpur')::date; p jsonb; old_count bigint; old_val bigint; old_res bigint; old_events bigint; expense uuid;
BEGIN
 SELECT item_id INTO i FROM owner_data.shop_rokok_cutover_v146 WHERE state='STAGED_NOT_LIVE' AND bridge_status='CURRENT';
 SELECT packs,value_cents,reserved_packs INTO old_count,old_val,old_res FROM owner_data.shop_rokok_pool_v146 WHERE item_id=i;
 IF old_count<>4 OR old_val<>7000 OR old_res<>3 THEN RAISE EXCEPTION 'Fixture baseline changed';END IF;
 SELECT count(*) INTO old_events FROM owner_data.shop_rokok_event_v146;
 SELECT request_id INTO existing_req FROM owner_data.shop_rokok_reservation_v146 WHERE item_id=i AND remaining_sets=1 LIMIT 1;
 SELECT id INTO actor FROM public.hub_app_user WHERE status='ACTIVE' AND role='OWNER' ORDER BY id LIMIT 1;
 SELECT r.* INTO who FROM owner_data.shop_request r WHERE r.option_id=i AND r.status='REQUESTED' AND owner_data.shop_reentry_entry(r.id) IS NULL AND owner_data.shop_wh_review(r) IS NULL AND r.worker_id IS NOT NULL ORDER BY r.id LIMIT 1;
 IF actor IS NULL OR who.id IS NULL THEN RAISE EXCEPTION 'No suitable fixture context';END IF;
 BEGIN
  PERFORM set_config('request.jwt.claim.sub',actor::text,true);
  PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',actor,'role','authenticated')::text,true);
  IF auth.uid() IS DISTINCT FROM actor OR NOT public.shop_is_manager() THEN RAISE EXCEPTION 'Rollback test authorization unavailable';END IF;
  INSERT INTO owner_data.shop_request(client_id,farm_code,worker_id,option_id,qty,status,kind,trip,ask_date,detail)
    VALUES(gen_random_uuid(),who.farm_code,who.worker_id,i,1,'REQUESTED','PERSONAL',1,d,who.detail) RETURNING id INTO req;
  p:=jsonb_build_object('action','QUICK_STOCK','op_id',buy_op,'item_id',i,'qty',3,'unit_cost',16,'date',d,'standard_purchase',true,'received_verified',true,'payment_status','UNPAID','allocations','[]'::jsonb,'unit_contract','PACK_SET_V1');
  x:=public.shop_owner_wh(p);batch:=(x->>'batch_id')::uuid;
  IF batch IS NULL OR NOT EXISTS(SELECT 1 FROM owner_data.shop_rokok_pool_v146 WHERE item_id=i AND packs=7 AND value_cents=11800 AND reserved_packs=3) THEN RAISE EXCEPTION 'Actual purchase RPC mirror failed';END IF;
  IF public.shop_owner_wh(p) IS DISTINCT FROM x THEN RAISE EXCEPTION 'Actual purchase replay failed';END IF;
  x:=public.shop_owner_wh(jsonb_build_object('action','PICK_BATCH','op_id',gen_random_uuid(),'request_id',req,'batch_id',batch,'qty',1,'sell',56,'unit_contract','PACK_SET_V1'));
  IF NOT EXISTS(SELECT 1 FROM owner_data.shop_rokok_pool_v146 WHERE item_id=i AND packs=7 AND reserved_packs=6 AND value_cents=11800) THEN RAISE EXCEPTION 'Actual reserve RPC mirror failed';END IF;
  x:=public.shop_owner_wh(jsonb_build_object('action','ISSUE','op_id',gen_random_uuid(),'request_id',req,'qty',1,'sell',56,'date',d,'worker_paid',false,'deduction_authorised',true));
  IF NOT EXISTS(SELECT 1 FROM owner_data.shop_rokok_pool_v146 WHERE item_id=i AND packs=4 AND reserved_packs=3 AND value_cents=6743) THEN RAISE EXCEPTION 'Actual delivery RPC mirror failed';END IF;
  SELECT r.entry_id INTO expense FROM owner_data.shop_request r WHERE id=req AND status='CONFIRMED';
  IF expense IS NULL OR NOT EXISTS(SELECT 1 FROM owner_data.shop_entry e JOIN public.salary_personal s ON s.id=e.personal_id WHERE e.id=expense AND e.amount=56 AND e.voided_at IS NULL AND s.voided_at IS NULL AND (s.data->>'amount')::numeric=56) THEN RAISE EXCEPTION 'Actual salary link failed';END IF;
  x:=public.shop_owner_wh_reconcile(jsonb_build_object('action','RETURN','op_id',gen_random_uuid(),'request_id',req,'date',d,'reason','ROLLBACK TEST ONLY','verified',true));
  IF NOT EXISTS(SELECT 1 FROM owner_data.shop_rokok_pool_v146 WHERE item_id=i AND packs=7 AND reserved_packs=3 AND value_cents=11800) OR NOT EXISTS(SELECT 1 FROM owner_data.shop_entry e WHERE e.id=expense AND e.voided_at IS NOT NULL) THEN RAISE EXCEPTION 'Actual return / payroll reversal failed';END IF;
  IF NOT EXISTS(SELECT 1 FROM owner_data.shop_rokok_reservation_v146 WHERE request_id=existing_req AND remaining_sets=1) THEN RAISE EXCEPTION 'Existing reservation lost';END IF;
  SET CONSTRAINTS rokok_v146_validate_batch,rokok_v146_validate_alloc IMMEDIATE;
  IF NOT EXISTS(SELECT 1 FROM owner_data.shop_rokok_cutover_v146 WHERE item_id=i AND bridge_status='CURRENT') THEN RAISE EXCEPTION 'Deferred balance validation failed';END IF;
  RAISE EXCEPTION USING ERRCODE='ZX146',MESSAGE='Actual RPC bridge test passed; rolling back';
 EXCEPTION WHEN SQLSTATE 'ZX146' THEN NULL;
 END;
 IF (SELECT count(*) FROM owner_data.shop_rokok_event_v146)<>old_events OR NOT EXISTS(SELECT 1 FROM owner_data.shop_rokok_pool_v146 WHERE item_id=i AND packs=old_count AND value_cents=old_val AND reserved_packs=old_res) THEN RAISE EXCEPTION 'Fixture rollback failed';END IF;
END;
$test$;