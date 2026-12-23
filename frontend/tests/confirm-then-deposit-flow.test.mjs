import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { dirname, resolve } from 'node:path'
const root=resolve(dirname(fileURLToPath(import.meta.url)),'../..')
const read=p=>readFileSync(resolve(root,p),'utf8')
const mig=read('supabase/migrations/20261223000037_confirm_then_deposit_production_orders.sql')
const fn=read('supabase/functions/paystack-payment/index.ts')
const sales=read('frontend/src/pages/sales/SalesPage.tsx')
const modal=read('frontend/src/components/orders/OrderDetailModal.tsx')
const stock=read('frontend/src/pages/customer/CustomerStockPage.tsx')
const prod=read('frontend/src/pages/production/ProductionPage.tsx')
const login=read('frontend/src/pages/LoginPage.tsx')
const app=read('frontend/src/App.tsx')

test('database: deposit is always 50% and is not required to confirm',()=>{
 assert.match(mig,/deposit_required=CEIL\(o\.total\*50\)\/100/)
 assert.doesNotMatch(mig,/p_roll_count>5 THEN/)
 assert.doesNotMatch(mig,/before confirming this production order/)
})
test('database: payment validates a confirmed order into production; deposits only after confirmation',()=>{
 assert.match(mig,/status='confirmed'/)
 assert.match(mig,/'in_production'::order_status/)
 assert.match(mig,/status IN \('pending','cancelled'\)/)
 assert.match(mig,/production_queue/)
 assert.match(mig,/status<>'in_production'/) // allocation needs a validated order
})
test('edge function: deposit checkout is server-priced and only for confirmed orders',()=>{
 assert.match(fn,/order\.status==='pending'/)
 assert.match(fn,/order\.status === 'confirmed'/)
 assert.match(fn,/Order must be confirmed before payment/)
})
test('screens: confirm never needs money; customer pays deposit after confirmation; staff see the queue',()=>{
 assert.doesNotMatch(sales,/Deposit Required/)
 assert.match(modal,/order\.status==='confirmed'/)
 assert.match(stock,/After we confirm this order/)
 assert.match(prod,/Orders to produce/)
 assert.match(prod,/ProductionRunDetailModal/)
})
test('forgot password flow is wired',()=>{
 assert.match(login,/Forgot password\?/)
 assert.match(app,/\/reset-password/)
})
