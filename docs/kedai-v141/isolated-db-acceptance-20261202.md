# Isolated database acceptance — 2026-12-02 MYT

## Environment and cleanup
- User explicitly approved a temporary Supabase development branch at US$0.01344/hour.
- Branch: kedai-release-acceptance-20261202; project ref rdcigbqwsibdggagvafw. No production data copied. The branch was initially missing owner_data, Salary tables and the application RPCs because its migrations were incomplete.
- Reconstructed on branch only: 76 missing tables, 33 missing/changed columns, 349 constraints, 164 shop-related functions plus 5 audit/block functions, 37 indexes and 50 triggers; also restored the missing harvest_access_log table. Existing base hub schema differs from production (including hub_app_user.role nullability), and RLS/grants were not restored as a complete production replica. Public shop RPC execution revoked from public/anon/authenticated for the fixture environment. Tests used SQL-side auth claim for a fake manager and a newly created fake worker. No real worker or salary data used in tests.
- Seven original core function MD5s matched the pinned source draft. Applied the core DRAFT only on the test branch (removed ROLLBACK solely for that test environment).
- The branch has been deleted successfully; a subsequent list_branches returned main only. Actual charge not checked.
- Main HTML remains blob efa430e0ba5874dace23f8b0bb38bbabbcd2c9c3, v141. No production writes or deployment.

## Passed: actual PostgreSQL transactions in reconstructed branch
1. UBAT parent + child creation, duplicate name resolves original child ID, manager-only flag set. DEDUCT RM35.50 retry with same op returns original result, one payment and one salary entry. Changed payload with same op rejected. A new op with identical actual expense creates second entry; COMPANY mode creates farm expense not salary. Final query: 3 medical payments, 2 salary entries totaling RM71.00, 1 farm cost. Simulated lost network response by repeating the payload; not a real browser disconnect.
2. KING STAR QUICK_STOCK 4 bundles at RM17.50, allocate 1 SET (3 bundles), payment RM70, same operation replay identical. Remaining 1 bundle cannot satisfy another SET; explicit allocation rejected. DELIVER_FARM and retry: physical balance 1, 3 issued bundles, sale revenue RM56.00, cost RM52.50, one new payroll entry. The original 7-function SQL core is still a draft, not full release.
3. BLUE: reserve 2 SETs = 6 bundles, issue 1 SET then remaining 1 SET as cash, correct stock balance, no second salary entry for cash. KING STAR existing fake historical RM56 salary linked back without creating new salary; three bundles deducted. Old incorrect one-bundle allocation rejected without stock/salary change. SQL assertions and result query passed.

## Not passed / not run
- The subsequent combined test of charging catalogue variants, direct purchase edit and undo was blocked by the execution environment's security check. No result obtained; not retried.
- No real authenticated browser or complete cloud API acceptance. The database was reconstructed for targeted tests, not a full production parity environment.
- ROKOK combined purchase, linked supplier order/receipt, multi-batch leftover handling, refund/return and all history/card displays not fully converted or verified. Legacy ready allocation requires physical stock and actual delivery reconciliation first.
- Four new charging SKU records and corresponding photos not provisioned in production.
- No release migration prepared for production. All previous release gate blockers not explicitly cleared above remain open.

## Release decision
HOLD. Keep production v141 unchanged. Do not deploy the incomplete combined candidate or the rollback-only ROKOK draft. Test branch deleted to avoid continuing hourly compute charges.
