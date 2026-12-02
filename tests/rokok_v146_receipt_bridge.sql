-- v146 actual receipt bridge (shadow only, no change to active v145 inventory).
-- Existing receipt/payment transactions are the source of truth until cutover.
-- Do not activate pooled issuance while bridge status is not CURRENT.
ALTER TABLE owner_data.shop_rokok_cutover_v146
 ADD COLUMN bridge_status text NOT NULL DEFAULT 'CURRENT' CHECK(bridge_status IN ('CURRENT','REVIEW_REQUIRED')),
 ADD COLUMN bridge_note text,
 ADD COLUMN bridge_updated_at timestamptz;
CREATE FUNCTION owner_data.shop_rokok_shadow_batch_v146() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER SET search_path=pg_catalog,owner_data,public AS $fn$
DECLARE i uuid; c owner_data.shop_rokok_cutover_v146; b owner_data.shop_rokok_pool_v146; res jsonb;
BEGIN
 i:=CASE WHEN TG_OP='DELETE' THEN OLD.option_id ELSE NEW.option_id END;
 IF owner_data.shop_stock_units_per_sale(i) IS DISTINCT FROM 3 THEN RETURN NULL; END IF;
 SELECT * INTO c FROM owner_data.shop_rokok_cutover_v146 WHERE item_id=i FOR UPDATE;
 IF c.item_id IS NULL OR c.bridge_status<>'CURRENT' THEN RETURN NULL; END IF;
 -- Existing operation is allowed to finish even if shadow cannot be maintained.
 BEGIN
  IF TG_OP='INSERT' AND NEW.source='RECEIPT' AND NEW.on_hand=NEW.original_qty AND c.state='STAGED_NOT_LIVE' THEN
   res:=owner_data.shop_rokok_post_v146(jsonb_build_object('op_id',gen_random_uuid(),'item_id',i,'kind','BUY','qty',NEW.original_qty,'cost_cents',round(NEW.original_qty*NEW.unit_cost*100)::bigint,'source_id',NEW.id));
   UPDATE owner_data.shop_rokok_cutover_v146 SET bridge_updated_at=now() WHERE item_id=i;
  ELSIF TG_OP='UPDATE' AND NEW.option_id=OLD.option_id AND NEW.original_qty=OLD.original_qty AND NEW.unit_cost=OLD.unit_cost AND NEW.on_hand=OLD.on_hand THEN
   NULL;
  ELSE
   -- Non-receipt stock movement (including a delivery, adjustment or edit) needs a fresh reconciliation.
   UPDATE owner_data.shop_rokok_cutover_v146 SET bridge_status='REVIEW_REQUIRED',bridge_note='Existing warehouse stock changed outside receipt bridge',bridge_updated_at=now() WHERE item_id=i;
  END IF;
 EXCEPTION WHEN OTHERS THEN
  UPDATE owner_data.shop_rokok_cutover_v146 SET bridge_status='REVIEW_REQUIRED',bridge_note='Receipt mirror failed; existing receipt remains authoritative',bridge_updated_at=now() WHERE item_id=i;
 END;
 RETURN NULL;
END;
$fn$;
REVOKE ALL ON FUNCTION owner_data.shop_rokok_shadow_batch_v146() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER rokok_v146_shadow_batch AFTER INSERT OR UPDATE OR DELETE ON owner_data.shop_wh_batch FOR EACH ROW EXECUTE FUNCTION owner_data.shop_rokok_shadow_batch_v146();
CREATE FUNCTION owner_data.shop_rokok_shadow_invalidate_v146() RETURNS trigger
LANGUAGE plpgsql SECURITY INVOKER SET search_path=pg_catalog,owner_data,public AS $fn$
DECLARE i uuid;
BEGIN
 IF TG_TABLE_NAME='shop_wh_alloc' THEN
  SELECT option_id INTO i FROM owner_data.shop_wh_batch WHERE id=CASE WHEN TG_OP='DELETE' THEN OLD.batch_id ELSE NEW.batch_id END;
 ELSIF TG_TABLE_NAME='shop_wh_refund_cost_alloc' THEN
  SELECT option_id INTO i FROM owner_data.shop_wh_batch WHERE id=CASE WHEN TG_OP='DELETE' THEN OLD.batch_id ELSE NEW.batch_id END;
 ELSE
  RETURN NULL;
 END IF;
 IF owner_data.shop_stock_units_per_sale(i)=3 THEN
  UPDATE owner_data.shop_rokok_cutover_v146 SET bridge_status='REVIEW_REQUIRED',bridge_note='Existing reservation or purchase rebate changed; reconcile before activation',bridge_updated_at=now() WHERE item_id=i AND bridge_status='CURRENT';
 END IF;
 RETURN NULL;
END;
$fn$;
REVOKE ALL ON FUNCTION owner_data.shop_rokok_shadow_invalidate_v146() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER rokok_v146_shadow_alloc AFTER INSERT OR UPDATE OR DELETE ON owner_data.shop_wh_alloc FOR EACH ROW EXECUTE FUNCTION owner_data.shop_rokok_shadow_invalidate_v146();
CREATE TRIGGER rokok_v146_shadow_rebate AFTER INSERT OR UPDATE OR DELETE ON owner_data.shop_wh_refund_cost_alloc FOR EACH ROW EXECUTE FUNCTION owner_data.shop_rokok_shadow_invalidate_v146();
-- No change to public RPC routing, worker salary, payments, or v145 behaviour.
