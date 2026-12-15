create table public.accounting_stripe_refunds (
 id bigint generated always as identity primary key,
 stripe_refund_id text not null unique,order_id bigint not null references public.orders,
 invoice_id bigint not null references public.accounting_invoices,
 amount numeric not null check(amount>0),gst_amount numeric not null,
 refund_date date not null,journal_id bigint not null unique references public.accounting_journals,
 created_at timestamptz not null default now()
);
alter table public.accounting_stripe_refunds enable row level security;
revoke all on public.accounting_stripe_refunds from public,anon,authenticated;
grant select,insert on public.accounting_stripe_refunds to service_role;
CREATE OR REPLACE FUNCTION public.post_verified_stripe_refund(p_order_id bigint, p_refund_id text, p_amount numeric, p_date date)
 RETURNS accounting_stripe_refunds
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare o public.orders%rowtype; inv public.accounting_invoices%rowtype; r public.accounting_stripe_refunds%rowtype; prior numeric; prior_gst numeric; g numeric; jid bigint; bank bigint; sales bigint; gst bigint;
begin
if p_refund_id is null or p_refund_id not like 're_%' or p_amount is null or p_amount<=0 or p_amount<>round(p_amount,2) or p_date is null then raise exception 'Invalid refund'; end if;
select * into strict o from public.orders where id=p_order_id for update;
select * into r from public.accounting_stripe_refunds where stripe_refund_id=p_refund_id;
if found then if r.order_id<>p_order_id or r.amount<>p_amount then raise exception 'Refund identity mismatch'; end if; return r; end if;
select * into strict inv from public.accounting_invoices where order_id=o.id;
if inv.payment_method<>'Stripe' or inv.status<>'paid' or inv.paid_amount is null or p_date<inv.invoice_date then raise exception 'Invalid original invoice'; end if;
lock table public.accounting_periods in share mode;
if exists(select 1 from public.accounting_periods where status='closed' and p_date between start_date and end_date) then raise exception 'Accounting period closed'; end if;
select coalesce(sum(amount),0),coalesce(sum(gst_amount),0) into prior,prior_gst from public.accounting_stripe_refunds where order_id=o.id;
if prior+p_amount>least(inv.total,inv.paid_amount) then raise exception 'Refund exceeds original payment'; end if;
g:=round(inv.gst_amount*(prior+p_amount)/inv.total,2)-prior_gst;
select id into strict bank from public.accounting_accounts where system_key='bank' and active;
select id into strict sales from public.accounting_accounts where system_key='sales_revenue' and active;
select id into strict gst from public.accounting_accounts where system_key='gst_collected' and active;
insert into public.accounting_journals(journal_date,reference,description,source_type,source_id,status,posted_at) values(p_date,p_refund_id,'Stripe refund for order #'||o.id,'stripe_refund',p_refund_id,'posted',now()) returning id into jid;
insert into public.accounting_journal_lines(journal_id,account_id,description,debit,credit,sort_order) select jid,a,descr,db,cr,n from (values(sales,'Sales refund',p_amount-g,0::numeric,0),(gst,'GST refund',g,0,1),(bank,'Stripe refund',0,p_amount,2)) v(a,descr,db,cr,n) where db>0 or cr>0;
insert into public.accounting_stripe_refunds(stripe_refund_id,order_id,invoice_id,amount,gst_amount,refund_date,journal_id) values(p_refund_id,o.id,inv.id,p_amount,g,p_date,jid) returning * into r;
return r;
end $function$
;
revoke all on function public.post_verified_stripe_refund(bigint,text,numeric,date) from public,anon,authenticated;
grant execute on function public.post_verified_stripe_refund(bigint,text,numeric,date) to service_role;
create table public.product_credits (
 id uuid primary key, number bigint generated always as identity unique,
 invoice_id bigint not null references public.accounting_invoices,
 line_id bigint not null references public.accounting_invoice_lines,
 kind text not null check(kind in ('return','adjustment')),
 qty integer not null check(qty>=0), cents bigint not null check(cents>0),
 reason text not null, restock boolean not null, actor uuid not null,
 created_at timestamptz not null default now(), posted_at timestamptz,
 gst numeric, journal_id bigint references public.accounting_journals,
 unique(id,invoice_id)
);
create unique index one_pending_product_credit on public.product_credits(invoice_id) where posted_at is null;
create table public.product_credit_parts (
 id uuid primary key default gen_random_uuid(), credit_id uuid not null references public.product_credits,
 source text not null, method text not null, original_ref text, session_id text,
 cents bigint not null check(cents>0), original_cents bigint not null,
 confirmation text, confirmed_by uuid, confirmed_at timestamptz,
 unique(credit_id,source)
);
create unique index unique_card_credit on public.product_credit_parts(confirmation) where method='Stripe';
alter table public.product_credits enable row level security;
alter table public.product_credit_parts enable row level security;

create view public.product_credit_sources with(security_invoker=true) as
with payments as (
 select i.id invoice_id,'order-'||o.id source,'Stripe' method,o.stripe_session_id original_ref,
 o.stripe_session_id session_id,round(o.total*100)::bigint original_cents
 from public.accounting_invoices i join public.orders o on o.id=i.order_id
 where o.status='paid' and i.payment_method='Stripe' and o.total=i.total and o.stripe_session_id ~ '^cs_live_'
 union all
 select i.id,'receipt-'||p.id,p.payment_method,p.reference,a.session_id,round(p.amount*100)::bigint
 from public.accounting_customer_payments p join public.accounting_invoices i on i.id=p.invoice_id
 join public.accounting_journals j on j.id=p.journal_id and j.status='posted'
 left join public.invoice_checkout_attempts a on a.invoice_id=i.id and p.payment_method='Stripe'
 and a.intent=p.reference and a.cents=p.amount*100 and a.session_id ~ '^cs_live_' and a.event_id is not null
 where i.order_id is null and (p.payment_method in ('Cash','Bank Transfer','EFT','EFTPOS') or a.id is not null)
)
select p.*,p.original_cents-coalesce((select sum(x.cents) from public.product_credit_parts x where x.source=p.source),0)::bigint available
from payments p;

create view public.product_credit_lines with(security_invoker=true) as
select i.id invoice_id,l.id line_id,l.description,l.sku,l.quantity,l.product_id,
 round(l.line_total*100)::bigint original_cents,
 round(l.line_total*100)::bigint-coalesce(h.used,0)::bigint remaining,
 (case when l.quantity=trunc(l.quantity) then l.quantity else 1 end)-coalesce(h.returned,0) units,
 (l.product_id is not null and i.order_id is not null and
 exists(select from public.accounting_inventory_movements m where m.order_id=i.order_id and m.product_id=l.product_id and m.movement_type='sale')
 and not exists(select from public.order_items o where o.order_id=i.order_id and o.product_id=l.product_id and o.variant_id is not null)) can_restock
from public.accounting_invoices i join public.accounting_invoice_lines l on l.invoice_id=i.id
left join lateral (select sum(cents) used,sum(qty) returned from public.product_credits where line_id=l.id) h on true
where l.line_total>0 and l.quantity>0 and (l.quantity=trunc(l.quantity) or (i.order_id is null and l.product_id is null))
 and (i.order_id is null or l.product_id is not null)
 and lower(trim(l.description)) not in ('delivery','shipping','processing fee','store pickup','freight');

create or replace function public.reserve_product_credit(p_id uuid,p_invoice bigint,p_line bigint,p_kind text,p_qty integer,p_cents bigint,p_reason text,p_restock boolean,p_actor uuid)
returns uuid language plpgsql security invoker set search_path=public,pg_temp as $$
declare i accounting_invoices; l product_credit_lines; x product_credits; s record; left_to_pay bigint:=p_cents; part bigint;
begin
 select * into strict i from accounting_invoices where id=p_invoice for update;
 select * into x from product_credits where id=p_id;
 if found then
   if (x.invoice_id,x.line_id,x.kind,x.qty,x.cents,x.reason,x.restock) is distinct from
     (p_invoice,p_line,p_kind,p_qty,p_cents,trim(p_reason),p_restock) then raise exception 'Request mismatch'; end if;
   return x.id;
 end if;
 if i.paid_amount is null or i.status not in ('paid','issued') or i.paid_amount>i.total or i.paid_amount<0
 or (i.status='paid' and i.paid_amount<>i.total)
 or (i.status='issued' and (i.order_id is not null or not exists(select from accounting_journals where id=i.journal_id and status='posted')))
 or exists(select from invoice_checkout_attempts where invoice_id=i.id and active and event_id is null and expires>extract(epoch from now())) or i.total<=0 or p_cents<=0 or length(trim(p_reason)) not between 1 and 300
 or exists(select from product_credits where invoice_id=i.id and posted_at is null)

 or exists(select from accounting_stripe_refunds r where r.invoice_id=i.id and not exists
   (select from product_credit_parts p where p.confirmation=r.stripe_refund_id))
 or (select coalesce(sum(original_cents),0) from product_credit_sources where invoice_id=i.id)<>i.paid_amount*100
 then raise exception 'Review original payments and unallocated refunds'; end if;
 if exists(select from accounting_periods where status='closed' and (now() at time zone 'Australia/Melbourne')::date between start_date and end_date) then raise exception 'Accounting period closed'; end if;
 select * into strict l from product_credit_lines where invoice_id=i.id and line_id=p_line;
 if l.units<=0 or p_cents>l.remaining or
 (p_kind='adjustment' and (p_qty<>0 or p_restock or p_cents>=l.remaining)) or
 (p_kind='return' and (p_qty<1 or p_qty>l.units or p_cents<>round(l.remaining::numeric*p_qty/l.units) or (p_restock and not l.can_restock)))
 then raise exception 'Invalid product amount or quantity'; end if;
 insert into product_credits(id,invoice_id,line_id,kind,qty,cents,reason,restock,actor)
 values(p_id,i.id,l.line_id,p_kind,p_qty,p_cents,trim(p_reason),p_restock,p_actor);
 part:=least(left_to_pay,round((i.total-i.paid_amount)*100)::bigint);
 if part>0 then
   insert into product_credit_parts(credit_id,source,method,original_ref,cents,original_cents)
   values(p_id,'balance-'||i.id,'Invoice balance',i.invoice_number,part,(i.total-i.paid_amount)*100) returning id into x.id;
   left_to_pay:=left_to_pay-part;
   perform confirm_product_credit(x.id,i.invoice_number,p_actor,null,part) where left_to_pay=0;
   if left_to_pay=0 then return p_id; end if;
   update product_credit_parts set confirmation=i.invoice_number,confirmed_by=p_actor,confirmed_at=now() where id=x.id;
 end if;
 for s in select * from product_credit_sources where invoice_id=i.id and available>0 order by (method='Stripe') desc,source loop
   part:=least(left_to_pay,s.available);
   insert into product_credit_parts(credit_id,source,method,original_ref,session_id,cents,original_cents)
   values(p_id,s.source,s.method,s.original_ref,s.session_id,part,s.original_cents);
   left_to_pay:=left_to_pay-part;
   exit when left_to_pay=0;
 end loop;
 if left_to_pay<>0 then raise exception 'Payment balance exceeded'; end if;
 return p_id;
end $$;
create or replace function public.confirm_product_credit(p_part uuid,p_reference text,p_actor uuid,p_session text,p_cents bigint)
returns boolean language plpgsql security invoker set search_path=public,pg_temp as $$
declare reduction numeric; debtor bigint; x product_credits; p product_credit_parts; i accounting_invoices; l accounting_invoice_lines;
 d date:=(now() at time zone 'Australia/Melbourne')::date; j bigint; a numeric; g numeric; cost numeric; ref text;
 ar bigint; tax bigint; bank bigint; inv bigint; cogs bigint; r accounting_stripe_refunds;
begin
 select * into strict x from product_credits where id=(select credit_id from product_credit_parts where id=p_part) for update;
 select * into strict p from product_credit_parts where id=p_part;
 if p_reference is null or length(trim(p_reference)) not between 1 and 150 or p_cents is distinct from p.cents
 or (p.method='Stripe' and (p_session is distinct from p.session_id or p_session is null or p_reference !~ '^re_[a-zA-Z0-9]+$'))
 or (p.method<>'Stripe' and (p_session is not null or p_actor is null))
 then raise exception 'Original payment mismatch'; end if;
 if p.confirmation is not null then
   if p.confirmation<>trim(p_reference) then raise exception 'Already confirmed'; end if;
   return x.posted_at is not null;
 end if;
 update product_credit_parts set confirmation=trim(p_reference),confirmed_by=p_actor,confirmed_at=now() where id=p.id;
 if exists(select from product_credit_parts where credit_id=x.id and confirmation is null) then return false; end if;
 select * into strict i from accounting_invoices where id=x.invoice_id for update;
 select * into strict l from accounting_invoice_lines where id=x.line_id;
 select coalesce(sum(cents),0)/100.0 into reduction from product_credit_parts where credit_id=x.id and method='Invoice balance';
 if i.status not in ('issued','paid') or reduction>i.total-i.paid_amount then raise exception 'Invoice changed'; end if;
 lock table accounting_periods in share mode;
 if exists(select from accounting_periods where status='closed' and d between start_date and end_date) then raise exception 'Accounting period closed'; end if;
 ref:='CN-'||x.number;
 a:=x.cents/100.0;
 if i.order_id is not null then
   select * into strict r from post_verified_stripe_refund(i.order_id,p_reference,a,d);
   j:=r.journal_id; g:=r.gst_amount;
 else
   select round((i.gst_amount+coalesce(sum(round(gst*offset_cents/cents,2)),0))*(coalesce(sum(cents),0)+x.cents)/
     (i.total*100+coalesce(sum(offset_cents),0)),2)-coalesce(sum(gst),0) into g
     from (select c.*,b.offset_cents,b.offset_cents>0 has_balance from product_credits c
      cross join lateral(select sum(z.cents) offset_cents from product_credit_parts z where z.credit_id=c.id and z.method='Invoice balance') b
      where c.invoice_id=i.id and c.posted_at is not null) past;
   select id into strict debtor from accounting_accounts where active and system_key='accounts_receivable';
   select id into strict ar from accounting_accounts where active and system_key='sales_revenue';
   select id into strict tax from accounting_accounts where active and system_key='gst_collected';
   select id into strict bank from accounting_accounts where active and system_key='bank';
   insert into accounting_journals(journal_date,reference,description,source_type,source_id,status,posted_at,posted_by)
   values(d,ref,'Credit against '||i.invoice_number,'product_credit',x.id::text,'posted',now(),x.actor) returning id into j;
   insert into accounting_journal_lines(journal_id,account_id,description,debit,credit,sort_order)
   select j,k,label,dr,cr,pos from (values(ar,'Sales credit',a-g,0::numeric,0),(tax,'GST credit',g,0,1),(bank,'Refund via original receipts',0,a-reduction,2),(debtor,'Invoice balance credit',0,reduction,5)) v(k,label,dr,cr,pos) where dr+cr>0;
 end if;
 if x.restock then
   select sum(abs(quantity)*unit_cost)/sum(abs(quantity)) into strict cost from accounting_inventory_movements
    where order_id=i.order_id and product_id=l.product_id and movement_type='sale'
    having sum(abs(quantity))>=x.qty+coalesce((select sum(quantity) from accounting_inventory_movements where order_id=i.order_id and product_id=l.product_id and movement_type='return_in'),0);
   update products set stock=coalesce(stock,0)+x.qty where id=l.product_id;
   if not found then raise exception 'Missing stock item'; end if;
   insert into accounting_inventory_movements(product_id,order_id,movement_type,quantity,unit_cost,total_cost,reference,journal_id,movement_date)
    values(l.product_id,i.order_id,'return_in',x.qty,cost,round(cost*x.qty,2),ref,j,d);
   if cost>0 then
     select id into strict inv from accounting_accounts where active and system_key='inventory';
     select id into strict cogs from accounting_accounts where active and code='5000';
     insert into accounting_journal_lines(journal_id,account_id,description,debit,credit,sort_order)
     values(j,inv,ref||' stock returned',round(cost*x.qty,2),0,3),(j,cogs,ref||' cost reversal',0,round(cost*x.qty,2),4);
   end if;
 end if;
 update product_credits set posted_at=now(),journal_id=j,gst=g where id=x.id;
 if reduction>0 then
   update accounting_invoices set total=total-reduction, gst_amount=gst_amount-round(g*reduction/a,2),
    subtotal=subtotal-reduction+round(g*reduction/a,2),status=case when total-reduction=paid_amount then 'paid' else 'issued' end,
    updated_at=now() where id=i.id;
 end if;
 return true;
end $$;

create function public.guard_pending_balance_credit() returns trigger language plpgsql set search_path=public,pg_temp as $$
begin
 if exists(select from product_credits c join product_credit_parts p on p.credit_id=c.id where c.invoice_id=old.id and c.posted_at is null and p.method='Invoice balance') then raise exception 'Complete pending invoice credit first'; end if;
 return new;
end $$;
create trigger pending_balance_credit before update of paid_amount,total,status on public.accounting_invoices for each row execute function public.guard_pending_balance_credit();

revoke all on product_credits,product_credit_parts,product_credit_sources,product_credit_lines from public,anon,authenticated;
grant select,insert,update on product_credits,product_credit_parts to service_role;
grant select on product_credit_sources,product_credit_lines to service_role;
revoke all on function reserve_product_credit(uuid,bigint,bigint,text,integer,bigint,text,boolean,uuid),confirm_product_credit(uuid,text,uuid,text,bigint) from public,anon,authenticated;
grant execute on function reserve_product_credit(uuid,bigint,bigint,text,integer,bigint,text,boolean,uuid),confirm_product_credit(uuid,text,uuid,text,bigint) to service_role;
create table public.invoice_activity (
 id bigint generated always as identity primary key,
 invoice_id bigint not null references public.accounting_invoices(id) on delete cascade,
 kind text not null check(kind in ('view','historical','sent','simulation')),
 occurred_at timestamptz not null default now()
);
create index invoice_activity_recent on public.invoice_activity(invoice_id,occurred_at desc);
alter table public.invoice_activity enable row level security;
revoke all on public.invoice_activity from public,anon,authenticated;
grant select,insert on public.invoice_activity to service_role;

insert into public.invoice_activity(invoice_id,kind,occurred_at)
 select i.id,'historical',a.created_at from public.site_analytics_events a
 join public.accounting_invoices i on a.path='/invoice/'||i.public_token::text;
update public.site_analytics_events set path='/invoice/redacted',content_slug=null,page_title='Online invoice'
 where path ~* '^/invoice/';
create function public.record_invoice_visit(link uuid) returns void
language plpgsql security invoker set search_path=public,pg_temp as $$
declare inv bigint;
begin
 select id into inv from accounting_invoices where public_token=link and status in ('issued','paid') for update;
 if inv is null then return; end if;
 if not exists(select from invoice_activity where invoice_id=inv and kind='view' and occurred_at>clock_timestamp()-interval '30 seconds') then
   insert into invoice_activity(invoice_id,kind) values(inv,'view');
 end if;
end $$;
create function public.invoice_activity_snapshot(ids bigint[], detail bigint) returns jsonb
language sql stable security invoker set search_path=public,pg_temp as $$
 with visits as (
 select invoice_id,count(*) views,min(occurred_at) first_seen,max(occurred_at) last_seen
 from invoice_activity where invoice_id=any(ids) and kind in ('view','historical') group by invoice_id
 ), events as (
 select occurred_at as stamp,case kind when 'sent' then 'Invoice emailed' when 'simulation' then 'Email simulated' when 'historical' then 'Invoice link visited (historical)' else 'Online invoice viewed' end label,null::numeric amount from invoice_activity where invoice_id=detail
 union all select created_at,'Payment received · '||payment_method,amount from accounting_customer_payments where invoice_id=detail
 union all select created_at,'Paid order recorded',paid_amount from accounting_invoices where id=detail and order_id is not null and paid_amount>0 and not exists(select from accounting_customer_payments where invoice_id=detail)
 union all select posted_at,'Credit applied · CN-'||number,cents/100.0 from product_credits where invoice_id=detail and posted_at is not null
 union all select r.created_at,'Stripe refund',r.amount from accounting_stripe_refunds r where r.invoice_id=detail and not exists(select from product_credit_parts p where p.confirmation=r.stripe_refund_id)
 union all select created_at,'Invoice created',null from accounting_invoices where id=detail
 )
 select jsonb_build_object('summary',coalesce((select jsonb_object_agg(invoice_id,to_jsonb(v)) from visits v),'{}'::jsonb),
 'events',coalesce((select jsonb_agg(e order by stamp desc) from (select * from events order by stamp desc limit 50) e),'[]'::jsonb))
$$;
revoke all on function public.record_invoice_visit(uuid),public.invoice_activity_snapshot(bigint[],bigint) from public,anon,authenticated;
grant execute on function public.record_invoice_visit(uuid),public.invoice_activity_snapshot(bigint[],bigint) to service_role;

alter table public.product_credit_parts
 add column stripe_state text check(stripe_state in ('submitting','pending','requires_action','failed','canceled','succeeded','unknown')),
 add column stripe_reference text,
 add column stripe_updated_at timestamptz;

create function public.skip_invoice_analytics() returns trigger language plpgsql set search_path=pg_catalog as $$
begin
 if new.path ~* '^/invoice/' then return null; end if;
 return new;
end $$;
create trigger skip_invoice_analytics before insert on public.site_analytics_events for each row execute function public.skip_invoice_analytics();
notify pgrst, 'reload schema';
