begin;
do $test$
declare a jsonb; target bigint; orig boolean; r jsonb;
begin
 select jsonb_build_object('key',l.source_key,'sku',p.product_code,'name',p.name,'price',p.price,'blurb',p.blurb,'stock',p.stock),p.id,p.featured into strict a,target,orig
 from public.products p join kc_catalogue.links l on l.product_id=p.id where p.active and not p.has_variants and l.source_key='sku:'||upper(trim(p.product_code)) and p.featured=false limit 1;
 perform kc_catalogue.apply_items(jsonb_build_array(a||'{"featured":true}'));
 if (select featured from public.products where id=target) is distinct from true then raise exception 'Feature failed';end if;
 perform kc_catalogue.apply_items(jsonb_build_array(a));
 if (select featured from public.products where id=target) is distinct from true then raise exception 'Legacy flag lost'; end if;
 r:=kc_catalogue.apply_items(jsonb_build_array(a||'{"featured":false}'));
 if (r->>'updated')::int<>1 or (select featured from public.products where id=target) is distinct from false then raise exception 'Removal failed %',r;end if;
end $test$;
rollback;
