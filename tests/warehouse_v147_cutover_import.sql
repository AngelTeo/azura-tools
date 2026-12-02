-- v147 cutover import. Run only in an isolated test environment or as part of
-- the atomic activation migration, AFTER all business endpoints are wired.
-- Import valuation and balances, never create a second purchase/payment/salary.
-- Old batch/receipt/issue history is deliberately left untouched.
DO $import$
DECLARE g record; rr record; x jsonb; count_expected integer; expected_qty bigint; expected_reserved bigint; expected_value bigint;
BEGIN
 PERFORM pg_advisory_xact_lock(27112026,64);
 IF EXISTS(SELECT 1 FROM owner_data.wh147_stock) OR EXISTS(SELECT 1 FROM owner_data.wh147_event) THEN
  RAISE EXCEPTION 'Warehouse pool already populated; do not repeat cutover';
 END IF;
 -- Reject unsupported or inconsistent legacy stock rather than silently losing it.
 IF EXISTS(
  SELECT 1 FROM owner_data.shop_wh_batch b
  LEFT JOIN owner_data.shop_wh_policy p ON p.option_id=b.option_id
  WHERE b.on_hand>0 AND (NOT coalesce(p.stock_managed,false) OR NOT coalesce(p.opening_confirmed,false)
    OR owner_data.shop_wh_pending_refund(b.order_id)>0
    OR NOT owner_data.shop_wh_spec_complete(b.option_id,b.stock_spec))
 ) THEN RAISE EXCEPTION 'Unverified opening, specification or refund must be reconciled';END IF;
 IF EXISTS(
  SELECT 1 FROM owner_data.shop_wh_alloc a
  JOIN owner_data.shop_wh_batch b ON b.id=a.batch_id
  JOIN owner_data.shop_request r ON r.id=a.request_id
  WHERE a.status='READY' AND (r.status<>'BOUGHT' OR r.option_id IS DISTINCT FROM b.option_id OR
    a.qty<>r.qty*owner_data.shop_stock_units_per_sale(r.option_id) OR a.qty<=0
    OR r.bottle_id IS NOT NULL)
 ) THEN RAISE EXCEPTION 'Existing allocation needs separate reconciliation';END IF;
 FOR g IN
  SELECT b.option_id AS item_id,lower(btrim(regexp_replace(coalesce(b.stock_spec,''),'[[:space:]]+',' ','g'))) AS spec,
         sum(b.on_hand)::bigint AS qty,
         sum(round(b.on_hand*owner_data.shop_wh_batch_effective(b.id)*100))::bigint AS val
  FROM owner_data.shop_wh_batch b
  JOIN owner_data.shop_wh_policy p ON p.option_id=b.option_id AND p.stock_managed AND p.opening_confirmed
  WHERE b.on_hand>0
  GROUP BY b.option_id,lower(btrim(regexp_replace(coalesce(b.stock_spec,''),'[[:space:]]+',' ','g')))
  ORDER BY b.option_id,lower(btrim(regexp_replace(coalesce(b.stock_spec,''),'[[:space:]]+',' ','g')))
 LOOP
  x:=owner_data.wh147_post(jsonb_build_object('op_id',gen_random_uuid(),'kind','OPEN','item_id',g.item_id,'spec',g.spec,'qty',g.qty,'cost_cents',g.val,'source_id',gen_random_uuid()));
 END LOOP;
 -- A confirmed zero opening for a non-specification item is also a real opening.
 FOR g IN
  SELECT p.option_id AS item_id FROM owner_data.shop_wh_policy p
  WHERE p.stock_managed AND p.opening_confirmed AND NOT owner_data.shop_wh_spec_required(p.option_id)
    AND NOT EXISTS(SELECT 1 FROM owner_data.wh147_stock b WHERE b.item_id=p.option_id)
 LOOP
  x:=owner_data.wh147_post(jsonb_build_object('op_id',gen_random_uuid(),'kind','OPEN','item_id',g.item_id,'spec','','qty',0,'cost_cents',0,'source_id',gen_random_uuid()));
 END LOOP;
 FOR rr IN
  SELECT a.request_id,b.option_id AS item_id,lower(btrim(regexp_replace(coalesce(b.stock_spec,''),'[[:space:]]+',' ','g'))) AS spec,
         a.qty/owner_data.shop_stock_units_per_sale(b.option_id) AS sale_qty
  FROM owner_data.shop_wh_alloc a JOIN owner_data.shop_wh_batch b ON b.id=a.batch_id WHERE a.status='READY'
  ORDER BY a.request_id
 LOOP
  x:=owner_data.wh147_post(jsonb_build_object('op_id',gen_random_uuid(),'kind','RESERVE','item_id',rr.item_id,'spec',rr.spec,'request_id',rr.request_id,'qty',rr.sale_qty));
 END LOOP;
 -- Compare each product/specification separately, then the original totals.
 IF EXISTS(
  WITH old AS (
   SELECT b.option_id AS item_id,lower(btrim(regexp_replace(coalesce(b.stock_spec,''),'[[:space:]]+',' ','g'))) AS spec,
    sum(b.on_hand)::bigint AS qty,sum(round(b.on_hand*owner_data.shop_wh_batch_effective(b.id)*100))::bigint AS val,
    sum(coalesce((SELECT sum(a.qty) FROM owner_data.shop_wh_alloc a WHERE a.batch_id=b.id AND a.status='READY'),0))::bigint AS res
   FROM owner_data.shop_wh_batch b WHERE b.on_hand>0 GROUP BY 1,2
  )
  SELECT 1 FROM old o LEFT JOIN owner_data.wh147_stock n USING(item_id,spec)
  WHERE n.item_id IS NULL OR (n.packs,n.value_cents,n.reserved) IS DISTINCT FROM (o.qty,o.val,o.res)
 ) THEN RAISE EXCEPTION 'Per-item/spec opening reconciliation failed';END IF;
 SELECT coalesce(sum(b.on_hand),0),coalesce(sum(round(b.on_hand*owner_data.shop_wh_batch_effective(b.id)*100)),0) INTO expected_qty,expected_value FROM owner_data.shop_wh_batch b;
 SELECT coalesce(sum(a.qty),0) INTO expected_reserved FROM owner_data.shop_wh_alloc a WHERE a.status='READY';
 IF (SELECT coalesce(sum(packs),0) FROM owner_data.wh147_stock)<>expected_qty OR
    (SELECT coalesce(sum(value_cents),0) FROM owner_data.wh147_stock)<>expected_value OR
    (SELECT coalesce(sum(reserved),0) FROM owner_data.wh147_stock)<>expected_reserved THEN
   RAISE EXCEPTION 'Warehouse totals do not reconcile';END IF;
END;
$import$;
-- Actual switch must be atomic with RPC changes; this file does not switch routing.
