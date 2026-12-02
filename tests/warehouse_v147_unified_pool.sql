-- Warehouse v147 candidate, private and inactive. One pooled stock account per
-- catalogue item and normalized specification. Existing receipts are source records,
-- not an issue restriction. All money is integer sen; all stock is physical units.
CREATE TABLE owner_data.wh147_stock (
 item_id uuid NOT NULL REFERENCES public.hub_option(id),
 spec text NOT NULL DEFAULT '',
 units_per_sale integer NOT NULL CHECK(units_per_sale>0),
 packs bigint NOT NULL DEFAULT 0 CHECK(packs>=0),
 reserved bigint NOT NULL DEFAULT 0 CHECK(reserved>=0 AND reserved<=packs),
 value_cents bigint NOT NULL DEFAULT 0 CHECK(value_cents>=0),
 PRIMARY KEY(item_id,spec),
 CHECK(packs<>0 OR value_cents=0)
);
CREATE TABLE owner_data.wh147_reservation (
 request_id uuid PRIMARY KEY,
 item_id uuid NOT NULL,
 spec text NOT NULL,
 remaining_sales bigint NOT NULL CHECK(remaining_sales>=0),
 FOREIGN KEY(item_id,spec) REFERENCES owner_data.wh147_stock(item_id,spec)
);
CREATE TABLE owner_data.wh147_event (
 event_no bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 op_id uuid NOT NULL UNIQUE,
 item_id uuid NOT NULL,
 spec text NOT NULL,
 kind text NOT NULL CHECK(kind IN ('OPEN','BUY','RESERVE','RELEASE','ISSUE','RETURN','EDIT_ISSUE','EDIT_BUY','ADJUST_UP','ADJUST_DOWN')),
 request_id uuid,
 source_id uuid,
 original_event uuid REFERENCES owner_data.wh147_event(op_id),
 physical_qty bigint NOT NULL,
 cost_cents bigint NOT NULL,
 payload jsonb NOT NULL,
 result jsonb NOT NULL,
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 FOREIGN KEY(item_id,spec) REFERENCES owner_data.wh147_stock(item_id,spec)
);
CREATE UNIQUE INDEX wh147_source_once ON owner_data.wh147_event(kind,source_id)
 WHERE source_id IS NOT NULL AND kind IN ('BUY','OPEN');
ALTER TABLE owner_data.wh147_stock ENABLE ROW LEVEL SECURITY;
ALTER TABLE owner_data.wh147_reservation ENABLE ROW LEVEL SECURITY;
ALTER TABLE owner_data.wh147_event ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON owner_data.wh147_stock,owner_data.wh147_reservation,owner_data.wh147_event FROM PUBLIC,anon,authenticated;

CREATE FUNCTION owner_data.wh147_post(p jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY INVOKER SET search_path=pg_catalog AS $fn$
DECLARE
 op uuid:=(p->>'op_id')::uuid; i uuid:=(p->>'item_id')::uuid;
 k text:=p->>'kind'; sp text:=lower(btrim(regexp_replace(coalesce(p->>'spec',''),'[[:space:]]+',' ','g')));
 req uuid:=nullif(p->>'request_id','')::uuid; src uuid:=nullif(p->>'source_id','')::uuid;
 orig uuid:=nullif(p->>'original_event','')::uuid;
 q bigint:=coalesce((p->>'qty')::bigint,0); c bigint:=coalesce((p->>'cost_cents')::bigint,0);
 f integer; v_units bigint:=0; v_cost bigint:=0; v_result jsonb;
 b owner_data.wh147_stock; rr owner_data.wh147_reservation; e owner_data.wh147_event; prev owner_data.wh147_event;
 used_qty bigint; used_cost bigint; prev_qty bigint; prev_cost bigint;
BEGIN
 IF op IS NULL OR i IS NULL OR k IS NULL OR q<0 OR q>999999 OR c<0 OR c>100000000000 OR length(sp)>80 THEN RAISE EXCEPTION 'Invalid inventory operation';END IF;
 IF NOT EXISTS(SELECT 1 FROM public.hub_option WHERE id=i AND list_code IN ('PERSONAL_ITEM','FARM_ITEM','SHARED_ITEM')) OR NOT owner_data.shop_wh_spec_complete(i,sp) THEN RAISE EXCEPTION 'Choose valid item and specification';END IF;
 f:=owner_data.shop_stock_units_per_sale(i);
 PERFORM pg_advisory_xact_lock(hashtextextended('wh147:'||i::text||':'||sp,0));
 SELECT * INTO prev FROM owner_data.wh147_event WHERE op_id=op;
 IF FOUND THEN
  IF prev.payload IS DISTINCT FROM p THEN RAISE EXCEPTION 'Operation ID conflict';END IF;
  RETURN prev.result;
 END IF;
 SELECT * INTO b FROM owner_data.wh147_stock WHERE item_id=i AND spec=sp FOR UPDATE;
 IF k='OPEN' THEN
  IF b.item_id IS NOT NULL OR src IS NULL OR (q=0 AND c<>0) THEN RAISE EXCEPTION 'Opening already exists or invalid';END IF;
  INSERT INTO owner_data.wh147_stock(item_id,spec,units_per_sale,packs,value_cents) VALUES(i,sp,f,q,c);
  v_units:=q;v_cost:=c;
 ELSE
  IF b.item_id IS NULL OR b.units_per_sale<>f THEN RAISE EXCEPTION 'Confirm stock opening or unit conversion';END IF;
  IF k IN ('BUY','ADJUST_UP') THEN
   IF q<=0 OR c<=0 OR (k='BUY' AND src IS NULL) THEN RAISE EXCEPTION 'Actual receipt and cost required';END IF;
   v_units:=q;v_cost:=c;
   UPDATE owner_data.wh147_stock SET packs=packs+q,value_cents=value_cents+c WHERE item_id=i AND spec=sp;
  ELSIF k='RESERVE' THEN
   IF req IS NULL OR q<=0 OR q*f>b.packs-b.reserved THEN RAISE EXCEPTION 'Insufficient free stock';END IF;
   SELECT * INTO rr FROM owner_data.wh147_reservation WHERE request_id=req FOR UPDATE;
   IF rr.request_id IS NOT NULL AND (rr.item_id<>i OR rr.spec<>sp) THEN RAISE EXCEPTION 'Request belongs to another stock';END IF;
   INSERT INTO owner_data.wh147_reservation(request_id,item_id,spec,remaining_sales) VALUES(req,i,sp,q)
   ON CONFLICT(request_id) DO UPDATE SET remaining_sales=owner_data.wh147_reservation.remaining_sales+EXCLUDED.remaining_sales;
   v_units:=q*f;
   UPDATE owner_data.wh147_stock SET reserved=reserved+v_units WHERE item_id=i AND spec=sp;
  ELSIF k IN ('RELEASE','ISSUE') THEN
   SELECT * INTO rr FROM owner_data.wh147_reservation WHERE request_id=req FOR UPDATE;
   IF rr.request_id IS NULL OR rr.item_id<>i OR rr.spec<>sp OR q<=0 OR q>rr.remaining_sales OR q*f>b.reserved THEN RAISE EXCEPTION 'Invalid reservation quantity';END IF;
   v_units:=q*f;
   UPDATE owner_data.wh147_reservation SET remaining_sales=remaining_sales-q WHERE request_id=req;
   IF k='ISSUE' THEN
    v_cost:=round(b.value_cents::numeric*v_units/b.packs)::bigint;
    UPDATE owner_data.wh147_stock SET packs=packs-v_units,reserved=reserved-v_units,value_cents=value_cents-v_cost WHERE item_id=i AND spec=sp;
   ELSE
    UPDATE owner_data.wh147_stock SET reserved=reserved-v_units WHERE item_id=i AND spec=sp;
   END IF;
  ELSIF k IN ('RETURN','EDIT_ISSUE') THEN
   SELECT * INTO e FROM owner_data.wh147_event WHERE op_id=orig AND kind='ISSUE';
   IF e.op_id IS NULL OR e.item_id<>i OR e.spec<>sp OR e.request_id IS DISTINCT FROM req OR q<=0 THEN RAISE EXCEPTION 'Original issue must match';END IF;
   SELECT coalesce(sum(physical_qty),0),coalesce(sum(cost_cents),0) INTO used_qty,used_cost
    FROM owner_data.wh147_event WHERE original_event=orig AND kind IN ('RETURN','EDIT_ISSUE');
   v_units:=q*f;
   IF used_qty+v_units>e.physical_qty THEN RAISE EXCEPTION 'Return exceeds original issue';END IF;
   v_cost:=round(e.cost_cents::numeric*(used_qty+v_units)/e.physical_qty)::bigint-used_cost;
   UPDATE owner_data.wh147_stock SET packs=packs+v_units,value_cents=value_cents+v_cost,
    reserved=reserved+CASE WHEN k='EDIT_ISSUE' THEN v_units ELSE 0 END WHERE item_id=i AND spec=sp;
   IF k='EDIT_ISSUE' THEN
    UPDATE owner_data.wh147_reservation SET remaining_sales=remaining_sales+q WHERE request_id=req AND item_id=i AND spec=sp;
    IF NOT FOUND THEN RAISE EXCEPTION 'Original reservation missing';END IF;
   END IF;
  ELSIF k='ADJUST_DOWN' THEN
   IF q<=0 OR q>b.packs-b.reserved THEN RAISE EXCEPTION 'Count correction exceeds free stock';END IF;
   v_units:=q;v_cost:=round(b.value_cents::numeric*q/b.packs)::bigint;
   UPDATE owner_data.wh147_stock SET packs=packs-q,value_cents=value_cents-v_cost WHERE item_id=i AND spec=sp;
  ELSIF k='EDIT_BUY' THEN
   SELECT * INTO e FROM owner_data.wh147_event WHERE op_id=orig AND kind='BUY';
   IF e.op_id IS NULL OR e.item_id<>i OR e.spec<>sp OR q<=0 OR c<=0 THEN RAISE EXCEPTION 'Original purchase must match';END IF;
   -- Once cost leaves the pool, corrections require accounting reconciliation.
   -- Before that, the original receipt is retained and a signed correction is appended.
   IF EXISTS(SELECT 1 FROM owner_data.wh147_event WHERE item_id=i AND spec=sp AND event_no>e.event_no AND kind IN ('ISSUE','RETURN','EDIT_ISSUE','ADJUST_DOWN')) THEN RAISE EXCEPTION 'Purchase already affected issued cost; reconcile separately';END IF;
   SELECT e.physical_qty+coalesce(sum(physical_qty),0),e.cost_cents+coalesce(sum(cost_cents),0)
    INTO prev_qty,prev_cost FROM owner_data.wh147_event WHERE original_event=orig AND kind='EDIT_BUY';
   v_units:=q-prev_qty;v_cost:=c-prev_cost;
   IF b.packs+v_units<b.reserved OR b.value_cents+v_cost<0 THEN RAISE EXCEPTION 'Correction exceeds current stock balance';END IF;
   UPDATE owner_data.wh147_stock SET packs=packs+v_units,value_cents=value_cents+v_cost WHERE item_id=i AND spec=sp;
  ELSE RAISE EXCEPTION 'Unknown inventory operation';END IF;
 END IF;
 SELECT * INTO b FROM owner_data.wh147_stock WHERE item_id=i AND spec=sp;
 v_result:=jsonb_build_object('ok',true,'physical',b.packs,'reserved',b.reserved,'available',b.packs-b.reserved,
  'available_sales',(b.packs-b.reserved)/b.units_per_sale,'value_cents',b.value_cents,
  'units_per_sale',b.units_per_sale,'movement_qty',v_units,'movement_cost_cents',v_cost);
 INSERT INTO owner_data.wh147_event(op_id,item_id,spec,kind,request_id,source_id,original_event,physical_qty,cost_cents,payload,result)
 VALUES(op,i,sp,k,req,src,orig,v_units,v_cost,p,v_result);
 RETURN v_result;
END;
$fn$;
REVOKE ALL ON FUNCTION owner_data.wh147_post(jsonb) FROM PUBLIC,anon,authenticated;
-- No trigger on legacy tables. Do not enable or deploy until existing business RPCs
-- post to this ledger atomically and all cutover / history reconciliation passes.
