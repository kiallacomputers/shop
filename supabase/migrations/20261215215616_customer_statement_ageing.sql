-- Read only issued and paid invoices. Keep customer identifiers off URLs and out of client-side keys.
create view public.kc_statement_invoices with (security_invoker=true) as
 select i.id,i.invoice_number,i.customer_name,i.customer_email,i.invoice_date,i.due_date,
 i.total,i.paid_amount,i.payment_method,
 encode(sha256(convert_to(case when i.customer_user_id is not null then 'u:'||i.customer_user_id
 when nullif(trim(i.customer_email),'') is not null and nullif(trim(i.customer_name),'') is not null
 then jsonb_build_array(lower(trim(i.customer_email)),lower(trim(i.customer_name)))::text
 else 'i:'||i.id end,'UTF8')),'hex') as account
 from public.accounting_invoices i where i.status in ('issued','paid');

create table public.kc_statement_terms (
 account text primary key check(length(account)=64),
 days smallint check(days in (7,14,30)),
 updated_by uuid not null,
 updated_at timestamptz not null default now()
);
alter table public.kc_statement_terms enable row level security;
revoke all on public.kc_statement_terms,public.kc_statement_invoices from public,anon,authenticated;
grant select,insert,update on public.kc_statement_terms to service_role;
grant select on public.kc_statement_invoices to service_role;

create function public.kc_statement_data(p_account text default null)
returns jsonb language sql stable security invoker set search_path=public,pg_temp as $$
 select case when p_account is null then
 (select coalesce(jsonb_agg(to_jsonb(a) order by customer_name,account),'[]'::jsonb) from (
    select account,(array_agg(customer_name order by invoice_date desc,id desc))[1] customer_name,
     (array_agg(customer_email order by invoice_date desc,id desc))[1] email,
     sum(total-paid_amount) owing,count(*) invoices
    from kc_statement_invoices group by account
 ) a)
 else
 (select coalesce(jsonb_agg((to_jsonb(i)-'account')||jsonb_build_object(
  'receipts',coalesce((select jsonb_agg(jsonb_build_object('day',p.payment_date,'amount',p.amount,'method',p.payment_method) order by p.payment_date,p.id)
     from accounting_customer_payments p where p.invoice_id=i.id),'[]'::jsonb),
  'credits',coalesce((select jsonb_agg(jsonb_build_object('day',(c.posted_at at time zone 'Australia/Sydney')::date,
    'amount',c.cents/100.0,'ref',c.number,'offset',coalesce((select sum(x.cents)/100.0 from product_credit_parts x where x.credit_id=c.id and x.method='Invoice balance'),0))
    order by c.posted_at,c.id) from product_credits c where c.invoice_id=i.id and c.posted_at is not null),'[]'::jsonb))
    order by i.invoice_date,i.id),'[]'::jsonb)
  from kc_statement_invoices i where i.account=p_account)
 end
$$;
revoke all on function public.kc_statement_data(text) from public,anon,authenticated;
grant execute on function public.kc_statement_data(text) to service_role;