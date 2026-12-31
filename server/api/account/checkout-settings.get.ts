import { purchasingPaused } from '~~/shared/holiday.mjs'
import {shopPayments} from '~~/server/utils/shopPayments'
export default defineEventHandler(async event=>{
 setHeader(event,'Cache-Control','no-store')
 if(purchasingPaused()) return {holiday:true,payto:false,card:false,eft:false,processingFee:0,processingFeeEnabled:false}
 const {payto,card,eft}=await shopPayments()
 return {payto,card,eft,processingFee:0,processingFeeEnabled:false}
})