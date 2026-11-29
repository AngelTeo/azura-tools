# Kedai Runcit — final acceptance: warehouse refund / lock gate

Baseline: v135, 2026-11-29. Approved rules remain unchanged.
This is a regression contract, NOT a report that the following transactions passed.
Use an isolated test database with fictitious records. Do not run destructive
transaction fixtures against production. Preserve all existing safeguards until
integration tests pass. A refund is not a stock return.

## Expected examples (RM)

| Case | Original payment | Previously reimbursed | Actual refund | Recipient | Remaining reimbursement | Due back to company |
|---|---:|---:|---:|---|---:|---:|
| A | 100 | 0 | 20 | PAYER | 80 | 0 |
| B | 100 | 0 | 20 | COMPANY | 100 | 0 |
| C | 100 | 60 | 20 | PAYER | 20 | 0 |
| D | 100 | 60 | 50 | PAYER | 0 | 10 |
| E | 100 | 100 | 20 | PAYER | 0 | 20 |
| F | 100 | 100 | 20 | COMPANY | 0 | 0 |
| G (company-paid) | 100 | 0 | 20 | COMPANY | 0 | 0 |

For every actual refund, original gross payment and past reimbursements remain
unchanged. Net paid decreases by actual refund exactly once. Company receipt
does not reduce the original management advance. For PAYER refunds, offset
only the remaining unreimbursed balance; excess is due to the company.
A promise alone must not alter actual receipts, stock, net payment, cost, or
reimbursement. A partial realization reduces the outstanding promise only by
the actual linked receipt. Duplicate submission must not generate another entry.

## Warehouse classification

- Same scope as the verified original single order or whole receipt; never apply
  a single payment's full amount to each linked order.
- A RM20 price rebate on an original RM100 receipt split RM60/RM40 across two
  products reduces adjusted batch costs by RM12/RM8 if the verified scope is
  the whole receipt. Preserve original unit costs and physical quantities.
- A RM20 verified overpayment return does not reduce acquisition cost.
- Mixed refund: RM12 rebate + RM8 overpayment; only RM12 reduces acquisition
  cost. Exact allocation sums must equal actual components. No negative costs.
- Reject duplicate allocations, excessive amounts, invalid scope and stale forms.
- Unclassified actual refund must be visible as pending; must not prompt a
  duplicate supplier payment or pretend allocation is complete.
- Verify partial and multiple reimbursements plus remittance of excess refund;
  reject stale expected balance. Check original payments and audit trail.

## Lock and delivery

- Test an unlocked month and a locked month in isolated environment.
- Verify existing payroll deductions and locked recipient lists cannot be
  overwritten through purchase/delivery correction or return.
- Confirm return of actual stock restores physical stock exactly once and
  reverses eligible original expense, not the purchase payment.
- Release of undelivered reservation changes reserved/available, not physical
  stock or salary. Repeat operation must be idempotent.
- Test worker cash separately. Do not silently reverse a cash receipt.
- Verify all prior v134 read-only checks remain zero, and perform mobile
  management/leader end-to-end acceptance before declaring stable.

## Current boundary

v135 changes only display of actual refund recipient and restricted-case
guidance. Warehouse expanded refund routes are still blocked in the existing
frontend/backend. The production environment currently has no locked salary
months or real warehouse refund records; empty-record checks are not evidence
of integration success. Prior production transaction test was blocked by the
tool safety check. No attempt should be made to bypass it.
