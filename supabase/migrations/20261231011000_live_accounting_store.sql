CREATE OR REPLACE FUNCTION kc_catalogue.accounting_request(op text, zip text DEFAULT ''::text, known text DEFAULT ''::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO 'pg_catalog', 'kc_catalogue'
AS $function$
declare resp kc_catalogue.http_response; api text; reader text; payload jsonb;
begin
 select decrypted_secret into strict api from vault.decrypted_secrets where name='accounting_live_public_key';
 select decrypted_secret into strict reader from vault.decrypted_secrets where name='accounting_live_catalogue_read';
 perform kc_catalogue.http_set_curlopt('CURLOPT_TIMEOUT_MS','18000');
 select * into resp from kc_catalogue.http(('POST','https://ncxdkefyehxkidtzomeo.supabase.co/rest/v1/rpc/kc_live_store',array[kc_catalogue.http_header('apikey',api)],'application/json',jsonb_build_object('reader',reader,'operation',op,'postcode',zip,'known',known)::text)::kc_catalogue.http_request);
 if resp.status<>200 then raise exception 'Accounting returned HTTP %',resp.status; end if;
 payload:=resp.content::jsonb;
 return payload;
end $function$
;
revoke all on function kc_catalogue.accounting_request(text,text,text) from public,anon,authenticated;
CREATE OR REPLACE FUNCTION public.kc_live_delivery_policy(zip text DEFAULT ''::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare result jsonb;
begin
 if zip<>'' and zip !~ '^[0-9]{4}$' then raise exception 'Invalid postcode';end if;
 result:=kc_catalogue.accounting_request('delivery',zip);
 if jsonb_typeof(result->'freight') is distinct from 'object' then raise exception 'Delivery unavailable';end if;
 return result;
end $function$
;
revoke all on function public.kc_live_delivery_policy(text) from public,anon,authenticated;
grant execute on function public.kc_live_delivery_policy(text) to service_role;

CREATE OR REPLACE FUNCTION public.kc_live_cart_delivery(zip text, cart jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare payload jsonb; result jsonb;
begin
 if zip !~ '^[0-9]{4}$' or jsonb_typeof(cart) is distinct from 'array' or jsonb_array_length(cart) not between 1 and 100 then raise exception 'Invalid cart'; end if;
 select jsonb_agg(jsonb_build_object('key',l.source_key,'code',p.product_code,'qty',c.quantity)) into payload
 from jsonb_to_recordset(cart) c(id bigint,quantity int) join kc_catalogue.links l on l.product_id=c.id
 join public.products p on p.id=l.product_id
 where not l.hidden_by_accounting and p.active and coalesce(p.stock,0)<=0 and not coalesce(p.has_variants,false) and c.quantity between 1 and 100;
 if jsonb_array_length(payload) is distinct from jsonb_array_length(cart) then return public.kc_live_delivery_policy(zip);end if;
 result:=kc_catalogue.accounting_request('delivery',zip,payload::text);
 if jsonb_typeof(result->'freight') is distinct from 'object' then raise exception 'Delivery unavailable';end if;
 return result;
end $function$
;
revoke all on function public.kc_live_cart_delivery(text,jsonb) from public,anon,authenticated;
grant execute on function public.kc_live_cart_delivery(text,jsonb) to service_role;
CREATE OR REPLACE FUNCTION public.kc_live_store_photo(photo text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 if photo is null or length(photo)>100 or not exists(select from public.products p where p.active and p.images::jsonb ? ('https://shop.kiallacomputers.com.au/api/store-photo/'||photo)) then return null;end if;
 return kc_catalogue.accounting_request('photo','',photo);
end $function$
;
revoke all on function public.kc_live_store_photo(text) from public,anon,authenticated;
grant execute on function public.kc_live_store_photo(text) to service_role;
create table kc_catalogue.store_prices(product_id bigint primary key references public.products(id) on delete cascade,tiers jsonb not null,rrp numeric);
alter table kc_catalogue.store_prices enable row level security;
revoke all on kc_catalogue.store_prices from public,anon,authenticated;
create or replace function kc_catalogue.fetch_items() returns jsonb language plpgsql set search_path='pg_catalog','kc_catalogue' as $$
declare feed jsonb;
begin
 feed:=kc_catalogue.accounting_request('catalogue');
 if feed->>'version' is distinct from '2' or jsonb_typeof(feed->'items') is distinct from 'array' or exists(select from jsonb_array_elements(feed->'items') v where v->>'hidden' is distinct from 'true' and jsonb_typeof(v->'tiers') is distinct from 'object') then raise exception 'Invalid catalogue';end if;
 return feed->'items';
end $$;
CREATE OR REPLACE FUNCTION kc_catalogue.apply_items(items jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO 'pg_catalog', 'kc_catalogue'
AS $function$
declare
 adopting boolean; matches integer;
 gallery jsonb; r jsonb; p public.products%rowtype; prior kc_catalogue.links%rowtype;
 sku text; code text; target bigint; cat bigint; parent bigint; label text; slug_base text;
 title text; body text; sale numeric; qty int; stock_next int; added int:=0; changed int:=0; skipped int:=0; conflicts int:=0;
begin
 perform set_config('kc_catalogue.accounting_pull','1',true);
 if jsonb_typeof(items) is distinct from 'array' or jsonb_array_length(items)=0 then raise exception 'Empty catalogue';end if;
 if exists(select from jsonb_array_elements(items) i group by upper(trim(i->>'sku')) having count(*)>1)
 or exists(select from jsonb_array_elements(items) i group by i->>'key' having count(*)>1) then raise exception 'Duplicate items';end if;
 for r in select value from jsonb_array_elements(items) order by value->>'key' loop
  sku:=trim(r->>'sku'); code:=r->>'key'; title:=trim(r->>'name'); body:=trim(r->>'blurb');
  if code is distinct from 'sku:'||upper(sku) or nullif(sku,'') is null then skipped:=skipped+1;continue;end if;
  if r->'hidden'='true'::jsonb then
   -- Only act on an established link. Never create a listing for a hide instruction.
   select * into prior from links where source_key=code for update;
   if found and not prior.hidden_by_accounting then
    update public.products set active=false where id=prior.product_id and active;
    if found then
     update links set hidden_by_accounting=true,last_sync=now() where source_key=code;
     changed:=changed+1;
    end if;
   end if;
   continue;
  end if;
  sale:=(r->>'price')::numeric; qty:=(r->>'stock')::integer;
  if nullif(sku,'') is null or nullif(code,'') is null or nullif(title,'') is null or sale is null or sale<=0 or sale>99999999 or qty<0 or qty>32767 then
   skipped:=skipped+1;continue;
  end if;
  select * into prior from links where source_key=code;
  gallery:=case when case when jsonb_typeof(r->'images')='array' then
     jsonb_array_length(r->'images') between 1 and 4 and not exists(
      select from jsonb_array_elements_text(r->'images') as u(url)
      where url is null or length(url)>2048 or url ~ '[[:space:]]' or url !~ '^https://partner[.]leadersystems[.]com[.]au/Images/[^[:space:]]{1,}'
     ) else false end then r->'images' end;
  if gallery is not null then gallery:=kc_catalogue.local_images(gallery);end if;
  if jsonb_typeof(r->'photoIds')='array' and jsonb_array_length(r->'photoIds')>0 then
   select jsonb_agg('https://shop.kiallacomputers.com.au/api/store-photo/'||x order by ord) into gallery
   from jsonb_array_elements_text(r->'photoIds') with ordinality z(x,ord) where x ~ '^[a-zA-Z0-9_-]{1,100}$';
  end if;
  target:=prior.product_id;
  -- Match only an explicit publication. A hide request above never claims a listing.
  adopting:=false;
  if target is null then
   if code is distinct from 'sku:'||upper(sku) or exists(
    select from public.product_variants where upper(trim(product_code))=upper(sku)
   ) then skipped:=skipped+1;continue;end if;
   select count(*),min(id) into matches,target
   from public.products where upper(trim(product_code))=upper(sku);
   if matches>1 then skipped:=skipped+1;continue;end if;
   adopting:=matches=1;
  end if;
  if target is null or r->>'customCategory'='true' then
   parent:=null;cat:=null;
   foreach label in array array[r->>'category',r->>'subcategory'] loop
    if nullif(trim(label),'') is null then continue; end if;
    select id into cat from public.categories where lower(trim(name))=lower(trim(label)) and parent_id is not distinct from parent and active order by id limit 1;
    if cat is null then
     slug_base:=trim(both '-' from regexp_replace(lower(label),'[^a-z0-9]+','-','g'));
     if slug_base='' or exists(select from public.categories where slug=slug_base) then cat:=null;exit;end if;
     insert into public.categories(name,slug,parent_id,active) values(label,slug_base,parent,true) returning id into cat;
    end if;
    parent:=cat;
   end loop;
  else cat:=null;end if;
  if target is null then
   slug_base:=trim(both '-' from regexp_replace(lower(sku),'[^a-z0-9]+','-','g'));
   if cat is null or slug_base='' or exists(select from public.products where slug=slug_base) then skipped:=skipped+1;continue;end if;
   insert into public.products(name,product_code,slug,category_id,blurb,description,price,stock,brand,mpn,gtin,images,active,featured,refurbished,
    leader_stock_vic,leader_stock_nsw,leader_stock_qld,leader_stock_sa,leader_stock_wa)
   values(title,sku,slug_base,cat,coalesce(body,title),jsonb_build_array(jsonb_build_object('type','paragraph','text',coalesce(body,title)))::json,
    sale::text,coalesce(qty,0),r->>'brand',r->>'mpn',r->>'gtin',
    coalesce(gallery,'[]'::jsonb)::json,
    true,coalesce(r->'featured'='true'::jsonb,false),false,coalesce((r#>>'{warehouse,VIC}')::int,0),coalesce((r#>>'{warehouse,NSW}')::int,0),
    coalesce((r#>>'{warehouse,QLD}')::int,0),coalesce((r#>>'{warehouse,SA}')::int,0),coalesce((r#>>'{warehouse,WA}')::int,0))
    returning id into target;
   added:=added+1;
  else
   select * into p from public.products where id=target for update;
   if not found or (not p.active and not coalesce(prior.hidden_by_accounting,false)) or p.has_variants or upper(trim(p.product_code)) is distinct from upper(sku)
    or exists(select from public.product_variants where product_id=target)
    or exists(select from links where product_id=target and source_key<>code) then skipped:=skipped+1;continue;end if;
   if adopting then
    -- Retain the shop row, slug, order references, manual gallery and independent stock.
    prior.last_title:=coalesce(p.name,'');
    prior.last_blurb:=coalesce(p.blurb,'');
    if coalesce(p.images::jsonb,'[]'::jsonb)='[]'::jsonb then
     prior.last_supplier_images:=p.images::jsonb;
     if prior.last_supplier_images is null and gallery is not null then
      update public.products set images=gallery::json where id=target;
      p.images:=gallery::json;
      prior.last_supplier_images:=gallery;
     end if;
    end if;
   end if;
   if prior.hidden_by_accounting then
    update public.products set active=true where id=target and not active;
    update links set hidden_by_accounting=false where source_key=code;
   end if;
   -- Preserve any manually edited gallery, including a deliberate removal.
   if prior.last_supplier_images is null or p.images::jsonb is distinct from prior.last_supplier_images or gallery is null then
    gallery:=prior.last_supplier_images;
   elsif gallery is distinct from prior.last_supplier_images then
    update public.products set images=gallery::json where id=target;
   end if;
   stock_next:=p.stock;
   if qty is not null and qty<>p.stock then
    if prior.last_stock is not null and prior.last_stock=p.stock then stock_next:=qty;
    else conflicts:=conflicts+1;qty:=prior.last_stock;end if;
   end if;
   update public.products set
    featured=case when jsonb_typeof(r->'featured')='boolean' then (r->>'featured')::boolean else p.featured end,
    price=case when p.price::numeric<>sale then sale::text else p.price end,stock=stock_next,
    name=case when prior.last_title is not null and prior.last_title<>title then title else p.name end,
    blurb=case when prior.last_blurb is not null and prior.last_blurb<>body and body<>'' then body else p.blurb end
   where id=target and ((jsonb_typeof(r->'featured')='boolean' and p.featured is distinct from (r->'featured'='true'::jsonb)) or p.price::numeric<>sale or stock_next<>p.stock or prior.last_title<>title or (prior.last_blurb<>body and body<>''));
   if found or adopting or prior.hidden_by_accounting or gallery is distinct from prior.last_supplier_images then changed:=changed+1;end if;
  end if;
  if (r->>'warehouseAt')::timestamptz between now()-interval '36 hours' and now()+interval '1 minute' then
   update public.products set
    leader_stock_updated_at=(r->>'warehouseAt')::timestamptz,
    leader_stock_vic=coalesce((r#>>'{warehouse,VIC}')::int,0),
    leader_stock_nsw=coalesce((r#>>'{warehouse,NSW}')::int,0),
    leader_stock_qld=coalesce((r#>>'{warehouse,QLD}')::int,0),
    leader_stock_sa=coalesce((r#>>'{warehouse,SA}')::int,0),
    leader_stock_wa=coalesce((r#>>'{warehouse,WA}')::int,0),
    buy_price_ex_gst=coalesce((r->>'dealerCost')::numeric,buy_price_ex_gst)
   where id=target and (leader_stock_updated_at is null or leader_stock_updated_at<(r->>'warehouseAt')::timestamptz);
  end if;
  if r ? 'supplierRrp' and r ? 'accountingCost' then
   insert into public.kc_discount_product_rules(product_id,supplier_rrp_inc_gst,accounting_cost_ex_gst)
   values(target,case when (r->>'supplierRrp')::numeric>0 then (r->>'supplierRrp')::numeric end,case when (r->>'accountingCost')::numeric>0 then (r->>'accountingCost')::numeric end)
   on conflict(product_id) do update set supplier_rrp_inc_gst=excluded.supplier_rrp_inc_gst,accounting_cost_ex_gst=excluded.accounting_cost_ex_gst;
  end if;

  if cat is not null then update public.products set category_id=cat where id=target and category_id is distinct from cat;end if;
  if jsonb_typeof(r->'description')='array' and jsonb_array_length(r->'description')>0 then
   update public.products set description=(r->'description')::json where id=target and description::jsonb is distinct from r->'description';
  end if;
  if jsonb_typeof(r->'tiers')='object' then
   insert into store_prices(product_id,tiers,rrp) values(target,r->'tiers',(r->>'supplierRrp')::numeric)
   on conflict(product_id) do update set tiers=excluded.tiers,rrp=excluded.rrp;
  end if;
  insert into links(source_key,product_id,last_stock,last_title,last_blurb,last_supplier_images,synced_parcel) values(code,target,qty,title,body,gallery,kc_catalogue.fill_parcel(target,r->'parcel',prior.synced_parcel))
  on conflict(source_key) do update set synced_parcel=excluded.synced_parcel,last_stock=excluded.last_stock,last_title=excluded.last_title,last_blurb=excluded.last_blurb,last_supplier_images=excluded.last_supplier_images,last_sync=now();
 end loop;
 perform set_config('kc_catalogue.accounting_pull','0',true);
 return jsonb_build_object('inserted',added,'updated',changed,'skipped',skipped,'conflicts',conflicts);
end $function$
;
;
CREATE OR REPLACE FUNCTION public.kc_priced_products(p_key text, p_ids bigint[] DEFAULT NULL::bigint[], p_categories bigint[] DEFAULT NULL::bigint[])
 RETURNS TABLE(id bigint, name text, details jsonb)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
with lvl as (select * from public.customer_pricing_levels where active and key=case when p_key='staff' then 'family' else p_key end), selected as (
select p.*,r.supplier_rrp_inc_gst, greatest(r.accounting_cost_ex_gst,p.buy_price_ex_gst,p.landed_cost_ex_gst) as verified_cost, r.excluded as product_excluded,r.max_discount_percent as product_cap,c.excluded as category_excluded,c.max_discount_percent as category_cap
from public.products p left join public.kc_discount_product_rules r on r.product_id=p.id left join public.kc_discount_category_rules c on c.category_id=p.category_id where (p_ids is null or p.id=any(p_ids)) and (p_categories is null or (p.active and p.category_id=any(p_categories))))
select p.id,p.name,case when sp.product_id is not null and not coalesce(p.product_excluded,false) and not coalesce(p.category_excluded,false) and p.product_cap is null and p.category_cap is null and not coalesce(p.has_variants,false) then
 jsonb_build_object('price',coalesce((sp.tiers->>case when p_key='staff' then 'family' else p_key end)::numeric,p.price::numeric),'standardPrice',p.price::numeric,'rrp',sp.rrp)
 else public.kc_discount_calculate(case when trim(p.price) ~ '^[0-9]+(\.[0-9]+)?$' then trim(p.price)::numeric else 0 end,p.supplier_rrp_inc_gst,p.verified_cost,case when p_key='standard' then 0 else least(coalesce(l.discount_percent,0),coalesce(p.product_cap,100),coalesce(p.category_cap,100)) end,coalesce(l.min_margin_percent,15),coalesce(l.min_profit,5),coalesce(l.fee_percent,0),coalesce(l.fee_fixed,0),coalesce(p.product_excluded,false) or coalesce(p.category_excluded,false) or p.has_variants is true)
end from selected p left join lvl l on true left join kc_catalogue.store_prices sp on sp.product_id=p.id
$function$
;
revoke all on function public.kc_priced_products(text,bigint[],bigint[]) from public,anon,authenticated;
grant execute on function public.kc_priced_products(text,bigint[],bigint[]) to service_role;
