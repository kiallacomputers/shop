set local lock_timeout='4s';
alter table public.accounting_payment_settings add column shop_card_enabled boolean not null default false;
alter table public.live_order_transfer drop constraint live_order_transfer_method_check,
 add column three_ds text,
 add constraint live_order_transfer_method_check check (
 (method in ('PayTo','EFT') and three_ds is null) or (method='Card' and three_ds is not distinct from 'authenticated'));
create table public.shop_card_exceptions(session_id text primary key,customer uuid not null,recorded timestamptz not null default now());
alter table public.shop_card_exceptions enable row level security;
revoke all on public.shop_card_exceptions from public,anon,authenticated;
grant select,insert on public.shop_card_exceptions to service_role;
CREATE OR REPLACE FUNCTION public.live_record_order(p_order jsonb, p_items jsonb, p_quote_id bigint, p_method text, p_reference text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare result jsonb; oid bigint;
begin
 if p_method='Card' and (p_order->>'three_ds' is distinct from 'authenticated' or p_order->>'stripe_session_id' is null or p_quote_id is not null) then raise exception 'Authenticated card required';end if;
 if p_method is null or p_method not in ('PayTo','EFT','Card') or p_reference is null or (p_method='EFT' and (p_reference !~ '^KC-[A-F0-9]{12}$' or p_order->>'stripe_session_id' is distinct from 'eft:'||p_reference)) or (p_method in ('PayTo','Card') and (p_reference !~ '^pi_[a-zA-Z0-9]+$' or p_order->>'stripe_session_id' !~ '^cs_live_[A-Za-z0-9]+$')) then raise exception 'Invalid reference';end if;
 result:=public.kc_process_stripe_order(p_order,p_items,p_quote_id);
 oid:=(result->>'order_id')::bigint;
 if not (result->>'duplicate')::boolean then
  if p_method='EFT' then update public.orders set status='pending' where id=oid; end if;
  insert into public.live_order_transfer(order_id,method,reference,three_ds) values(oid,p_method,p_reference,p_order->>'three_ds');
 end if;
 return result;
end $function$
;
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
 || case when t.method='Card' then jsonb_build_object('threeDS',t.three_ds) else '{}'::jsonb end
 from public.live_order_transfer t join public.orders o on t.order_id=o.id where t.ticket=p_ticket and o.status not in ('cancelled','refunded')
$function$
;
CREATE OR REPLACE FUNCTION public.live_transfer_done(p_ticket uuid, p_paid boolean)
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare a public.live_order_transfer;
begin
 select * into strict a from public.live_order_transfer where ticket=p_ticket for update;
 if a.finished then return;end if;
 if p_paid and a.method='EFT' then update public.orders set status='paid' where id=a.order_id and status='pending';end if;
 update public.live_order_transfer set sent_at=coalesce(sent_at,now()),checked_at=now(),finished=(a.method in ('PayTo','Card') or p_paid is true) where ticket=p_ticket;
end $function$
;
