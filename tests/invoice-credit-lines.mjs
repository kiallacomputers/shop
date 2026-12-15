import assert from 'node:assert/strict'
import {invoiceCreditLines} from '../server/utils/invoiceCreditLines.ts'
const invoice={accounting_invoice_lines:[{line_total:22}],product_credits:[
 {number:1,posted_at:'posted',product_credit_parts:[{method:'Invoice balance',cents:550}]},
 {number:2,posted_at:'posted',product_credit_parts:[{method:'Invoice balance',cents:850},{method:'Cash',cents:800}]},
 {number:3,posted_at:null,product_credit_parts:[{method:'Stripe',cents:500}]}
]}
const out=invoiceCreditLines(invoice)
assert.equal(out.accounting_invoice_lines.reduce((n,l)=>n+l.line_total,0),8)
assert.deepEqual(out.refunds,['Refund CN-2 - $8.00'])
assert.equal(out.product_credits,undefined)
assert.equal(invoice.accounting_invoice_lines.length,1)
console.log('Invoice balance, mixed refund and pending credit checks passed')
