# Made-to-order flow: order first, confirm, 50% deposit, then production

## New flow

1. Customer sends a production request (My Stock > Request Production). Only for their own branded roll that has no stock. Minimum 5 rolls. No payment yet.
2. Admin or sales staff clicks **Confirm** (no money needed). The customer gets a notification telling them to pay the 50% deposit.
3. Customer pays **at least 50%** (Paystack, from My Orders > View > Pay 50% Deposit). Staff can also record a cash or transfer payment.
4. That payment **validates** the order: status changes from Confirmed to **In Production**, and the customer is notified.
5. Production page > Production Runs shows **Orders to produce** (rolls and kg per product, per order).
6. After production, Sales > **Allocate Rolls**, then Dispatch, then the customer pays the balance.

Rules enforced in the database (cannot be bypassed from the browser):
- Payment before confirmation is rejected (Paystack and manual).
- Rolls cannot be allocated, and the order cannot be dispatched, until the deposit is paid.
- The old "5 rolls without payment" exception is removed: every production order needs 50%.
- Orders already confirmed with their deposit paid (old flow) move to In Production automatically when this migration runs.

## Also in this release

- Forgot password: "Forgot password?" on the sign-in page and a `/reset-password` page. In Supabase > Authentication > URL Configuration, add `https://YOUR-SITE/reset-password` to Redirect URLs, and set up SMTP for reliable emails.
- Production run detail: **View** button on every run (View details on phones) opens outputs with individual rolls, inputs, settings, QC and remarks.
- Fix: migration `20261125000031_finance_reporting.sql` used `::date day` without `AS`, which fails on a fresh database. Fixed with `AS day`. Already-applied databases are not affected.

## Install (from the repository root, in this order)

```powershell
npx.cmd supabase migration list --remote
npx.cmd supabase db push --remote --dry-run     # expect only 20261223000037
npx.cmd supabase db push --remote
npx.cmd supabase functions deploy paystack-payment --project-ref dsnqcexijpcvckdcfser
cd frontend
npm.cmd ci --include=dev
npm.cmd run check
cd ..
git add frontend supabase CONFIRM_THEN_DEPOSIT_DEPLOYMENT.md
git commit -m "Confirm-then-deposit production orders, forgot password, run detail"
git push origin main
```

Run the migration BEFORE the website deploys. The new screens call functions created by migration 037.

## Test once after deploying

1. As a customer with an out-of-stock branded roll: Request Production for 10 rolls. Status Pending, no payment button.
2. As admin: Confirm. Customer sees "Pay 50% Deposit".
3. Customer pays the deposit. Status becomes In Production and the order appears under Orders to produce.
4. Try Allocate Rolls on a second, unpaid order: it must be refused.

Tested on a clean PostgreSQL 16: all 37 migrations apply; request, confirm, early-payment rejection, partial then full deposit, validation, queue, allocation, dispatch and balance all behave as above. Not tested: a real Paystack payment, real emails, a real browser.
