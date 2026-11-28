# FactoryFlow Hardened — Customer purchases, complaints, simplified conversion logs

**Target:** `Aarondonkor/factoryflow-hardened`, Supabase project `dsnqcexijpcvckdcfser`.

## Scope and important accounting behavior

- Customer production requests have been **disabled**. Existing made-to-order orders and deposits stay in the database, visible in order history, so finance and fulfillment records are preserved.
- Customers can view their branded products and available stock, purchase **physical rolls already available** and other listed products, view their orders and recorded transactions, and submit complaints.
- An administrator can view all complaints, respond, and mark them **Addressed**. The customer can see the response and status.
- The new production logging screen records outputs and their semi-finished input *product identities*, machine parameters, quality control results, **overall waste**, and remarks. It has no per-product or shared quantity-consumed field.
- **IMPORTANT:** The simplified operational production log **does not post inventory balances or physical rolls**. Omitting quantity consumed makes automatic stock deduction impossible to do accurately. Historical inventory-posting runs remain intact. Inventory adjustments or new finished-roll registration must still be performed through separately measured and approved inventory workflows. Do not assume logging creates stock.

## Apply to existing repository without losing newer changes

1. Back up the repository, and review `git status --short` before editing.
2. This package includes `FACTORYFLOW_CUSTOMER_COMPLAINTS_SIMPLIFIED_PRODUCTION.patch`, a unified diff against the 15 November customer portal and the **actual 27 November production files** you uploaded. Do **not** force the patch if your latest GitHub checkout has further changes (e.g. Finance route/sidebar).
3. Review and merge the updated files from `reference-files/` when `git apply --check` fails, especially `frontend/src/App.tsx` and `frontend/src/components/layout/Sidebar.tsx`. Only add the complaints route and menu entry; **preserve your Finance route/menu** and other newer modules.
4. Copy the new files under `new-files/` into their matching root-relative locations. Copy the new migration **before** deploying frontend changes.
5. Replace `frontend/tests/customer-production-preorders.test.mjs` with the supplied updated test; the former test asserted the retired preorder behavior.

## Suggested sequence (PowerShell, from repo root)

```powershell
cd C:\Users\sally\Projects\factoryflow-hardened-git
# Save a copy of uncommitted changes first
$backup = "$HOME\Downloads\factoryflow-before-033.patch"
git diff > $backup
# After examining/extracting patch:
git apply --check .\FACTORYFLOW_CUSTOMER_COMPLAINTS_SIMPLIFIED_PRODUCTION.patch
# Only if check passes:
git apply .\FACTORYFLOW_CUSTOMER_COMPLAINTS_SIMPLIFIED_PRODUCTION.patch
# Copy new-files/ and review code.
npx.cmd supabase db push --remote --dry-run
# Confirm only expected migration(s), including 20261128000033, are pending.
# Apply after testing in a staging Supabase project:
npx.cmd supabase db push --remote
cd frontend
npm.cmd ci --include=dev
npm.cmd run check
cd ..
git status --short
git diff --check
# Stage only the reviewed changed/new source files, the migration and updated test.
git commit -m "Retire customer roll preorders and add complaints and simplified production logs"
git push origin main
```

### New files

- `frontend/src/pages/customer/CustomerComplaints.tsx`
- `frontend/src/pages/admin/AdminComplaintsPage.tsx`
- `frontend/src/pages/production/ProductionActivityForm.tsx`
- `supabase/migrations/20261128000033_customer_complaints_and_simplified_production_logs.sql`

### Updated files

- `frontend/src/pages/customer/CustomerPortalPage.tsx`
- `frontend/src/pages/customer/CustomerStockPage.tsx`
- `frontend/src/pages/production/ProductionPage.tsx`
- `frontend/src/App.tsx`
- `frontend/src/components/layout/Sidebar.tsx`
- `frontend/tests/customer-production-preorders.test.mjs`

## Required staging acceptance checks

1. Customer (approved): sees only branded stock; can purchase physically available rolls, and sees orders and payment history.
2. No online production request button; call the old `customer_request_production_order` RPC with an authenticated test customer and confirm it is denied. Existing made-to-order orders remain viewable.
3. Customer submits complaint; another customer's session cannot see it; unauthorized users cannot change its status.
4. Admin sees complaint and submits a response; complaint changes to Addressed and customer sees the response. Non-admin users cannot address complaints.
5. Production supervisor can log a 40µ semi-finished input mapped to two 40µ finished branded products, machine parameters, QC, total waste, remarks. No consumption allocation requested.
6. Verify logging does not change `finished_goods.current_stock`, `product_rolls`, or `stock_movements`; handle stock posting through the separate inventory workflow.
7. Verify earlier production history, Paystack, accounting/finance sidebar link, employee codes and rejected-customer controls still function.

## Verification

27 source-level regression tests passed against the assembled source. Full TypeScript/ESLint/Vite validation could not be completed in the sandbox because installing Node dependencies timed out. The database migration has not been executed against Supabase; perform staging tests before using this with operational records.
