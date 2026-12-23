import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { dirname, resolve } from 'node:path'
const root=resolve(dirname(fileURLToPath(import.meta.url)),'../..')
const read=path=>readFileSync(resolve(root,path),'utf8')
const migration=read('supabase/migrations/20261128000033_customer_complaints_and_simplified_production_logs.sql')
const portal=read('frontend/src/pages/customer/CustomerPortalPage.tsx')
const stock=read('frontend/src/pages/customer/CustomerStockPage.tsx')
const complaints=read('frontend/src/pages/customer/CustomerComplaints.tsx')
const admin=read('frontend/src/pages/admin/AdminComplaintsPage.tsx')
const prod=read('frontend/src/pages/production/ProductionActivityForm.tsx')

test('customer sees available branded stock, buys existing rolls, and can request production when out of stock',()=>{
 assert.match(portal,/supabase\.rpc\('customer_available_stock'\)/)
 assert.match(portal,/save_customer_order/)
 assert.match(portal,/selectedRollIds/)
 assert.match(stock,/customer_request_production_order/)
 assert.match(stock,/Request Production/)
 // no payment is taken at request time: payment only follows factory confirmation
 assert.doesNotMatch(stock,/startVerifiedCheckout/)
})
test('033 disabled the old RPC without deleting orders; 037 re-enables it under the confirm-then-deposit flow',()=>{
 assert.match(migration,/CREATE OR REPLACE FUNCTION public\.customer_request_production_order/)
 assert.match(migration,/REVOKE ALL ON FUNCTION public\.customer_request_production_order/)
 assert.doesNotMatch(migration,/DELETE FROM public\.orders/)
 assert.match(portal,/My Orders/)
})
test('customer complaints are company-scoped; admin can resolve with response',()=>{
 assert.match(migration,/owner_profile_id=auth\.uid\(\)/)
 assert.match(migration,/customer_submit_complaint/)
 assert.match(migration,/admin_address_customer_complaint/)
 assert.match(migration,/status='addressed'/)
 assert.match(complaints,/Submit Complaint/)
 assert.match(admin,/Mark as Addressed/)
 assert.match(portal,/label: 'Transactions'/)
})
test('conversion logs record one consumed total per distinct semi-finished material, not per brand',()=>{
 assert.match(prod,/finished_good_id/)
 assert.match(prod,/input_product_id/)
 assert.match(prod,/machineParameters/)
 assert.match(prod,/qcStatus/)
 assert.match(prod,/waste/)
 assert.match(prod,/remarks/)
 assert.match(prod,/inputGroups/)
 assert.match(prod,/p_input_groups/)
 assert.match(prod,/Total quantity consumed \(kg\)/)
 assert.doesNotMatch(prod,/input_quantity_consumed/)
 assert.match(migration,/record_conversion_activity/)
 assert.doesNotMatch(migration,/INSERT INTO public\.stock_movements/)
})
