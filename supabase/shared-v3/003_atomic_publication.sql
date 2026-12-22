-- Publication changes commit together; saved versions remain immutable.
create function public.publish_shared_article(p_content_id uuid,p_actor_user_id uuid,p_slug text)
returns jsonb language plpgsql security invoker set search_path='' as $$
declare item public.content_items%rowtype; v public.content_versions%rowtype;
 property public.properties%rowtype; moment timestamptz:=now(); final_slug text; final_url text; actor_email text;
begin
 if p_slug !~ '^[a-z0-9]+(-[a-z0-9]+)*$' then raise exception 'invalid_slug'; end if;
 select * into item from public.content_items where id=p_content_id for update;
 if not found then raise exception 'content_not_found'; end if;
 if item.status='unpublished' then raise exception 'use_republish_endpoint'; end if;
 if p_actor_user_id is null then
  if item.status<>'scheduled' or item.publish_at>now() then raise exception 'scheduled_publication_required'; end if;
 else
  select email into actor_email from auth.users where id=p_actor_user_id and email_confirmed_at is not null
   and raw_app_meta_data->>'role' in ('admin','publisher') and lower(email) like '%@herzenco.co';
  if not found then raise exception 'publisher_required'; end if;
 end if;
 select * into v from public.content_versions where content_item_id=item.id order by version desc limit 1;
 if not found or length(trim(v.body_mdx))=0 then raise exception 'content_version_missing'; end if;
 select * into property from public.properties where id=item.property_id and active;
 if not found then raise exception 'property_not_found'; end if;
 final_slug:=coalesce(item.slug,p_slug);
 final_url:=rtrim(property.base_url,'/')||'/resources/'||final_slug||'/';
 update public.content_items set status='published',slug=final_slug,published_at=coalesce(published_at,moment),publish_at=null,
  published_url=final_url,publication_sync_status='pending',publication_sync_error=null,publication_sync_updated_at=moment where id=item.id;
 insert into public.published_content_feed(id,property_slug,type,slug,title,body_mdx,excerpt,meta_title,meta_description,
 faq,json_ld,hero_image_url,published_at,updated_at,visible)
 values(item.id,property.slug,item.type,final_slug,v.title,v.body_mdx,v.excerpt,v.meta_title,v.meta_description,
 v.faq,v.json_ld,item.hero_image_url,coalesce(item.published_at,moment),moment,true)
 on conflict(id) do update set title=excluded.title,body_mdx=excluded.body_mdx,excerpt=excluded.excerpt,
 meta_title=excluded.meta_title,meta_description=excluded.meta_description,faq=excluded.faq,json_ld=excluded.json_ld,
 hero_image_url=excluded.hero_image_url,updated_at=excluded.updated_at,visible=true;
 insert into public.content_audit_events(content_item_id,actor_user_id,actor_email,actor_type,action,content_version,changes,metadata)
 values(item.id,p_actor_user_id,coalesce(actor_email,'system@herzenco.co'),case when p_actor_user_id is null then 'system' else 'user' end,
 'content.publish',v.version,jsonb_build_array(jsonb_build_object('field','status','before',item.status,'after','published')),
 jsonb_build_object('published_url',final_url,'source','shared_v3'));
 return jsonb_build_object('id',item.id,'slug',final_slug,'publishedAt',coalesce(item.published_at,moment),
 'publishedUrl',final_url,'property',property.slug,'deployHookUrl',property.revalidate_url);
end; $$;
revoke all on function public.publish_shared_article(uuid,uuid,text) from public,anon,authenticated;
grant execute on function public.publish_shared_article(uuid,uuid,text) to service_role;
