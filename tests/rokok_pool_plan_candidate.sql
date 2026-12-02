-- v146 candidate: private, side-effect-free helper. Not applied to production.
-- This is a calculation/plan only. Callers MUST lock current stock and post
-- stock movements, historical costing, and payroll atomically in the existing RPC.
-- p_batches contains eligible, unreserved physical PACK counts in stable FIFO order.
-- p_value_cents and p_physical_packs must be the current pooled accounting balance
-- at delivery, not the original lifetime purchasing totals.
CREATE FUNCTION owner_data.shop_rokok_plan(
  p_batches jsonb, p_sets integer, p_physical_packs integer, p_value_cents bigint
) RETURNS jsonb
LANGUAGE sql IMMUTABLE STRICT SECURITY INVOKER
SET search_path = pg_catalog
AS $$
WITH stock AS (
  SELECT value->>'id' AS batch_id, ord,
         (value->>'available')::integer AS available
  FROM jsonb_array_elements(p_batches) WITH ORDINALITY AS b(value,ord)
), totals AS (
  SELECT coalesce(sum(available),0) AS available,
         count(*)=count(DISTINCT batch_id)
         AND coalesce(bool_and(batch_id IS NOT NULL AND available IS NOT NULL AND available>=0),true) AS valid
  FROM stock
), eligibility AS (
  SELECT valid AND p_sets>0 AND p_physical_packs>0 AND p_value_cents>=0
         AND available<=p_physical_packs AND p_sets::bigint*3<=available AS ok
  FROM totals
), ranked AS (
  SELECT *,coalesce(sum(available) OVER
    (ORDER BY ord ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING),0) AS prior
  FROM stock
), picked AS (
  SELECT batch_id,ord,greatest(0,least(available,p_sets::bigint*3-prior)) AS packs
  FROM ranked
)
SELECT jsonb_build_object(
  'ok',e.ok,
  'packs',CASE WHEN e.ok THEN p_sets::bigint*3 ELSE 0 END,
  'cost_cents',CASE WHEN e.ok THEN
    round(p_value_cents::numeric*(p_sets::bigint*3)/nullif(p_physical_packs,0))::bigint END,
  'allocations',CASE WHEN e.ok THEN
    coalesce((SELECT jsonb_agg(jsonb_build_object('batch',batch_id,'packs',packs)
      ORDER BY ord) FROM picked WHERE packs>0),'[]'::jsonb)
    ELSE '[]'::jsonb END)
FROM eligibility e;
$$;
REVOKE ALL ON FUNCTION owner_data.shop_rokok_plan(jsonb,integer,integer,bigint) FROM PUBLIC;
