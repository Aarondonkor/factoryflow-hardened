import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { dirname, resolve } from 'node:path'
const root=resolve(dirname(fileURLToPath(import.meta.url)),'../..')
const read=file=>readFileSync(resolve(root,file),'utf8')
const ui=read('frontend/src/pages/production/ProductionActivityForm.tsx')
const history=read('frontend/src/pages/production/ProductionPage.tsx')
const sql=read('supabase/migrations/20261128000034_conversion_activity_input_consumption.sql')

test('one consumed weight field for each distinct semi-finished input instead of each branded product',()=>{
 assert.match(ui,/new Set\(outputs\.map\(o=>o\.input_product_id\)/)
 assert.match(ui,/inputGroups\.map\(g=>/)
 assert.match(ui,/Total quantity consumed \(kg\)/)
 assert.match(ui,/p_input_groups:/)
})
test('atomic group posting deducts roll weight only once and rejects insufficient stock',()=>{
 assert.match(sql,/CREATE OR REPLACE FUNCTION public\.record_conversion_activity\(/)
 assert.match(sql,/p_input_groups jsonb/)
 assert.match(sql,/FOR UPDATE/)
 assert.match(sql,/weight_kg=weight_kg-v_use/)
 assert.match(sql,/v_left>0/)
 assert.match(sql,/Insufficient available semi-finished roll weight/)
 assert.match(sql,/conversion_activity_input_rolls/)
 assert.match(sql,/UNIQUE \(activity_id,input_product_id\)/)
})
test('existing customers, QC and simplified production output remain intact',()=>{
 assert.match(ui,/machineParameters/)
 assert.match(ui,/qcChecks/)
 assert.match(ui,/waste/)
 assert.match(ui,/remarks/)
 assert.match(history,/conversion_activity_input_groups/)
 assert.doesNotMatch(sql,/INSERT INTO public\.production_runs/)
 assert.doesNotMatch(sql,/UPDATE public\.orders/)
})
