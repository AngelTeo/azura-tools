# Kedai Runcit v142 consolidated editing candidate
Baseline: v141 / 41685614f4487b07869fca9537ba2a2cd7b415e0. No production deployment or database writes.
## Shared invariants
- One history Edit entry; actual procurement, payment, and delivery/expense are separate facts.
- Financial corrections modify the original linked records atomically, with before/after history, not new purchases.
- Correct purchase cost independently of worker selling price and actual payment. For current direct full-payment-only path, require actual payment total to equal purchase total; partial/unpaid direct purchases remain pending an explicit supplier-liability path rather than inventing a payment.
- Used stock correction: new original quantity >= issued + reserved; physical on hand = corrected original - issued (only if no adjustments/reversals and all allocations reconcile); issued quantities and actual delivery dates are unchanged.
- Reimbursement/refund/locked month and original protected salary records must not be overwritten. Actual return/refund is not a data-entry correction.
- Do not require ordinary leader acknowledgement; preserve genuine reported issues.
- Shared expenses retain actual attendance half-month rule and locked-month roster snapshot.
- No production transaction tests; no production deployment until isolated end-to-end tests and regression checks.
## Issue register
| ID | Candidate status | Scope and remaining work |
|---|---|---|
| E01 | A01 candidate, partial | Delivered ordinary FARM single-payment cost/amount/date; keep quantities/spec fixed, retain existing personal/shared/food payer-only until respective links tested. |
| E02 | A02 candidate, partial | Simple used stock with consistent issued FARM costs; other delivered categories, adjustments, returns and split arrivals remain guarded. |
| E03 | B01 candidate, partial | Single fully paid grouped receipt: correct payer/date without touching item costs or allocations after delivery. Group cost/quantity and multiple-payment corrections remain pending. |
| E04 | A01 candidate | Server historical batch/group route independent of current stock; test zero stock and nonstock receipt route. |
| E05 | Pending | Old manual closure / acknowledged delivery corrections; preserve actual acknowledgement, no new expense. |
| E06 | B01 candidate | Accounts uses original direct request from server money response for completed purchases, including Petty Cash. Existing warehouse routes retained. |
| E07 | Pending | Actual selling price correction with salary link and authorisation; preserve purchase and payment. |
| E08 | Pending | Shared/food delivery correction and grouped expenses. |
| E09 | Pending | Top-up historical correction; retain actual successful recharge. |
| E10 | Pending | Unified correction history incl. request/catalogue/special flows. |
| E11 | Pending | Medical expense edits, company/worker borne. |
| E12 | Pending | Completed recharge detail correction. |
| E13 | B02 candidate, partial | Correct supplier payment payer/date/reference in both accounts and supplier statement, keeping amount equal to actual successful top-ups. Wrong top-up amount, payment allocation changes, and actual refund remain pending. |
| E14 | Pending | Phone quote, purchase, instalment and post-delivery corrections. |
| E15 | Pending | Shared cost and actual-attendance half-month allocation consistency. |
| E16 | Pending | Old void paths versus payment and actual-return rules. |
| E17 | A01 candidate | Remove mandatory receipt count on month overview / shopping cards. |
| E18 | A01 candidate | Include reported issue even after all goods separately acknowledged; validate monthly salary-linked scope. |
| E19 | Pending | Persist medical operation retry and verify idempotency across reload/login. |
## Evidence
- A01: 15 extracted actual frontend function checks passed.
- A02: 11 extracted frontend checks passed after A02 UI integration.
- B01/B02: 19 extracted frontend checks passed, including receipt payment-only, actual supplier payment, reimbursement allocation cap, and direct payment history routing. Total cumulative source checks: 45 (not unique end-to-end cases).
- B01 also adds a reimbursement chronological guard: correction cannot reorder other dated reimbursements on the same advance; original allocation amount bounds remain in force. No real reimbursement transaction tested.
- SQL files and rollback definitions are version-guarded draft migrations; not compiled or applied in a real database yet.
- All tests so far source-level or simulated. No authenticated browser, cross-device, or real cloud transaction claims.
## Next release gate
Complete remaining candidate work, apply migration series on isolated database (no production records), seed fake records, test all eligible and ineligible paths, repeat submission and stale token, refresh/relogin, verify unchanged financial/salary/stock invariants, and compare existing features. Keep production at v141 until passing.