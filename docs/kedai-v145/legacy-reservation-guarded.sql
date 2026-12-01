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
 INSERT INTO owner_data.shop_wh_policy(option_id,stock_managed,price_mode,fixed_sell,opening_confirmed) VALUES(blue,true,'FIXED',56,false) ON CONFLICT(option_id) DO NOTHING;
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
