# FactoryFlow: source files already contain production reconciliation

Verified using `factoryflow-production-latest.zip` uploaded November 28, 2026:
- `frontend/src/pages/production/ProductionRunForm.tsx` text matches the earlier `reference-updated` release exactly.
- `frontend/src/pages/production/ProductionPage.tsx` text matches the earlier `reference-updated` release exactly.
- Differences in file byte lengths result from CRLF versus LF line endings only.

**Do not apply either patch or overwrite the production form/page.**

This verification bundle carries **only** migration 035 and its test, for use **if not already present** in your checkout. Inspect an existing migration before replacing anything.

PowerShell from repository root:

```powershell
Test-Path .\supabase\migrations\20261128000035_conversion_material_balance.sql
Test-Path .\frontend\tests\production-material-reconciliation.test.mjs
```

If files are missing, copy the two included files to their respective paths. If they already exist, compare contents rather than overwriting. Check changes:

```powershell
cd frontend
npm.cmd run check
cd ..
npx.cmd supabase migration list --remote
npx.cmd supabase db push --remote --dry-run
```

Migrations 032 through 034 must be reconciled with remote history before 035. Test 035 on a staging database and backup production before deploying it. Live SQL integration and end-to-end customer purchasing remain unverified.
