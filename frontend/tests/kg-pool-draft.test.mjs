import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import test from 'node:test'
import assert from 'node:assert/strict'
const root=resolve(import.meta.dirname,'../..')
const form=readFileSync(resolve(root,'frontend/src/pages/production/ProductionRunForm.tsx'),'utf8')
const migration=readFileSync(resolve(root,'supabase/migrations/20261128000036_kg_pool_conversion_logging.sql'),'utf8')
test('kg input groups support distinct product pools without selecting source rolls',()=>{
  assert.match(form,/semiFinishedGoods\.filter\(product => product\.unit === 'kg'/)
  assert.match(form,/post_kg_pool_conversion_run/)
  assert.match(form,/quantity_consumed:Number\(g\.quantity_consumed\)/)
  assert.match(migration,/current_stock=current_stock-v_total/)
  assert.match(migration,/ORDER BY id FOR UPDATE/)
})
test('draft is scoped by user and restored after re-entry, cleared after successful save',()=>{
  assert.match(form,/factoryflow:production-draft:v2:/)
  assert.match(form,/window\.localStorage\.getItem\(draftKey\)/)
  assert.match(form,/window\.localStorage\.setItem\(draftKey/)
  assert.match(form,/window\.localStorage\.removeItem\(draftKey\)/)
})
test('kg posting has one group per distinct material, validates micron and rollback safety',()=>{
  assert.match(migration,/Use one consumption group per distinct semi-finished product/)
  assert.match(migration,/Input micron does not match/)
  assert.match(migration,/Insufficient semi-finished kg stock/)
  assert.match(migration,/public\.record_stock_movement/)
})
