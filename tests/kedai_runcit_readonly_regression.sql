-- Kedai Runcit final stabilisation: read-only regression checks.
-- Run against the correct AzuraDelta-Main environment after each change.
-- Every violation count must be zero. No business data is modified.
-- Empty tables are NOT evidence that transaction scenarios pass.
WITH checks AS (
 SELECT 'pending_has_active_entry' AS rule,count(*) AS violations FROM owner_data.shop_request r JOIN owner_data.shop_entry e ON e.id=r.entry_id AND e.voided_at IS NULL WHERE r.status IN ('REQUESTED','BOUGHT')
 UNION ALL SELECT 'pending_has_active_farm_cost',count(*) FROM owner_data.shop_request r JOIN owner_data.farm_cost c ON c.id=r.cost_id AND c.voided_at IS NULL WHERE r.status IN ('REQUESTED','BOUGHT')
 UNION ALL SELECT 'pending_has_active_share',count(*) FROM owner_data.shop_request r JOIN owner_data.shop_share s ON s.id=r.share_id AND s.voided_at IS NULL WHERE r.status IN ('REQUESTED','BOUGHT')
 UNION ALL SELECT 'linked_salary_missing',count(*) FROM owner_data.shop_entry e LEFT JOIN public.salary_personal p ON p.id=e.personal_id AND p.voided_at IS NULL WHERE e.voided_at IS NULL AND e.personal_id IS NOT NULL AND p.id IS NULL
 UNION ALL SELECT 'linked_salary_mismatch',count(*) FROM owner_data.shop_entry e JOIN public.salary_personal p ON p.id=e.personal_id AND p.voided_at IS NULL WHERE e.voided_at IS NULL AND (e.amount IS DISTINCT FROM (p.data->>'amount')::numeric OR e.worker_id IS DISTINCT FROM p.worker_id OR e.buy_date::text IS DISTINCT FROM p.data->>'date')
 UNION ALL SELECT 'duplicate_salary_link',count(*) FROM (SELECT personal_id FROM owner_data.shop_entry WHERE voided_at IS NULL AND personal_id IS NOT NULL GROUP BY 1 HAVING count(*)>1) x
 UNION ALL SELECT 'duplicate_payment_operation',count(*) FROM (SELECT client_id FROM owner_data.shop_payment WHERE voided_at IS NULL AND client_id IS NOT NULL GROUP BY 1 HAVING count(*)>1)x
 UNION ALL SELECT 'incorrect_payer_class',count(*) FROM owner_data.shop_payment WHERE voided_at IS NULL AND ((source='MGMT' AND coalesce(payer,'') NOT IN ('LZF','LEX','TBF')) OR (source='PETTY' AND payer IS NOT NULL))
 UNION ALL SELECT 'negative_or_overreserved_stock',count(*) FROM owner_data.shop_wh_batch b WHERE b.on_hand<0 OR b.on_hand<coalesce((SELECT sum(a.qty) FROM owner_data.shop_wh_alloc a WHERE a.batch_id=b.id AND a.status='READY'),0)
 UNION ALL SELECT 'ready_allocation_mismatch',count(*) FROM owner_data.shop_wh_alloc a LEFT JOIN owner_data.shop_request r ON r.id=a.request_id WHERE a.status='READY' AND (r.id IS NULL OR r.status<>'BOUGHT' OR r.qty<>a.qty)
 UNION ALL SELECT 'invalid_delivery_ack',count(*) FROM owner_data.shop_delivery_ack WHERE received_qty>sent_qty OR received_qty<0
 UNION ALL SELECT 'over_reimbursed',count(*) FROM owner_data.shop_payment p WHERE p.voided_at IS NULL AND owner_data.shop_reimbursed_amount(p.id)>p.amount
 UNION ALL SELECT 'refund_exceeds_payment',count(*) FROM owner_data.shop_payment p WHERE p.voided_at IS NULL AND coalesce((SELECT sum(r.amount) FROM owner_data.shop_wh_refund r WHERE r.payment_id=p.id),0)>p.amount
)
SELECT rule,violations,CASE WHEN violations=0 THEN 'PASS' ELSE 'REVIEW' END AS result FROM checks ORDER BY rule;
