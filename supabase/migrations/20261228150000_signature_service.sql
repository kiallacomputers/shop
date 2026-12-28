set local lock_timeout='4s';
alter table public.orders add column signature_service_confirmed_at timestamptz;
CREATE OR REPLACE FUNCTION public.live_order_packet(p_ticket uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
 select jsonb_build_object('id',o.id,'method',t.method,'reference',t.reference,'date',(o.created_at at time zone 'Australia/Sydney')::date,
 'billing',t.billing,'customer',o.customer_name,'email',o.customer_email,'shipping',concat_ws(', ',o.shipping_address_line_1,o.shipping_address_line_2,o.shipping_suburb,o.shipping_state,o.shipping_postcode),
 'serviceCode',o.shipping_service_code,'delivery',o.shipping_method,'freight',round(coalesce(o.shipping_cost,0)*100),'cents',round(o.total*100),
 'items',(select jsonb_agg(jsonb_build_object('code',i.product_code,'description',i.product_name,'qty',i.quantity,'cents',round(i.price*100)) order by i.id) from public.order_items i where i.order_id=o.id))
 || case when t.method='Card' then jsonb_build_object('threeDS',t.three_ds) else '{}'::jsonb end
 from public.live_order_transfer t join public.orders o on t.order_id=o.id where t.ticket=p_ticket and o.status not in ('cancelled','refunded')
$function$
;
