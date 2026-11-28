import { useCallback, useEffect, useState } from 'react'
import { supabase } from '@/lib/supabase'
import { useToastStore } from '@/stores/toastStore'
import { Card } from '@/components/ui/Card'
import { Button } from '@/components/ui/Button'

interface Complaint { id:string;subject:string;message:string;status:'open'|'addressed';admin_response:string|null;created_at:string;addressed_at:string|null }
export function CustomerComplaints({approved}:{approved:boolean}) {
  const toast=useToastStore(s=>s.addToast)
  const [items,setItems]=useState<Complaint[]>([])
  const [subject,setSubject]=useState('')
  const [message,setMessage]=useState('')
  const [busy,setBusy]=useState(false)
  const reload=useCallback(async()=>{
    const {data,error}=await supabase.from('customer_complaints').select('id,subject,message,status,admin_response,created_at,addressed_at').order('created_at',{ascending:false})
    if(error) toast(error.message,'error'); else setItems(data||[])
  },[toast])
  useEffect(()=>{void reload()},[reload])
  const submit=async(e:React.FormEvent)=>{
    e.preventDefault();if(!approved||busy)return
    setBusy(true)
    const {error}=await supabase.rpc('customer_submit_complaint',{p_subject:subject.trim(),p_message:message.trim()})
    setBusy(false)
    if(error)toast(error.message,'error')
    else {setSubject('');setMessage('');toast('Complaint submitted');void reload()}
  }
  return <div className="space-y-4">
    <Card title="Log a Complaint"><form className="space-y-3" onSubmit={submit}>
      <label className="block text-sm font-semibold">Subject<input className="input mt-1" maxLength={160} required value={subject} onChange={e=>setSubject(e.target.value)}/></label>
      <label className="block text-sm font-semibold">Details<textarea className="input mt-1 min-h-28" maxLength={4000} required value={message} onChange={e=>setMessage(e.target.value)}/></label>
      <Button type="submit" disabled={!approved||busy||!subject.trim()||!message.trim()} loading={busy}>Submit Complaint</Button>
    </form></Card>
    <Card title="Previous Complaints"><div className="space-y-3">{items.length===0?<p className="text-sm text-slate-500">No complaints submitted.</p>:items.map(item=><div key={item.id} className="rounded-lg border p-3 space-y-1">
      <div className="flex justify-between gap-3"><strong>{item.subject}</strong><span className={item.status==='addressed'?'text-emerald-700':'text-amber-700'}>{item.status==='addressed'?'Addressed':'Open'}</span></div>
      <p className="text-xs text-slate-500">{new Date(item.created_at).toLocaleDateString()}</p>
      <p className="text-sm whitespace-pre-wrap">{item.message}</p>
      {item.admin_response && <p className="text-sm rounded-lg bg-slate-50 p-2">Purifa Ventures: {item.admin_response}</p>}
    </div>)}</div></Card>
  </div>
}
