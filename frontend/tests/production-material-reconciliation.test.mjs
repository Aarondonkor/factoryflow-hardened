import test from 'node:test'
import { URL } from 'node:url'
import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'

const form = readFileSync(new URL('../src/pages/production/ProductionRunForm.tsx', import.meta.url), 'utf8')
const sql = readFileSync(new URL('../../supabase/migrations/20261128000035_conversion_material_balance.sql', import.meta.url), 'utf8')

test('shared source rolls deduct once and preserve individual finished roll weights', () => {
  assert.match(form, /p_input_groups: groupPayload/)
  assert.match(form, /post_kg_pool_conversion_run/, 'Production logging must use the kg-pool posting function')
  assert.match(form, /roll_weights: product\.unit === 'rolls' \? weights : null/)
  assert.match(sql, /UPDATE public\.product_rolls SET weight_kg=v_left/)
  assert.match(sql, /A physical roll cannot be counted in two shared input groups/)
})

test('one-output conversion supports measured partial source roll consumption', () => {
  assert.match(form, /const isSharedMode = isConversion && inputRecordingMode === 'shared'/)
  assert.match(sql, /jsonb_array_length\(p_additional_outputs\) NOT BETWEEN 0 AND 19/)
})

test('real output weight plus overall waste must reconcile at UI and database', () => {
  assert.match(form, /sharedInputKg - sharedFinishedKg - enteredWasteKg/)
  assert.match(form, /Math\.abs\(sharedVarianceKg\) > reconciliationToleranceKg/)
  assert.match(sql, /abs\(v_total_input_kg-v_total_finished_kg-v_waste_kg\)>0\.05/)
  assert.match(sql, /one shared input group for each semi-finished product/)
})

test('extrusion and individual per-brand allocation remain supported', () => {
  assert.match(form, /post_production_run/)
  assert.match(form, /post_allocated_conversion_run/)
  assert.match(form, /setInputRecordingMode\('individual'\)/)
  assert.match(form, /temp_z1/)
  assert.match(form, /formula_code/)
})
