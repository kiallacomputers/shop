import {shopPayments} from '~~/server/utils/shopPayments'
export default defineEventHandler(async event=>{
 setHeader(event,'Cache-Control','no-store')
 const {payto,eft}=await shopPayments()
 return {payto,eft,processingFee:0,processingFeeEnabled:false}
})