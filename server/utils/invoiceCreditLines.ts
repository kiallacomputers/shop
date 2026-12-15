// Receivable credits already reduce the invoice total. Paid refunds leave the sale and receipts intact.
export function invoiceCreditLines(row:any){
 const {product_credits, ...invoice}=row
 const lines=[...invoice.accounting_invoice_lines]
 const refunds:string[]=[]
 for(const credit of product_credits||[]){
  if(!credit.posted_at)continue
  let balance=0,refunded=0
  for(const part of credit.product_credit_parts){
   if(part.method==='Invoice balance')balance+=Number(part.cents)
   else refunded+=Number(part.cents)
  }
  if(balance)lines.push({description:'Balance credit CN-'+credit.number,quantity:1,unit_price:-balance/100,line_total:-balance/100})
  if(refunded)refunds.push('Refund CN-'+credit.number+' - $'+(refunded/100).toFixed(2))
 }
 return {...invoice,accounting_invoice_lines:lines,refunds}
}
