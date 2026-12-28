import {getAdminSupabase} from '~~/server/utils/adminAuth'
export async function shopPayments(){
 const config=useRuntimeConfig()
 const url=String(config.public.supabaseUrl||process.env.SUPABASE_URL||'').replace(/\/$/,'')
 if(url!=='https://xztqwaoestiksbcoeidn.supabase.co')throw createError({statusCode:503})
 const {data,error}=await getAdminSupabase().from('accounting_payment_settings').select('shop_checkout_enabled,shop_card_enabled,payto_enabled,eft_enabled,account_name,bsb,account_number').eq('id',1).single()
 if(error||!data)throw createError({statusCode:503})
 const {account_name,bsb,account_number}=data
 const ready=data.shop_checkout_enabled===true
 const stripeReady=ready&&/^(sk|rk)_live_\S+$/.test(String(process.env.STRIPE_SECRET_KEY||config.stripeSecretKey||'').trim())&&/^whsec_\S+$/.test(String(process.env.STRIPE_WEBHOOK_SECRET||config.stripeWebhookSecret||'').trim())
 const payto=stripeReady&&data.payto_enabled===true
 const card=stripeReady&&data.shop_card_enabled===true
 const eft=ready&&data.eft_enabled===true&&!!account_name?.trim()&&/^\d{3}-?\d{3}$/.test(bsb)&&/^[\d ]{5,14}$/.test(account_number)
 return {payto,card,eft,bank:{account_name,bsb,account_number}}
}