-- Read-only cutover baseline. No stock or salary mutations.
-- Existing reserves must be preserved. This query does not activate pooled issuing.
WITH products AS (SELECT id,label FROM public.hub_option WHERE owner_data.shop_stock_units_per_sale(id)=3),
batches AS (
 SELECT b.id,b.option_id,b.on_hand,b.unit_cost,owner_data.shop_wh_batch_effective(b.id) AS effective_cost,
 coalesce((SELECT sum(a.qty) FROM owner_data.shop_wh_alloc a WHERE a.batch_id=b.id AND a.status='READY'),0) AS reserved,
 owner_data.shop_wh_pending_refund(b.order_id) AS pending_refund
 FROM owner_data.shop_wh_batch b JOIN products p ON p.id=b.option_id
),
totals AS (
 SELECT p.id,p.label,coalesce(sum(b.on_hand),0) physical_packs,coalesce(sum(b.reserved),0) reserved_packs,
 coalesce(sum(b.on_hand-b.reserved),0) available_packs,
 coalesce(sum(round(b.on_hand*b.effective_cost,2)),0) closing_value,
 coalesce(sum(b.pending_refund),0) pending_refund,
 coalesce(bool_and(b.on_hand>=b.reserved AND b.effective_cost>=0),true) balanced,
 coalesce(sum((b.on_hand-b.reserved)/3),0) current_single_batch_sets
 FROM products p LEFT JOIN batches b ON b.option_id=p.id GROUP BY p.id,p.label
)
SELECT t.label,t.physical_packs,t.reserved_packs,t.available_packs,floor(t.available_packs/3.0) potential_pooled_sets,t.current_single_batch_sets,t.closing_value,t.pending_refund,t.balanced,
 coalesce(pol.opening_confirmed,false) opening_confirmed,
 CASE WHEN t.balanced AND t.pending_refund=0 AND coalesce(pol.opening_confirmed,false) THEN 'VERIFIED_BASELINE' ELSE 'RECONCILE_FIRST' END baseline_status
FROM totals t LEFT JOIN owner_data.shop_wh_policy pol ON pol.option_id=t.id ORDER BY t.label;
