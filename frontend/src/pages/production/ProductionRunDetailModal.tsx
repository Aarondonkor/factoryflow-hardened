import { useEffect, useState } from 'react'
import { supabase } from '@/lib/supabase'
import type { ProductionRun, ProductRoll, Machine } from '@/types/database'
import { formatDate, formatNumber, SHIFT_LABELS } from '@/lib/format'
import { Modal } from '@/components/ui/Modal'
import { Button } from '@/components/ui/Button'

type RollRow = Pick<ProductRoll, 'id' | 'roll_no' | 'finished_good_id' | 'weight_kg' | 'status'>

const STATUS_STYLE: Record<string, string> = {
  available: 'bg-emerald-50 text-emerald-800 border-emerald-200',
  reserved: 'bg-amber-50 text-amber-800 border-amber-200',
  sold: 'bg-slate-100 text-slate-600 border-slate-200',
}

function Row({ label, value }: { label: string; value: React.ReactNode }) {
  if (value === null || value === undefined || value === '') return null
  return <div className="flex justify-between gap-4 text-sm"><span className="text-slate-500">{label}</span><span className="text-right font-medium text-slate-800">{value}</span></div>
}

/** Read-only detail of one production run: outputs with individual rolls, inputs, settings, QC and notes. */
export function ProductionRunDetailModal({ run, onClose }: { run: ProductionRun; onClose: () => void }) {
  const [rolls, setRolls] = useState<RollRow[]>([])
  const [loadError, setLoadError] = useState<string | null>(null)

  useEffect(() => {
    let active = true
    supabase.from('product_rolls').select('id,roll_no,finished_good_id,weight_kg,status')
      .eq('production_run_id', run.id).order('roll_no').limit(1000)
      .then(({ data, error }) => {
        if (!active) return
        if (error) setLoadError(error.message)
        else setRolls((data || []) as RollRow[])
      })
    return () => { active = false }
  }, [run.id])

  const machine = run.machines as Machine | undefined
  const additional = run.production_run_additional_outputs || []
  const outputs = [
    { key: run.id, finishedGoodId: run.finished_good_id, name: run.finished_goods?.product_name || '—', qty: run.output_quantity, unit: run.output_unit, batch: run.batch_id },
    ...additional.map((o) => ({ key: o.id, finishedGoodId: (o as { finished_good_id?: string | null }).finished_good_id ?? null, name: o.finished_goods?.product_name || '—', qty: o.output_quantity, unit: o.output_unit, batch: o.batch_id })),
  ]
  const rollsFor = (fgId: string | null) => (fgId ? rolls.filter((r) => r.finished_good_id === fgId) : [])
  const materials = run.production_run_materials || []
  const temps = [run.temp_z1, run.temp_z2, run.temp_z3, run.temp_z4, run.temp_z5, run.temp_z6]
  const hasTemps = temps.some((t) => t != null)
  const qcIssues = [...(run.qc_issues || []), ...(run.qc_issue_other ? [run.qc_issue_other] : [])]

  return (
    <Modal open onClose={onClose} title={`Production run · ${formatDate(run.run_date)}`} size="lg">
      <div className="space-y-5">
        <div className="space-y-1">
          <Row label="Shift" value={SHIFT_LABELS[run.shift]} />
          <Row label="Machine" value={machine ? `${machine.machine_code} · ${machine.name}` : null} />
          <Row label="Operator" value={run.operator_name} />
          <Row label="Supervisor" value={run.supervisor_name} />
          <Row label="Process" value={run.process_type?.replace(/_/g, ' ')} />
          <Row label="Time" value={run.start_time && run.end_time ? `${run.start_time} – ${run.end_time}` : null} />
          <Row label="Runtime / downtime" value={run.total_runtime_hours != null ? `${formatNumber(run.total_runtime_hours)} h / ${formatNumber(run.downtime_hours)} h` : null} />
        </div>

        {outputs.map((o) => {
          const list = rollsFor(o.finishedGoodId)
          const kg = list.reduce((s, r) => s + Number(r.weight_kg), 0)
          return (
            <div key={o.key} className="rounded-xl border border-slate-200 p-3">
              <div className="flex flex-wrap items-baseline justify-between gap-2">
                <p className="font-semibold text-slate-900">{o.name}</p>
                <p className="text-sm text-slate-700">{formatNumber(o.qty)} {o.unit}{o.batch ? ` · batch ${o.batch}` : ''}</p>
              </div>
              {list.length > 0 && <>
                <p className="mt-2 text-xs text-slate-500">{list.length} roll{list.length === 1 ? '' : 's'} · {formatNumber(kg)} kg total</p>
                <div className="mt-1 flex flex-wrap gap-1.5">
                  {list.map((r) => <span key={r.id} title={r.status}
                    className={`rounded-md border px-2 py-0.5 text-xs ${STATUS_STYLE[r.status] || STATUS_STYLE.sold}`}>
                    #{r.roll_no} · {formatNumber(Number(r.weight_kg))} kg</span>)}
                </div>
              </>}
            </div>
          )
        })}
        {loadError && <p role="alert" className="text-sm text-red-700">Could not load rolls: {loadError}</p>}

        <div className="space-y-1">
          <p className="text-sm font-semibold text-slate-700">Inputs</p>
          {materials.length > 0
            ? materials.map((m, i) => <Row key={i} label={m.raw_materials?.name || 'Material'} value={`${formatNumber(m.quantity_kg)} kg`} />)
            : <Row label="Input used" value={run.input_quantity_consumed ? `${formatNumber(run.input_quantity_consumed)} ${run.input_product?.product_name || ''}` : null} />}
          <Row label="Formula" value={run.formula_code} />
          <Row label="Waste" value={`${formatNumber(run.waste_quantity)} kg`} />
        </div>

        {(hasTemps || run.screw_speed_rpm != null || run.line_speed_mpm != null) && <div className="space-y-1">
          <p className="text-sm font-semibold text-slate-700">Extrusion settings</p>
          {hasTemps && <Row label="Zone temperatures (°C)" value={temps.map((t) => t ?? '–').join(' / ')} />}
          <Row label="Screw speed" value={run.screw_speed_rpm != null ? `${run.screw_speed_rpm} rpm` : null} />
          <Row label="Line speed" value={run.line_speed_mpm != null ? `${run.line_speed_mpm} m/min` : null} />
        </div>}

        {(run.cut_length_mm != null || run.print_colours_count != null) && <div className="space-y-1">
          <p className="text-sm font-semibold text-slate-700">Conversion settings</p>
          <Row label="Cut length" value={run.cut_length_mm != null ? `${run.cut_length_mm} mm` : null} />
          <Row label="Bottom seal offset" value={run.bottom_seal_offset_mm != null ? `${run.bottom_seal_offset_mm} mm` : null} />
          <Row label="Cutting speed" value={run.cutting_speed_cpm != null ? `${run.cutting_speed_cpm} cuts/min` : null} />
          <Row label="Print colours" value={run.print_colours_count} />
          <Row label="Print speed / tension" value={run.print_speed != null || run.print_tension != null ? `${run.print_speed ?? '–'} / ${run.print_tension ?? '–'}` : null} />
        </div>}

        {(run.samples_tested != null || qcIssues.length > 0 || run.quality_grade != null) && <div className="space-y-1">
          <p className="text-sm font-semibold text-slate-700">Quality</p>
          <Row label="Grade" value={run.quality_grade} />
          <Row label="Samples tested / passed / failed" value={run.samples_tested != null ? `${run.samples_tested} / ${run.samples_passed ?? '–'} / ${run.samples_failed ?? '–'}` : null} />
          <Row label="Issues" value={qcIssues.join(', ')} />
        </div>}

        {run.notes && <div><p className="text-sm font-semibold text-slate-700">Remarks</p><p className="mt-1 whitespace-pre-wrap text-sm text-slate-700">{run.notes}</p></div>}

        <div className="flex justify-end border-t pt-3"><Button variant="secondary" onClick={onClose}>Close</Button></div>
      </div>
    </Modal>
  )
}
