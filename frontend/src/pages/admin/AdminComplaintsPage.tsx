import { useCallback, useEffect, useState } from 'react'
import { supabase } from '@/lib/supabase'
import { useToastStore } from '@/stores/toastStore'
import { Card } from '@/components/ui/Card'
import { Button } from '@/components/ui/Button'
interface Complaint { id:string;subject:string;message:string;status:'open'|'addressed';created_at:string;admin_response:string|null;customer_id:string;customers:{business_name:string|null;name:string}|null }
export function AdminComplaintsPage(){
 const toast=useToastStore(s=>s.addToast)
 const [items,setItems]=useState<Complaint[]>([])
 const [responses,setResponses]=useState<Record<string,string>>({})
 const [busy,setBusy]=useState<string|null>(null)
 const reload=useCallback(async()=>{
  const {data,error}=await supabase.from('customer_complaints').select('id,subject,message,status,created_at,admin_response,customer_id,customers(name,business_name)').order('created_at',{ascending:false})
  if(error)toast(error.message,'error'); else setItems((data||[]) as unknown as Complaint[])
 },[toast])
 useEffect(()=>{void reload()},[reload])
 const address=async(id:string)=>{
  const response=(responses[id]||items.find(x=>x.id===id)?.admin_response||'').trim()
  if(!response){toast('Enter a response before marking as addressed','error');return}
  setBusy(id)
  const {error}=await supabase.rpc('admin_address_customer_complaint',{p_complaint_id:id,p_response:response})
  setBusy(null)
  if(error)toast(error.message,'error');else{toast('Complaint marked as addressed');void reload()}
 }
 return <div className="page-shell space-y-4"><h1 className="text-2xl font-bold">Customer Complaints</h1>
 <Card title="Customer complaints" subtitle="Review open complaints and record your response before marking as addressed.">
 <div className="space-y-4">{items.length===0?<p>No complaints yet.</p>:items.map(c=><div className="rounded-lg border p-4 space-y-2" key={c.id}>
 <div className="flex justify-between gap-3"><strong>{c.subject}</strong><span className={c.status==='addressed'?'text-emerald-700':'text-amber-700'}>{c.status==='addressed'?'Addressed':'Open'}</span></div>
 <p className="text-sm text-slate-500">{c.customers?.business_name||c.customers?.name||c.customer_id} · {new Date(c.created_at).toLocaleDateString()}</p>
 <p className="text-sm whitespace-pre-wrap">{c.message}</p>
 {c.status==='open' ? <><label className="block text-sm font-medium">Admin response<textarea className="input mt-1 min-h-20" maxLength={4000} value={responses[c.id]??c.admin_response??''} onChange={e=>setResponses(v=>({...v,[c.id]:e.target.value}))}/></label>
 <Button loading={busy===c.id} disabled={busy!==null} onClick={()=>{void address(c.id)}}>Mark as Addressed</Button></>:<p className="rounded-lg bg-slate-50 p-3 text-sm">Response: {c.admin_response}</p>}
 </div>)}</div></Card></div>
}
