import { useState } from 'react'
import { supabase } from '@/lib/supabase'
import { useToastStore } from '@/stores/toastStore'
import type { Machine, FinishedGood } from '@/types/database'
import { Modal } from '@/components/ui/Modal'
import { Input } from '@/components/ui/Input'
import { Select } from '@/components/ui/Select'
import { Button } from '@/components/ui/Button'
import { toInputDate } from '@/lib/format'

type OutputLine = {finished_good_id:string;input_product_id:string}
const empty=():OutputLine=>({finished_good_id:'',input_product_id:''})
export function ProductionActivityForm({machines,finishedGoods,onClose,onSuccess}:{machines:Machine[];finishedGoods:FinishedGood[];onClose:()=>void;onSuccess:()=>void}) {
 const toast=useToastStore(s=>s.addToast)
 const [runDate,setRunDate]=useState(toInputDate())
 const [machineId,setMachineId]=useState(machines.find(m=>m.stage==='conversion')?.id||'')
 const [operator,setOperator]=useState('')
 const [shift,setShift]=useState('morning')
 const [outputs,setOutputs]=useState<OutputLine[]>([empty()])
 const [groupWeights,setGroupWeights]=useState<Record<string,string>>({})
 const [machineParameters,setMachineParameters]=useState('')
 const [qcStatus,setQcStatus]=useState('pass')
 const [qcChecks,setQcChecks]=useState('')
 const [waste,setWaste]=useState('0')
 const [remarks,setRemarks]=useState('')
 const [saving,setSaving]=useState(false)
 const semi=finishedGoods.filter(g=>g.stage==='semi_finished')
 const finished=finishedGoods.filter(g=>g.stage==='finished')
 const inputGroups=[...new Set(outputs.map(o=>o.input_product_id).filter(Boolean))].map(id=>({id,product:semi.find(g=>g.id===id)}))
 const submit=async(e:React.FormEvent)=>{
  e.preventDefault()
  if(saving)return
  if(outputs.length===0||outputs.some(o=>!o.finished_good_id||!o.input_product_id)) {toast('Choose a finished product and semi-finished input for every line','error');return}
  if(inputGroups.some(g=>!groupWeights[g.id]?.trim() || !Number.isFinite(Number(groupWeights[g.id])) || Number(groupWeights[g.id])<=0 || Number(groupWeights[g.id])>1000000 || Math.round(Number(groupWeights[g.id])*100)!==Number(groupWeights[g.id])*100)){toast('Enter a positive consumed weight (up to 2 decimals) for every semi-finished material','error');return}
  if(!Number.isFinite(Number(waste))||Number(waste)<0){toast('Waste must be zero or greater','error');return}
  setSaving(true)
  const {error}=await supabase.rpc('record_conversion_activity',{
   p_run_date:runDate,p_machine_id:machineId,p_shift:shift,p_operator_name:operator.trim(),
   p_outputs:outputs,p_input_groups:inputGroups.map(g=>({input_product_id:g.id,consumed_weight_kg:Number(groupWeights[g.id])})),p_machine_parameters:machineParameters.trim(),p_qc_status:qcStatus,
   p_qc_checks:qcChecks.trim(),p_waste_kg:Number(waste),p_remarks:remarks.trim(),
  })
  setSaving(false)
  if(error)toast(error.message,'error'); else {toast('Production log saved; semi-finished stock deducted');onSuccess()}
 }
 return <Modal open title="Log Conversion Production" onClose={onClose} size="lg">
  <form onSubmit={submit} className="space-y-4">
   <p className="text-xs text-slate-600">Enter one measured quantity consumed for each semi-finished material, even when several brands use it. Inventory is deducted automatically from available source rolls, oldest first. This log does not credit finished stock because finished-output quantities are not recorded here.</p>
   <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
    <Input label="Production date" type="date" required value={runDate} onChange={e=>setRunDate(e.target.value)}/>
    <Select label="Conversion machine" required value={machineId} onChange={e=>setMachineId(e.target.value)}>{machines.filter(m=>m.stage==='conversion').map(m=><option key={m.id} value={m.id}>{m.name}</option>)}</Select>
    <Input label="Operator" required value={operator} onChange={e=>setOperator(e.target.value)}/>
    <Select label="Shift" value={shift} onChange={e=>setShift(e.target.value)}><option value="morning">Morning</option><option value="afternoon">Afternoon</option><option value="night">Night</option></Select>
   </div>
   <section className="space-y-3"><p className="font-semibold">Finished products and semi-finished materials</p>
    {outputs.map((o,i)=><div key={i} className="grid gap-2 rounded-lg border p-3 sm:grid-cols-[1fr_1fr_auto]">
     <Select label="Finished branded product" value={o.finished_good_id} required onChange={e=>setOutputs(v=>v.map((x,j)=>i===j?{...x,finished_good_id:e.target.value}:x))}>
      <option value="">Choose finished product</option>{finished.map(g=><option key={g.id} value={g.id}>{g.product_name}{g.spec_thickness!=null?` · ${g.spec_thickness}µ`:''}</option>)}
     </Select>
     <Select label="Semi-finished input used" value={o.input_product_id} required onChange={e=>setOutputs(v=>v.map((x,j)=>i===j?{...x,input_product_id:e.target.value}:x))}>
      <option value="">Choose semi-finished material</option>{semi.map(g=><option key={g.id} value={g.id}>{g.product_name}{g.spec_thickness!=null?` · ${g.spec_thickness}µ`:''}</option>)}
     </Select>
     <Button type="button" variant="secondary" disabled={outputs.length===1} onClick={()=>setOutputs(v=>v.filter((_,j)=>j!==i))}>Remove</Button>
    </div>)}
    <Button type="button" variant="secondary" disabled={outputs.length>=20} onClick={()=>setOutputs(v=>[...v,empty()])}>+ Add finished product</Button>
   </section>
   <section className="space-y-3"><p className="font-semibold">Semi-finished materials consumed (one total per material)</p>
    {inputGroups.length===0?<p className="text-sm text-slate-500">Select semi-finished inputs for the finished products above.</p>:inputGroups.map(g=><div key={g.id} className="rounded-lg border p-3 grid gap-3 sm:grid-cols-[1fr_180px]">
     <div><p className="font-medium">{g.product?.product_name || 'Semi-finished material'}</p><p className="text-xs text-slate-500">{g.product?.spec_thickness!=null?`${g.product.spec_thickness} µm · `:''}Shared by {outputs.filter(o=>o.input_product_id===g.id).length} finished product(s)</p></div>
     <Input label="Total quantity consumed (kg)" type="number" min="0.01" step="0.01" required value={groupWeights[g.id]||''} onChange={e=>setGroupWeights(v=>({...v,[g.id]:e.target.value}))}/>
    </div>)}
   </section>
   <label className="block text-sm font-semibold">Machine parameters<textarea className="input mt-1 min-h-20" value={machineParameters} onChange={e=>setMachineParameters(e.target.value)} placeholder="Temperature, speed, tension, time, etc."/></label>
   <Select label="Overall quality control result" value={qcStatus} onChange={e=>setQcStatus(e.target.value)}><option value="pass">Pass</option><option value="attention">Needs attention</option><option value="fail">Fail</option></Select>
   <label className="block text-sm font-semibold">Quality checks and observations<textarea className="input mt-1 min-h-20" value={qcChecks} onChange={e=>setQcChecks(e.target.value)}/></label>
   <Input label="Overall production waste (kg)" type="number" min="0" step="0.01" required value={waste} onChange={e=>setWaste(e.target.value)}/>
   <label className="block text-sm font-semibold">Remarks<textarea className="input mt-1 min-h-20" value={remarks} onChange={e=>setRemarks(e.target.value)}/></label>
   <div className="flex justify-end gap-2"><Button variant="secondary" type="button" onClick={onClose}>Cancel</Button><Button type="submit" loading={saving}>Save Log</Button></div>
  </form>
 </Modal>
}
