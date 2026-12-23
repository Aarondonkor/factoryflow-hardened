import { useCallback, useEffect, useState } from 'react'
import { supabase } from '@/lib/supabase'
import { useAutoRefresh } from '@/hooks/useAutoRefresh'
import { useAuthStore } from '@/stores/authStore'
import { useToastStore } from '@/stores/toastStore'
import type { ProductionRun, MachineDowntime, Machine, FinishedGood, RawMaterial } from '@/types/database'
import { formatDate, formatNumber, SHIFT_LABELS } from '@/lib/format'
import { Card, StatCard } from '@/components/ui/Card'
import { Button } from '@/components/ui/Button'
import { ResponsiveTable, TableRow } from '@/components/ui/Table'
import { LoadingSpinner } from '@/components/ui/LoadingSpinner'
import { PageTabs } from '@/components/ui/PageTabs'
import { ProductionRunForm } from './ProductionRunForm'
import { DowntimeForm } from './DowntimeForm'
import { ProductionRunDetailModal } from './ProductionRunDetailModal'

interface QueueRow {
  order_id: string; order_number: string; customer_name: string; product_name: string; finished_good_id: string
  rolls_requested: number; target_kg: number; micron: number | null; delivery_date: string | null
  validated_at: string | null; rolls_allocated: number
}

type Tab = 'runs' | 'activity' | 'downtime' | 'summary'

export function ProductionPage() {
  const [tab, setTab] = useState<Tab>('runs')
  const [runs, setRuns] = useState<ProductionRun[]>([])
  const [activity,setActivity]=useState<{id:string;run_date:string;operator_name:string;waste_kg:number;machine_parameters:string|null;qc_status:string;qc_checks:string|null;remarks:string|null;machines:{name:string}|null;conversion_activity_outputs:{finished_goods:{product_name:string}|null;input_product:{product_name:string}|null}[];conversion_activity_input_groups:{id:string;consumed_weight_kg:number;input_product:{product_name:string}|null;conversion_activity_input_rolls:{consumed_weight_kg:number;product_rolls:{roll_no:number}|null}[]}[]}[]>([])
  const [downtimes, setDowntimes] = useState<MachineDowntime[]>([])
  const [machines, setMachines] = useState<Machine[]>([])
  const [rawMaterials, setRawMaterials] = useState<RawMaterial[]>([])
  const [finishedGoods, setFinishedGoods] = useState<FinishedGood[]>([])
  const [loading, setLoading] = useState(true)
  const [fetchError,setFetchError] = useState<string | null>(null)
  const [showRunForm, setShowRunForm] = useState(false)
  const [showDowntimeForm, setShowDowntimeForm] = useState(false)
  const [detailRun, setDetailRun] = useState<ProductionRun | null>(null)
  const [queue, setQueue] = useState<QueueRow[]>([])

  const canWrite = useAuthStore((s) => s.hasRole('admin', 'production_supervisor'))
  const addToast = useToastStore((s) => s.addToast)

const fetchData = useCallback(async (silent = false) => {
    if (!silent) setLoading(true)
    const [runsRes, dtRes, machRes, finRes, activityRes, rawRes] = await Promise.all([
      supabase
        .from('production_runs')
        .select(
          '*, machines(machine_code, name, stage), finished_goods:finished_goods!production_runs_finished_good_id_fkey(product_name, stage), input_product:finished_goods!production_runs_input_product_id_fkey(product_name), production_run_materials(quantity_kg, raw_materials(name)), production_run_additional_outputs(id, output_quantity, output_unit, roll_weights, batch_id, input_product_id, input_quantity_consumed, input_product:finished_goods!production_run_additional_outputs_input_product_id_fkey(product_name,unit), finished_goods:finished_goods!production_run_additional_outputs_finished_good_id_fkey(product_name,stage)), production_run_roll_allocations(input_roll_id,consumed_weight_kg,production_output_id,product_rolls:product_rolls!production_run_roll_allocations_input_roll_id_fkey(roll_no)), production_run_input_groups(id,input_product_id,consumed_weight_kg,input_product:finished_goods!production_run_input_groups_input_product_id_fkey(product_name),production_run_input_group_outputs(production_output_id),production_run_input_group_rolls(input_roll_id,consumed_weight_kg,product_rolls:product_rolls!production_run_input_group_rolls_input_roll_id_fkey(roll_no)))'
        )
        .order('run_date', { ascending: false })
        .limit(50),
      supabase
        .from('machine_downtime')
        .select('*, machines(machine_code, name)')
        .order('start_time', { ascending: false })
        .limit(50),
      supabase.from('machines').select('*').eq('is_active', true),
      supabase.from('finished_goods').select('*').order('product_name'),
      supabase.from('conversion_activity_logs').select('id,run_date,operator_name,waste_kg,machine_parameters,qc_status,qc_checks,remarks,machines(name),conversion_activity_outputs(finished_goods:finished_goods!conversion_activity_outputs_finished_good_id_fkey(product_name),input_product:finished_goods!conversion_activity_outputs_input_product_id_fkey(product_name)),conversion_activity_input_groups(id,consumed_weight_kg,input_product:finished_goods!conversion_activity_input_groups_input_product_id_fkey(product_name),conversion_activity_input_rolls(consumed_weight_kg,product_rolls:product_rolls!conversion_activity_input_rolls_input_roll_id_fkey(roll_no)))').order('run_date',{ascending:false}).limit(100),
      supabase.from('raw_materials').select('*').order('name').limit(500),
    ])

    const failed=[runsRes,dtRes,machRes,finRes,activityRes,rawRes].find(r=>r.error)
    if(failed?.error) {
      setFetchError(failed.error.message)
      if(!silent) setLoading(false)
      return
    }
    setFetchError(null)
    setRuns(runsRes.data || [])
    setActivity((activityRes.data || []) as unknown as typeof activity)
    setDowntimes(dtRes.data || [])
    setMachines(machRes.data || [])
    setRawMaterials(rawRes.data || [])
    // Orders customers have placed, the factory confirmed and the 50% deposit validated. Optional: ignore if unavailable.
    const queueRes = await supabase.rpc('production_queue')
    if (!queueRes.error) setQueue((queueRes.data || []) as QueueRow[])
    setFinishedGoods(finRes.data || [])
    if (!silent) setLoading(false)
  }, [])

  useEffect(() => {
  fetchData()
}, [fetchData])

  useAutoRefresh(() => fetchData(true), 60000)

  const extrusionRuns=runs.filter(r=>(r.machines as Machine)?.stage === 'extrusion')
  const totalOutputKg=extrusionRuns.reduce((sum,r)=>sum + (r.output_unit==='kg'
    ? r.output_quantity : (r.roll_weights||[]).reduce((s,kg)=>s+kg,0)) +
    (r.production_run_additional_outputs||[]).reduce((s,o)=>s+(o.output_unit==='kg'
      ? o.output_quantity : (o.roll_weights||[]).reduce((n,w)=>n+w,0)),0),0)
  const totalRolls=runs.reduce((sum,r)=>sum + (r.output_unit==='rolls'?r.output_quantity:0) +
    (r.production_run_additional_outputs||[]).reduce((s,o)=>s+(o.output_unit==='rolls'?o.output_quantity:0),0),0)
  const totalWaste=extrusionRuns.reduce((sum,r)=>sum+r.waste_quantity,0)
  const totalInput=extrusionRuns.reduce((sum,r)=>sum+(r.production_run_materials||[]).reduce((s,m)=>s+m.quantity_kg,0),0)
  const yieldPercent=totalInput>0?totalOutputKg*100/totalInput:0
  const wastePercent=totalInput>0?totalWaste*100/totalInput:0
  const totalDowntimeHours = downtimes.reduce(
    (sum, d) => sum + (d.duration_minutes || 0) / 60,
    0
  )

  const tabs = [
    { id: 'runs' as const, label: 'Production Runs' },
    { id: 'activity' as const, label: 'Earlier Activity Logs' },
    { id: 'downtime' as const, label: 'Downtime Log' },
    { id: 'summary' as const, label: 'Summary' },
  ]

  if (loading) return <LoadingSpinner className="py-20" />
  if (fetchError) return <Card title="Production unavailable"><p role="alert" className="text-red-700">{fetchError}</p><Button onClick={()=>fetchData()}>Retry</Button></Card>

  return (
    <div className="page-shell space-y-6">
      <div className="grid grid-cols-2 lg:grid-cols-4 gap-4">
        <StatCard label="Recent output" value={`${formatNumber(totalOutputKg)} kg`} />
        <StatCard label="Yield %" value={`${formatNumber(yieldPercent, 1)}%`} />
        <StatCard label="Waste %" value={`${formatNumber(wastePercent, 1)}%`} />
        <StatCard label="Downtime" value={`${formatNumber(totalDowntimeHours, 1)} hrs`} />
      </div>

      <p className="text-xs text-slate-500">Production and downtime figures reflect the latest 50 records, not all-time totals. {formatNumber(totalRolls,0)} individual-roll outputs are recorded in this sample. Yield is based on extrusion only.</p>
      <PageTabs
        tabs={tabs}
        active={tab}
        onChange={(id) => setTab(id as Tab)}
        action={
          canWrite && tab === 'runs' ? (
            <Button variant="secondary" onClick={() => setShowRunForm(true)}>
              + Log Production
            </Button>
          ) : canWrite && tab === 'downtime' ? (
            <Button variant="secondary" onClick={() => setShowDowntimeForm(true)}>
              + Log Downtime
            </Button>
          ) : undefined
        }
      />

      {tab === 'activity' && <Card title="Earlier Activity Logs" subtitle="Previously recorded simplified conversion logs. New extrusion and conversion runs use the detailed production form and appear under Production Runs.">
        <div className="space-y-3">{activity.length===0?<p className="text-sm text-slate-500">No production activity logs yet.</p>:activity.map(log=><div key={log.id} className="rounded-lg border p-4 space-y-2">
          <p className="font-semibold">{formatDate(log.run_date)} · {log.machines?.name||'Conversion machine'} · {log.operator_name}</p>
          {log.conversion_activity_outputs.map((o,i)=><p key={i} className="text-sm">{o.finished_goods?.product_name||'Finished product'} ← {o.input_product?.product_name||'Semi-finished input'}</p>)}
          {log.conversion_activity_input_groups?.map(g=><p key={g.id} className="text-sm font-medium">Consumed {formatNumber(g.consumed_weight_kg)} kg of {g.input_product?.product_name||'semi-finished material'} · source rolls: {g.conversion_activity_input_rolls?.map(r=>`#${r.product_rolls?.roll_no??'?'} (${formatNumber(r.consumed_weight_kg)} kg)`).join(', ')||'Not recorded'}</p>)}
          <p className="text-sm">Machine parameters: {log.machine_parameters||'Not recorded'}</p>
          <p className="text-sm">QC: {log.qc_status} · {log.qc_checks||'No notes'}</p>
          <p className="text-sm">Overall waste: {formatNumber(log.waste_kg)} kg</p>
          <p className="text-sm">Remarks: {log.remarks||'None'}</p>
        </div>)}</div>
      </Card>}

      {tab === 'runs' && queue.length > 0 && (
        <Card title="Orders to produce" subtitle="Customer orders confirmed by the factory with the 50% deposit paid. Produce these.">
          <div className="space-y-2">
            {Object.values(queue.reduce<Record<string, { name: string; rolls: number; kg: number }>>((acc, q) => {
              const a = acc[q.finished_good_id] || (acc[q.finished_good_id] = { name: q.product_name, rolls: 0, kg: 0 })
              a.rolls += q.rolls_requested - q.rolls_allocated; a.kg += Number(q.target_kg); return acc
            }, {})).map((a) => <p key={a.name} className="text-sm font-semibold text-slate-900">{a.name}: make {a.rolls} rolls (about {formatNumber(a.kg)} kg)</p>)}
            <ul className="divide-y divide-slate-100 text-sm text-slate-700">
              {queue.map((q) => <li key={q.order_id} className="flex flex-wrap justify-between gap-2 py-1.5">
                <span>{q.order_number} · {q.customer_name} · {q.product_name}{q.micron ? ` · ${q.micron} µm` : ''}</span>
                <span>{q.rolls_requested} rolls · {formatNumber(Number(q.target_kg))} kg{q.delivery_date ? ` · due ${formatDate(q.delivery_date)}` : ''}</span>
              </li>)}
            </ul>
          </div>
        </Card>
      )}

      {tab === 'runs' && (
        <Card title="Production Runs">
          <ResponsiveTable
            headers={['Date', 'Shift', 'Machine', 'Operator', 'Product', 'Output', 'Consumed', 'Waste', 'Details']}
            isEmpty={runs.length === 0}
          >
            {runs.map((r) => {
              const isConversion = (r.machines as Machine)?.stage === 'conversion'
              const materialsTotal = (r.production_run_materials || []).reduce((s, m) => s + m.quantity_kg, 0)
              const additional = r.production_run_additional_outputs || []
              const outputLines = [
                { id: r.id, name: r.finished_goods?.product_name || '—', qty: r.output_quantity, unit: r.output_unit, batch: r.batch_id },
                ...additional.map((o) => ({ id: o.id, name: o.finished_goods?.product_name || '—', qty: o.output_quantity, unit: o.output_unit, batch: o.batch_id })),
              ]
              const rollParts = r.production_run_roll_allocations || []
              const partsLabel = (outputId: string | null) => rollParts
                .filter(p => p.production_output_id === outputId)
                .map(p => `#${p.product_rolls?.roll_no ?? p.input_roll_id.slice(0,8)} (${formatNumber(p.consumed_weight_kg)} kg)`)
                .join(', ')
              const sharedLabel = (r.production_run_input_groups || []).map(group => {
                const members = (group.production_run_input_group_outputs || []).map(member =>
                  member.production_output_id == null ? outputLines[0]?.name :
                    outputLines.find(line => line.id === member.production_output_id)?.name || 'Unknown output')
                const sourceRolls = (group.production_run_input_group_rolls || []).map(roll =>
                  `#${roll.product_rolls?.roll_no ?? roll.input_roll_id.slice(0,8)} (${formatNumber(roll.consumed_weight_kg)} kg)`).join(', ')
                return `${formatNumber(group.consumed_weight_kg)} kg ${group.input_product?.product_name || 'semi-finished input'} shared by ${members.join(', ')}${sourceRolls ? ` · source rolls ${sourceRolls}` : ''}`
              }).join(' · ')
              const consumedLabel = r.input_accounting_mode === 'shared_groups'
                ? sharedLabel
                : isConversion
                ? [
                    `${formatNumber(r.input_quantity_consumed)} ${r.input_accounting_mode === 'allocated_kg' ? 'kg of' : 'units of'} ${(r.input_product as FinishedGood)?.product_name || 'input'} (primary)${partsLabel(null) ? ` · Rolls: ${partsLabel(null)}` : ''}`,
                    ...additional.map((o,i) => o.input_product_id
                      ? `${formatNumber(o.input_quantity_consumed || 0)} ${r.input_accounting_mode === 'allocated_kg' ? 'kg of' : 'units of'} ${o.input_product?.product_name || 'input'} (output ${i + 2})${partsLabel(o.id) ? ` · Rolls: ${partsLabel(o.id)}` : ''}`
                      : 'Additional output: historical input not separately recorded'),
                  ].join(' · ')
                : `${formatNumber(materialsTotal)} kg materials`
              return (
                <TableRow
                  key={r.id}
                  cells={[
                    formatDate(r.run_date),
                    SHIFT_LABELS[r.shift],
                    (r.machines as Machine)?.machine_code || '—',
                    r.operator_name,
                    outputLines.map((line, i) => <p key={line.id} className={i ? 'text-xs mt-1' : 'font-medium'}>{line.name}{line.batch ? ` · ${line.batch}` : ''}</p>),
                    outputLines.map((line, i) => <p key={line.id} className={i ? 'text-xs mt-1' : 'font-medium'}>{formatNumber(line.qty)} {line.unit}</p>),
                    consumedLabel,
                    `${formatNumber(r.waste_quantity)} kg`,
                    <Button key="v" variant="secondary" onClick={() => setDetailRun(r)}>View</Button>,
                  ]}
                  mobileCard={
                    <div className="space-y-1 text-sm">
                      <div className="flex justify-between font-medium">
                        <span>{formatDate(r.run_date)} · {SHIFT_LABELS[r.shift]}</span>
                        <span>{formatNumber(r.output_quantity)} {r.output_unit}{additional.length ? ` + ${additional.length} more` : ''}</span>
                      </div>
                      <p className="text-xs text-slate-500">
                        {(r.machines as Machine)?.name} · {r.operator_name}
                      </p>
                      <p className="text-xs text-slate-500">
                        {r.finished_goods?.product_name || '—'} {isConversion && r.input_accounting_mode !== 'shared_groups' ? `← ${(r.input_product as FinishedGood)?.product_name || 'input'}` : ''}
                      </p>
                      {r.input_accounting_mode === 'shared_groups' && <p className="text-xs text-blue-800">{sharedLabel}</p>}
                      {additional.map((o) => <p key={o.id} className="text-xs text-slate-500">
                        + {o.finished_goods?.product_name || 'Product'}: {formatNumber(o.output_quantity)} {o.output_unit}
                        {isConversion && r.input_accounting_mode !== 'shared_groups' && ` ← ${o.input_product_id
                          ? `${formatNumber(o.input_quantity_consumed || 0)} ${r.input_accounting_mode === 'allocated_kg' ? 'kg of' : 'units of'} ${o.input_product?.product_name || 'semi-finished input'}`
                          : 'historical input not recorded'}`}
                      </p>)}
                      <Button variant="secondary" className="w-full" onClick={() => setDetailRun(r)}>View details</Button>
                    </div>
                  }
                />
              )
            })}
          </ResponsiveTable>
        </Card>
      )}

      {tab === 'downtime' && (
        <Card title="Machine Downtime">
          <ResponsiveTable
            headers={['Machine', 'Reason', 'Start', 'End', 'Duration (min)']}
            isEmpty={downtimes.length === 0}
          >
            {downtimes.map((d) => (
              <TableRow
                key={d.id}
                cells={[
                  (d.machines as Machine)?.machine_code || '—',
                  d.reason.replace('_', ' '),
                  formatDate(d.start_time),
                  d.end_time ? formatDate(d.end_time) : 'Ongoing',
                  d.duration_minutes ? formatNumber(d.duration_minutes, 0) : '—',
                ]}
                mobileCard={
                  <div className="space-y-1 text-sm">
                    <div className="flex justify-between">
                      <span className="font-medium">{(d.machines as Machine)?.name}</span>
                      <span>{d.duration_minutes ? `${d.duration_minutes} min` : 'Ongoing'}</span>
                    </div>
                    <p className="text-xs text-slate-500 capitalize">{d.reason.replace('_', ' ')}</p>
                  </div>
                }
              />
            ))}
          </ResponsiveTable>
        </Card>
      )}

      {tab === 'summary' && (
        <div className="grid md:grid-cols-2 gap-6">
          <Card title="Production by Machine">
            {machines.map((m) => {
              const machineRuns = runs.filter((r) => r.machine_id === m.id)
              const outputKg = machineRuns.filter(()=>m.stage==='extrusion').reduce((s,r)=>s+(r.output_unit==='kg' ? r.output_quantity : (r.roll_weights||[]).reduce((x,y)=>x+y,0)),0)
              const rolls=machineRuns.filter(r=>r.output_unit==='rolls').reduce((s,r)=>s+r.output_quantity,0)
              return (
                <div key={m.id} className="flex justify-between py-2 border-b border-slate-100 last:border-0">
                  <span className="text-sm">{m.name}</span>
                  <span className="text-sm font-medium">{m.stage==='extrusion' ? `${formatNumber(outputKg)} kg` : `${formatNumber(rolls,0)} rolls · ${machineRuns.length} runs`}</span>
                </div>
              )
            })}
          </Card>
          <Card title="Recent Activity">
            {runs.slice(0, 5).map((r) => (
              <div key={r.id} className="flex justify-between py-2 border-b border-slate-100 last:border-0 text-sm">
                <span>{formatDate(r.run_date)} · {r.operator_name}</span>
                <span className="font-medium">{formatNumber(r.output_quantity)} {r.output_unit}</span>
              </div>
            ))}
          </Card>
        </div>
      )}

      {detailRun && <ProductionRunDetailModal run={detailRun} onClose={() => setDetailRun(null)} />}

      {showRunForm && (
        <ProductionRunForm
          machines={machines}
          rawMaterials={rawMaterials}
          finishedGoods={finishedGoods}
          onClose={() => setShowRunForm(false)}
          onSuccess={() => {
            setShowRunForm(false)
            fetchData()
            addToast('Production run saved; relevant stock balances updated')
          }}
        />
      )}

      {showDowntimeForm && (
        <DowntimeForm
          machines={machines}
          onClose={() => setShowDowntimeForm(false)}
          onSuccess={() => {
            setShowDowntimeForm(false)
            fetchData()
            addToast('Downtime logged')
          }}
        />
      )}
    </div>
  )
}
