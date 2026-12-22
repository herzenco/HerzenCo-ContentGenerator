-- Human writing uses the signed-in user's RLS permissions. Anonymous backend jobs
-- receive only narrow, secret-authenticated operations; no service key is copied.
create table private.integration_secret_hashes(name text primary key,digest text not null);
revoke all on private.integration_secret_hashes from public,anon,authenticated;

grant usage on schema private to authenticated,anon;
create function private.ingest_shared_metric(p_secret text,p_event_id uuid,p_event_name text,p_page_path text,p_active_seconds integer)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not exists(select 1 from private.integration_secret_hashes where name='metrics' and digest=encode(extensions.digest(p_secret,'sha256'),'hex')) then raise exception 'unauthorized'; end if;
 perform public.record_website_metric(p_event_id,p_event_name,p_page_path,p_active_seconds);
end; $$;
create function public.ingest_shared_metric(p_secret text,p_event_id uuid,p_event_name text,p_page_path text,p_active_seconds integer)
returns void language sql security invoker set search_path='' as $$
 select private.ingest_shared_metric(p_secret,p_event_id,p_event_name,p_page_path,p_active_seconds);
$$;
revoke all on function private.ingest_shared_metric(text,uuid,text,text,integer) from public;
revoke all on function public.ingest_shared_metric(text,uuid,text,text,integer) from public;
grant execute on function private.ingest_shared_metric(text,uuid,text,text,integer),public.ingest_shared_metric(text,uuid,text,text,integer) to anon;

create function private.publish_current_article(p_content_id uuid,p_actor_user_id uuid,p_slug text)
returns jsonb language plpgsql security definer set search_path='' as $$
begin
 if auth.uid() is null or auth.uid()<>p_actor_user_id or not public.has_app_role('admin','publisher') then raise exception 'publisher_required'; end if;
 return public.publish_shared_article(p_content_id,p_actor_user_id,p_slug);
end; $$;
create function public.publish_current_article(p_content_id uuid,p_actor_user_id uuid,p_slug text)
returns jsonb language sql security invoker set search_path='' as $$ select private.publish_current_article(p_content_id,p_actor_user_id,p_slug); $$;
revoke all on function private.publish_current_article(uuid,uuid,text),public.publish_current_article(uuid,uuid,text) from public;
grant execute on function private.publish_current_article(uuid,uuid,text),public.publish_current_article(uuid,uuid,text) to authenticated;

create function private.unpublish_current_content(p_content_id uuid,p_actor_user_id uuid,p_actor_email text,p_reason text default null)
returns jsonb language plpgsql security definer set search_path='' as $$
begin
 if auth.uid() is null or auth.uid()<>p_actor_user_id or not public.has_app_role('admin','publisher') then raise exception 'publisher_required'; end if;
 return public.unpublish_content_item(p_content_id,p_actor_user_id,p_actor_email,p_reason);
end; $$;
create function public.unpublish_current_content(p_content_id uuid,p_actor_user_id uuid,p_actor_email text,p_reason text default null)
returns jsonb language sql security invoker set search_path='' as $$ select private.unpublish_current_content(p_content_id,p_actor_user_id,p_actor_email,p_reason); $$;
revoke all on function private.unpublish_current_content(uuid,uuid,text,text),public.unpublish_current_content(uuid,uuid,text,text) from public;
grant execute on function private.unpublish_current_content(uuid,uuid,text,text),public.unpublish_current_content(uuid,uuid,text,text) to authenticated;

create function private.republish_current_content(p_content_id uuid,p_actor_user_id uuid,p_actor_email text)
returns jsonb language plpgsql security definer set search_path='' as $$
begin
 if auth.uid() is null or auth.uid()<>p_actor_user_id or not public.has_app_role('admin','publisher') then raise exception 'publisher_required'; end if;
 return public.republish_content_item(p_content_id,p_actor_user_id,p_actor_email);
end; $$;
create function public.republish_current_content(p_content_id uuid,p_actor_user_id uuid,p_actor_email text)
returns jsonb language sql security invoker set search_path='' as $$ select private.republish_current_content(p_content_id,p_actor_user_id,p_actor_email); $$;
revoke all on function private.republish_current_content(uuid,uuid,text),public.republish_current_content(uuid,uuid,text) from public;
grant execute on function private.republish_current_content(uuid,uuid,text),public.republish_current_content(uuid,uuid,text) to authenticated;

create function private.publish_shared_due(p_secret text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare item record; published jsonb; result jsonb:='[]'::jsonb;
begin
 if not exists(select 1 from private.integration_secret_hashes where name='cron' and digest=encode(extensions.digest(p_secret,'sha256'),'hex')) then raise exception 'unauthorized'; end if;
 for item in select id,slug from public.content_items where status='scheduled' and publish_at<=now() order by publish_at limit 25 for update skip locked loop
  -- Scheduled items must already have a stable slug from approval.
  published:=public.publish_shared_article(item.id,null,coalesce(item.slug,'scheduled-'||item.id::text));
  result:=result||jsonb_build_array(published);
 end loop;
 return result;
end; $$;
create function public.publish_shared_due(p_secret text) returns jsonb
language sql security invoker set search_path='' as $$ select private.publish_shared_due(p_secret); $$;
revoke all on function private.publish_shared_due(text),public.publish_shared_due(text) from public;
grant execute on function private.publish_shared_due(text),public.publish_shared_due(text) to anon;

create policy "Human actors append content audit" on public.content_audit_events for insert to authenticated
 with check(actor_user_id=auth.uid() and actor_type='user' and public.has_app_role('admin','publisher','reviewer','editor'));
grant insert on public.content_audit_events to authenticated;
create policy "Human actors append operation audit" on public.agent_audit_log for insert to authenticated
 with check(actor_user_id=auth.uid() and api_key_id is null and public.has_app_role('admin','publisher','reviewer','editor'));
grant insert on public.agent_audit_log to authenticated;
create policy "Editors append feedback" on public.property_feedback_rules for insert to authenticated
 with check(created_by=auth.uid() and public.has_app_role('admin','publisher','reviewer','editor'));
grant insert on public.property_feedback_rules to authenticated;
create policy "Editors append research" on public.property_research_entries for insert to authenticated
 with check(created_by=auth.uid() and public.has_app_role('admin','publisher','reviewer','editor'));
create policy "Editors manage research lifecycle" on public.property_research_entries for update to authenticated
 using(public.has_app_role('admin','publisher','reviewer','editor')) with check(public.has_app_role('admin','publisher','reviewer','editor'));
grant insert,update on public.property_research_entries to authenticated;
create policy "Editors append research usage" on public.property_research_usage for insert to authenticated
 with check(public.has_app_role('admin','publisher','reviewer','editor'));
grant insert on public.property_research_usage to authenticated;
create policy "Reviewers reject review content" on public.content_items for update to authenticated
 using(status in ('draft','needs_review','in_qa','approved','failed') and public.has_app_role('reviewer'))
 with check(status='rejected' and public.has_app_role('reviewer'));
