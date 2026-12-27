alter table public.accounting_payment_settings add column payto_enabled boolean not null default false,add column shop_checkout_enabled boolean not null default false;
create table public.live_order_transfer(
 order_id bigint primary key references public.orders(id),ticket uuid unique not null default gen_random_uuid(),
 method text not null check(method in ('PayTo','EFT')),reference text not null unique,
 sent_at timestamptz,finished boolean not null default false,checked_at timestamptz
);
alter table public.live_order_transfer enable row level security;
revoke all on public.live_order_transfer from public,anon,authenticated;
grant select,update,insert on public.live_order_transfer to service_role;
create function public.live_record_order(p_order jsonb,p_items jsonb,p_quote_id bigint,p_method text,p_reference text) returns jsonb language plpgsql set search_path='' as $$
declare result jsonb; oid bigint;
begin
 if p_method not in ('PayTo','EFT') or p_reference is null or (p_method='EFT' and (p_reference !~ '^KC-[A-F0-9]{12}$' or p_order->>'stripe_session_id' is distinct from 'eft:'||p_reference)) or (p_method='PayTo' and (p_reference !~ '^pi_[a-zA-Z0-9]+$' or p_order->>'stripe_session_id' !~ '^cs_live_[A-Za-z0-9]+$')) then raise exception 'Invalid reference';end if;
 result:=public.kc_process_stripe_order(p_order,p_items,p_quote_id);
 oid:=(result->>'order_id')::bigint;
 if not (result->>'duplicate')::boolean then
  if p_method='EFT' then update public.orders set status='pending' where id=oid; end if;
  insert into public.live_order_transfer(order_id,method,reference) values(oid,p_method,p_reference);
 end if;
 return result;
end $$;
create function public.live_order_packet(p_ticket uuid) returns jsonb language sql stable set search_path='' as $$
 select jsonb_build_object('id',o.id,'method',t.method,'reference',t.reference,'date',(o.created_at at time zone 'Australia/Sydney')::date,
 'customer',o.customer_name,'email',o.customer_email,'shipping',concat_ws(', ',o.shipping_address_line_1,o.shipping_address_line_2,o.shipping_suburb,o.shipping_state,o.shipping_postcode),
 'delivery',o.shipping_method,'freight',round(coalesce(o.shipping_cost,0)*100),'cents',round(o.total*100),
 'items',(select jsonb_agg(jsonb_build_object('code',i.product_code,'description',i.product_name,'qty',i.quantity,'cents',round(i.price*100)) order by i.id) from public.order_items i where i.order_id=o.id))
 from public.live_order_transfer t join public.orders o on t.order_id=o.id where t.ticket=p_ticket and o.status not in ('cancelled','refunded')
$$;
create function public.live_transfer_done(p_ticket uuid,p_paid boolean) returns void language plpgsql set search_path='' as $$
declare a public.live_order_transfer;
begin
 select * into strict a from public.live_order_transfer where ticket=p_ticket for update;
 if a.finished then return;end if;
 if p_paid and a.method='EFT' then update public.orders set status='paid' where id=a.order_id and status='pending';end if;
 update public.live_order_transfer set sent_at=coalesce(sent_at,now()),checked_at=now(),finished=(a.method='PayTo' or p_paid is true) where ticket=p_ticket;
end $$;
revoke execute on function public.live_record_order(jsonb,jsonb,bigint,text,text),public.live_order_packet(uuid),public.live_transfer_done(uuid,boolean) from public,anon,authenticated;
grant execute on function public.live_record_order(jsonb,jsonb,bigint,text,text),public.live_order_packet(uuid),public.live_transfer_done(uuid,boolean) to service_role;

alter table public.live_order_transfer add column billing jsonb;
create function public.live_transfer_billing() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if tg_op='UPDATE' and old.billing is not null then raise exception 'Order billing already captured';end if;
 -- Use account billing details only. A pickup location or gift recipient is never a payer.
 with matches as (
 select p.*,s.billing_address,s.phone sales_phone,s.company_name
 from public.orders o join auth.users u on u.id=o.user_id
 join public.customer_profiles p on lower(trim(p.email))=lower(trim(o.customer_email))
 left join public.sales_customers s on s.auth_user_id=p.id and lower(trim(s.email))=lower(trim(o.customer_email))
 where o.id=new.order_id and (p.user_id=o.user_id or p.id=o.user_id or
  (p.user_id is null and u.email_confirmed_at is not null and lower(trim(u.email))=lower(trim(o.customer_email))
   and s.auth_user_id=p.id and (s.user_id is null or s.user_id=o.user_id)))
 )
 select jsonb_strip_nulls(jsonb_build_object('first',first_name,'last',last_name,'company',coalesce(nullif(trim(business_name),''),company_name),
 'phone',coalesce(nullif(trim(phone),''),sales_phone),'address',coalesce(nullif(trim(billing_address),''),nullif(concat_ws(E'\n',nullif(trim(address_line_1),''),nullif(trim(address_line_2),''),nullif(trim(concat_ws(' ',suburb,state,postcode)),'')),''))))
 into new.billing from matches where (select count(*) from matches)=1;
 new.billing:=coalesce(new.billing,'{}'::jsonb);
 return new;
end $$;
revoke all on function public.live_transfer_billing() from public,anon,authenticated;
create trigger live_capture_billing before insert or update of billing on public.live_order_transfer for each row execute function public.live_transfer_billing();
CREATE OR REPLACE FUNCTION public.live_order_packet(p_ticket uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
 select jsonb_build_object('id',o.id,'method',t.method,'reference',t.reference,'date',(o.created_at at time zone 'Australia/Sydney')::date,
 'billing',t.billing,'customer',o.customer_name,'email',o.customer_email,'shipping',concat_ws(', ',o.shipping_address_line_1,o.shipping_address_line_2,o.shipping_suburb,o.shipping_state,o.shipping_postcode),
 'delivery',o.shipping_method,'freight',round(coalesce(o.shipping_cost,0)*100),'cents',round(o.total*100),
 'items',(select jsonb_agg(jsonb_build_object('code',i.product_code,'description',i.product_name,'qty',i.quantity,'cents',round(i.price*100)) order by i.id) from public.order_items i where i.order_id=o.id))
 from public.live_order_transfer t join public.orders o on t.order_id=o.id where t.ticket=p_ticket and o.status not in ('cancelled','refunded')
$function$
;
