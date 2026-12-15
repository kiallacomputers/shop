import { createHash } from 'node:crypto'
import { getAdminSupabase, requireSuperAdmin } from '~~/server/utils/adminAuth'
import { statementData,statementPdf,statementEmail } from '~~/server/utils/accountStatement'
import { COMPANY_LOGO_JPEG_BASE64 } from '~~/server/utils/invoicePdf'
import { sendDomainEmail } from '~~/server/utils/domainEmail'

export default defineEventHandler(async event=>{
  const user:any=await requireSuperAdmin(event)
  setHeader(event,'Cache-Control','private, no-store')
  const body=await readBody(event)
  if(!body||!['list','preview','send','terms'].includes(body.action))
    throw createError({statusCode:400,statusMessage:'Invalid statement action.'})
  const db=getAdminSupabase()
  if(body.action==='list'){
    const {data,error}=await db.rpc('kc_statement_data',{p_account:null})
    if(error)throw createError({statusCode:503,statusMessage:'Unable to load customer accounts.'})
    return data
  }
  const openOnly=body.openOnly===true
  const id=body.account
  if(typeof id!=='string'||!/^[0-9a-f]{64}$/.test(id))throw createError({statusCode:404,statusMessage:'Account unavailable.'})
  const {data,error}=await db.rpc('kc_statement_data',{p_account:id})
  if(error)throw createError({statusCode:503,statusMessage:'Unable to load account history.'})
  const today=new Intl.DateTimeFormat('sv-SE',{timeZone:'Australia/Sydney'}).format(new Date())
  const [setting,defaults]=await Promise.all([
    db.from('kc_statement_terms').select('days').eq('account',id).maybeSingle(),
    db.from('accounting_payment_settings').select('terms_days').eq('id',1).single()
  ])
  if(setting.error||defaults.error)throw createError({statusCode:503,statusMessage:'Unable to load account terms.'})
  const saved=setting.data?.days??null
  const interval=[...(data||[])].reverse().map(i=>(Date.parse(i.due_date)-Date.parse(i.invoice_date))/86400000)
    .find(n=>[7,14,30].includes(n))
  const automatic=interval??Number(defaults.data.terms_days)
  const doc=statementData(data||[],today,openOnly,saved??automatic)
  if(!doc)throw createError({statusCode:409,statusMessage:'No matching invoices. Refresh the list.'})
  const version=createHash('sha256').update(JSON.stringify({id,doc,saved})).digest('hex')
  if(body.action==='terms'){
    if(body.version!==version||![null,7,14,30].includes(body.days))
      throw createError({statusCode:409,statusMessage:'Refresh the statement and check the account terms.'})
    const {error:saveError}=await db.from('kc_statement_terms').upsert({
      account:id,days:body.days,updated_by:user.id||user.sub,updated_at:new Date().toISOString()
    },{onConflict:'account'})
    if(saveError)throw createError({statusCode:503,statusMessage:'Unable to save statement terms.'})
    return {ok:true}
  }
  if(body.action==='preview')return {...doc,saved,automatic,version,logo:COMPANY_LOGO_JPEG_BASE64,pdf:statementPdf(doc).toString('base64')}
  if(!doc.email)throw createError({statusCode:422,statusMessage:'Check the email addresses on these invoices.'})
  if(version!==body.version)throw createError({statusCode:409,statusMessage:'Statement changed. Refresh and check the recipient and balance.'})
  try{
    await sendDomainEmail({to:{address:doc.email},subject:'Account statement - '+doc.date,
      html:statementEmail(doc),attachments:[{name:doc.filename,contentType:'application/pdf',content:statementPdf(doc)}]})
  }catch{
    throw createError({statusCode:502,statusMessage:'Unable to confirm delivery. Check sent mail before retrying.'})
  }
  return {sent:true}
})
