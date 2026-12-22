-- Shared website metrics, public feed revision identity, and verified owner access.
create schema if not exists private;
revoke all on schema private from public, anon, authenticated;
create table private.content_operator_allowlist (
 email text primary key, role text not null check (role in ('admin','publisher','reviewer','editor','viewer'))
);
insert into private.content_operator_allowlist(email,role) values ('herzen@herzenco.co','admin') on conflict do nothing;
grant usage on schema private to supabase_auth_admin;
grant select on private.content_operator_allowlist to supabase_auth_admin;
create function private.assign_verified_content_role() returns trigger
language plpgsql security invoker set search_path = '' as $$
declare operator_role text;
begin
 if new.email_confirmed_at is not null then
  select role into operator_role from private.content_operator_allowlist where email=lower(new.email);
  if operator_role is not null then
   new.raw_app_meta_data=coalesce(new.raw_app_meta_data,'{}'::jsonb)||jsonb_build_object('role',operator_role);
  end if;
 end if;
 return new;
end; $$;
grant execute on function private.assign_verified_content_role() to supabase_auth_admin;
create trigger assign_verified_content_role before insert or update of email_confirmed_at on auth.users
for each row execute function private.assign_verified_content_role();

alter table public.published_content_feed add column revision integer not null default 1,
 add column revision_digest text;
create function public.set_feed_revision() returns trigger
language plpgsql security invoker set search_path = '' as $$
begin
 select coalesce(max(version),1) into new.revision from public.content_versions where content_item_id=new.id;
 new.revision_digest=encode(extensions.digest(new.body_mdx,'sha256'),'hex');
 return new;
end; $$;
create trigger set_feed_revision before insert or update on public.published_content_feed
for each row execute function public.set_feed_revision();

create table public.website_metrics_daily (
 date date not null, page_path text not null, event_name text not null,
 event_count bigint not null default 0 check(event_count>=0),
 active_seconds bigint not null default 0 check(active_seconds>=0),
 primary key(date,page_path,event_name)
);
create table private.metric_receipts (
 event_id uuid not null, event_name text not null, received_at timestamptz not null default now(),
 primary key(event_id,event_name)
);
alter table public.website_metrics_daily enable row level security;
alter table private.metric_receipts enable row level security;
create policy "Content team reads website metrics" on public.website_metrics_daily for select to authenticated
 using(public.has_app_role('admin','publisher','reviewer','editor','viewer'));
revoke all on public.website_metrics_daily from anon;
grant select on public.website_metrics_daily to authenticated;
grant all on public.website_metrics_daily,private.metric_receipts to service_role;
grant usage on schema private to service_role;
create function public.record_website_metric(p_event_id uuid,p_event_name text,p_page_path text,p_active_seconds integer default 0)
returns void language plpgsql security invoker set search_path = '' as $$
declare accepted integer; article_id uuid;
begin
 if p_event_name not in ('page_viewed','page_engagement_completed','lead_cta_clicked','inquiry_submitted')
 or p_page_path !~ '^/[a-zA-Z0-9/_-]*$' or length(p_page_path)>300 or p_active_seconds not between 0 and 86400
 then raise exception 'invalid_metric'; end if;
 insert into private.metric_receipts(event_id,event_name) values(p_event_id,p_event_name) on conflict do nothing;
 get diagnostics accepted=row_count;
 if accepted=0 then return; end if;
 insert into public.website_metrics_daily(date,page_path,event_name,event_count,active_seconds)
 values((now() at time zone 'utc')::date,p_page_path,p_event_name,1,case when p_event_name='page_engagement_completed' then p_active_seconds else 0 end)
 on conflict(date,page_path,event_name) do update set event_count=public.website_metrics_daily.event_count+1,
 active_seconds=public.website_metrics_daily.active_seconds+excluded.active_seconds;
 if p_event_name='page_viewed' and p_page_path ~ '^/resources/[a-z0-9-]+/?$' then
  select f.id into article_id from public.published_content_feed f where f.property_slug='herzenco'
   and f.slug=split_part(p_page_path,'/',3) and f.visible and f.type='article';
  if article_id is not null then
   insert into public.content_metrics_daily(content_item_id,date,pageviews)
   values(article_id,(now() at time zone 'utc')::date,1)
   on conflict(content_item_id,date) do update set pageviews=public.content_metrics_daily.pageviews+1;
  end if;
 end if;
end; $$;
revoke all on function public.record_website_metric(uuid,text,text,integer) from public,anon,authenticated;
grant execute on function public.record_website_metric(uuid,text,text,integer) to service_role;

-- Initialize this property once. No authored content, existing brand data, or IDs are replaced.
insert into public.properties(name,slug,base_url,language,active)
 values('Herzen Co.','herzenco','https://www.herzenco.co','en',true) on conflict do nothing;
insert into public.brand_profiles(property_id,voice_description,audience,content_pillars,banned_topics_claims,style_examples,cta_defaults)
 select id,'Direct, human, practical, specific. Speak as an embedded execution partner. Explain concrete operating problems and useful changes without hype.',
 'Non-technical founders and lean digital teams who need clear priorities, accountable product leadership, and reliable execution.',
 '["Fractional product leadership","Stakeholder and developer communication","Execution ownership","Product priorities","Delivery risk"]'::jsonb,
 '["Invented customer stories","Unsupported metrics or claims","Xyren or Xelerate positioning","Generic productivity advice"]'::jsonb,
 array['The team can be shipping every week and still not be making progress. Priorities need an owner, not another status meeting.'],
 '{"guidance":"Invite readers to discuss their product and team at https://www.herzenco.co/contact/ when relevant."}'::jsonb
 from public.properties where slug='herzenco' on conflict do nothing;
