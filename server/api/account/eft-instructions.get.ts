import {requireRequestUser} from '~~/server/utils/requestUser'
import {getAdminSupabase} from '~~/server/utils/adminAuth'
import {shopPayments} from '~~/server/utils/shopPayments'
export default defineEventHandler(async event=>{
 setHeader(event,'Cache-Control','private, no-store')
 const user=await requireRequestUser(event)
 const id=String(getQuery(event).order||'')
 if(!/^[1-9]\d{0,15}$/.test(id))throw createError({statusCode:400})
 const {data}=await getAdminSupabase().from('orders').select('stripe_session_id').eq('user_id',user.id).eq('id',id).eq('status','pending').maybeSingle()
 const payment=await shopPayments()
 if(!payment.eft||!/^eft:KC-[0-9A-F]{12}$/.test(data?.stripe_session_id||''))throw createError({statusCode:404})
 return {...payment.bank,reference:data.stripe_session_id.slice(4)}
})