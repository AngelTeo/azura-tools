# Kedai Runcit v187 ↔ TopUpGo v13 — TOP UP single-confirmation repair (13 Dec 2026)

## Scope and decision
- One genuine TOP UP request originates in Kedai; the phone shop confirms real completion using TopUpGo.
- Keep the existing production database and historical salary entries untouched.
- Do not deploy this branch without UAT. No production ledger mutation is authorised as part of this patch.
- Preserve management's legacy top-up history / payment reconciliation, including existing deductions.

## Source inspection (read-only)
- Kedai `OPR/KedaiRuncit.html` previously exposed `Owner.tuOne` in the pending TOP UP row, which led to `shop_owner_topup_done` (separate from TopUpGo).
- TopUpGo `OPR/TopUpGo.html` uses `topupgo_v1({action:'done'})`, whose existing database function updates the phone shop job, prepaid balance via its ledger and—when the salary month is open—the linked Kedai/Salary entries in one database transaction.
- `topupgo_v1({action:'read'})` auto-queues eligible requests. A queued job has the same `request_id` as Kedai.
- `shop_owner_topup_done` already rejects a request actively queued to TopUpGo, but the user-visible parallel confirmation button caused uncertainty.
- TopUpGo sync failure had been swallowed as `null`, leaving no user-visible indication.

## Patch implemented — HTML only
- Added `TopUpGo.html` navigation from management's TOP UP view, leaving the screen otherwise unchanged.
- Removed the row-level manual success confirmation button from regular pending TOP UP rows.
- Show queued/pending/completed/cancelled status using the existing linked `request_id`.
- Surface TopUpGo read failure visibly; no fallback silent success action.
- Revised outdated explanatory text to direct real completion to TopUpGo.
- Left the historical salary/payments correction and reconciliation mechanisms intact.

## Static checks completed
- TopUpGo navigation exists: PASS.
- Row-level normal manual success button is absent: PASS.
- Sync error message exists: PASS.
- Job map keyed by Kedai request_id exists: PASS.
- Legacy payment correction controls remain: PASS.
- Existing data RPC functions were not modified: PASS.

## Required anonymous transaction UAT — NOT YET VERIFIED
1. Normal TOP UP: one Kedai request → TopUpGo pending → shop Done → one fund debit, one Kedai confirmation, one lawful Salary deduction.
2. Double-click / RPC retry: one transaction, no duplicate salary, no negative or duplicate fund impact.
3. Failed top-up or cancelled request: no salary debit and no TopUpGo spent balance.
4. Network error / reload: show sync warning; recover without duplicate request.
5. Old already-deducted salary entry: no second deduction; preserve old payment reconciliation.
6. Closed salary month: job remains auditable; handle waiting reconciliation correctly; do not silently represent it as fully deducted.
7. Cross-month and multiple prepaid top-ups: accounting roll-forward matches.
8. Phone / amount edits after queue: reject stale completion and show corrected status.
9. Worker SIM purchases: preserve separate SIM flow, its telco and worker fields.
10. UI tests on mobile Chinese/English and phone shop link.

## Important follow-up
Database review revealed that TopUpGo success can mark a job DONE even when `salary_month_locked` prevents linked Kedai/Salary confirmation. The app exposes `kedai_status`, but any final cutover must explicitly test and reconcile this outstanding case. This patch does not silently change that financial rule.

**Release status: HOLD.** No live database acceptance, no deployment.
