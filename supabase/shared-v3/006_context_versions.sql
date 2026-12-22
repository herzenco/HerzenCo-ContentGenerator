alter table public.brand_context_docs add column supersedes_id uuid references public.brand_context_docs(id) on delete restrict;
create function public.save_brand_context(p_property text,p_previous_id uuid,p_title text,p_body text,p_source text,p_active boolean,p_sort_order integer)
returns jsonb language plpgsql security invoker set search_path='' as $$
declare selected_property_id uuid; saved public.brand_context_docs%rowtype; previous public.brand_context_docs%rowtype;
begin
 if not public.has_app_role('admin') then raise exception 'admin_required'; end if;
 if length(p_title) not between 1 and 240 or length(p_body)>50000 or p_source not in ('written','upload') then raise exception 'invalid_document'; end if;
 select id into selected_property_id from public.properties where slug=p_property and active;
 if not found then raise exception 'property_not_found'; end if;
 if p_previous_id is not null then
  select * into previous from public.brand_context_docs d where d.id=p_previous_id and d.property_id=selected_property_id for update;
  if not found then raise exception 'document_not_found'; end if;
  if exists(select 1 from public.brand_context_docs where supersedes_id=p_previous_id) then raise exception 'document_changed_reload_before_saving'; end if;
  if previous.title=p_title and previous.content_md=p_body and previous.source=p_source then
   update public.brand_context_docs set active=p_active,sort_order=p_sort_order where id=p_previous_id returning * into saved;
   return to_jsonb(saved);
  end if;
 end if;
 insert into public.brand_context_docs(property_id,title,content_md,source,active,sort_order,supersedes_id)
 values(selected_property_id,p_title,p_body,p_source,p_active,p_sort_order,p_previous_id) returning * into saved;
 if p_previous_id is not null then update public.brand_context_docs set active=false where id=p_previous_id; end if;
 return to_jsonb(saved);
end; $$;
revoke all on function public.save_brand_context(text,uuid,text,text,text,boolean,integer) from public,anon;
grant execute on function public.save_brand_context(text,uuid,text,text,text,boolean,integer) to authenticated;
