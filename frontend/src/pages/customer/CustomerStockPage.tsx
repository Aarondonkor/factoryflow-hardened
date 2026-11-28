import { formatCurrency, formatKg } from '@/lib/format'
import { Card } from '@/components/ui/Card'

// Approved customers see only the stock exposed by customer_available_stock().
export interface CustomerStock {
  finished_good_id: string
  product_name: string
  stage: 'semi_finished' | 'finished'
  unit: 'kg' | 'rolls' | 'bundle'
  available_quantity: number
  available_roll_count: number
  available_weight_kg: number
  unit_price: number | null
  customer_orderable: boolean
  spec_thickness: number | null
  spec_thickness_min: number | null
  spec_thickness_max: number | null
}

export function CustomerStockPage({stock,approved}:{stock:CustomerStock[],approved:boolean}) {
  return <Card title="My Available Products" subtitle="Only your company's available products are shown. Out-of-stock products cannot be ordered for production online.">
    {!approved ? <p className="text-sm text-slate-600">Product access is available after your account is approved.</p>
      : stock.length === 0 ? <p className="text-sm text-slate-600">No products are assigned to your company yet.</p>
      : <div className="space-y-3">{stock.map(item=>{
          const qty = item.unit === 'rolls' ? Number(item.available_roll_count) : Number(item.available_quantity)
          return <div key={item.finished_good_id} className="rounded-xl border border-slate-200 p-4">
            <p className="font-semibold text-slate-900">{item.product_name}</p>
            <p className="text-xs text-slate-500">{item.stage.replace('_',' ')} · {item.spec_thickness == null ? 'Specification on file' : `${item.spec_thickness} µm`}</p>
            <p className="mt-1 text-sm">{item.unit==='rolls' ? `${qty} rolls · ${formatKg(Number(item.available_weight_kg))}` : `${qty} ${item.unit}`} available</p>
            {item.unit_price != null && <p className="text-xs text-slate-500">{formatCurrency(item.unit_price)} / {item.unit==='rolls'?'kg':item.unit}</p>}
            <p className={`mt-1 text-xs font-semibold ${qty>0?'text-emerald-700':'text-amber-700'}`}>{qty>0?'Available to purchase':'Out of stock'}</p>
          </div>
        })}</div>}
    <p className="mt-4 text-xs text-slate-500">Use Place Order to buy products already in stock. For new production, contact Purifa Ventures directly.</p>
  </Card>
}
