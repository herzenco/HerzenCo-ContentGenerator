-- The connector uses a dedicated bearer token. No database service key or user
-- session is issued to the client. Keep all privileged code in the private schema.
create function private.require_grokbot_connector(p_token text) returns uuid
language plpgsql stable security invoker set search_path='' as $$
declare actor_id uuid;
begin
  if p_token is null or length(p_token) <> 64 or not exists (
    select 1 from private.integration_secret_hashes
    where name = 'grokbot_mcp' and digest = encode(extensions.digest(p_token, 'sha256'), 'hex')
  ) then
    raise exception 'connector_unauthorized' using errcode = '42501';
  end if;

  select u.id into actor_id from auth.users u
  join private.content_operator_allowlist a on a.email = lower(u.email)
  where a.email = 'herzen@herzenco.co' and a.role in ('admin', 'publisher')
    and u.email_confirmed_at is not null and (u.banned_until is null or u.banned_until <= now())
    and u.raw_app_meta_data->>'role' in ('admin', 'publisher');
  if not found then
    raise exception 'connector_unauthorized' using errcode = '42501';
  end if;
  return actor_id;
end; $$;
revoke all on function private.require_grokbot_connector(text) from public, anon, authenticated;

create function private.grokbot_articles(p_token text, p_limit integer) returns jsonb
language plpgsql stable security definer set search_path='' as $$
begin
  perform private.require_grokbot_connector(p_token);
  return coalesce((select jsonb_agg(to_jsonb(article) order by article."updatedAt" desc, article.id)
    from (
      select c.id, c.status, v.version, v.title, v.excerpt, c.updated_at as "updatedAt",
        c.published_url as "publishedUrl", c.publication_sync_status as "publicationSyncStatus"
      from public.content_items c
      join public.properties p on p.id = c.property_id
      cross join lateral (
        select version, title, excerpt from public.content_versions
        where content_item_id = c.id order by version desc limit 1
      ) v
      where p.slug = 'herzenco' and p.active and c.type = 'article'
        and c.status in ('needs_review', 'approved', 'published')
      order by c.updated_at desc, c.id limit least(greatest(p_limit, 1), 50)
    ) article), '[]'::jsonb);
end; $$;

create function private.grokbot_publish_article(p_token text, p_id uuid, p_version integer) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
  actor_id uuid := private.require_grokbot_connector(p_token);
  item public.content_items%rowtype;
  revision public.content_versions%rowtype;
  article_slug text;
  published jsonb;
begin
  select c.* into item from public.content_items c join public.properties p on p.id = c.property_id
  where c.id = p_id and p.slug = 'herzenco' and p.active and c.type = 'article' for update of c;
  if not found then raise exception 'article_not_found'; end if;

  select * into revision from public.content_versions
  where content_item_id = item.id order by version desc limit 1;
  if not found or revision.version is distinct from p_version then raise exception 'article_version_changed'; end if;

  if item.status = 'published' then
    return jsonb_build_object('id', item.id, 'version', revision.version, 'status', 'published',
      'publishedUrl', item.published_url, 'publishedAt', item.published_at, 'alreadyPublished', true,
      'requestBuild', item.publication_sync_status is distinct from 'synced' and exists (
        select 1 from public.content_audit_events where content_item_id = item.id
        and action = 'content.publish_via_mcp' and content_version = revision.version
      ));
  end if;
  if item.status not in ('needs_review', 'approved') then raise exception 'article_not_ready_for_review'; end if;

  article_slug := trim(both '-' from left(regexp_replace(lower(revision.title), '[^a-z0-9]+', '-', 'g'), 160));
  published := public.publish_shared_article(item.id, actor_id, coalesce(item.slug, nullif(article_slug, ''), 'article-' || item.id));
  insert into public.content_audit_events
    (content_item_id, actor_user_id, actor_email, actor_type, action, content_version, metadata)
  select item.id, actor_id, email, 'agent', 'content.publish_via_mcp', revision.version,
    jsonb_build_object('connector', 'grokbot', 'published_url', published->>'publishedUrl')
  from auth.users where id = actor_id;

  return (published - 'deployHookUrl') || jsonb_build_object('version', revision.version,
    'status', 'published', 'alreadyPublished', false, 'requestBuild', true);
end; $$;

create function private.grokbot_website_analytics(p_token text, p_days integer) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare
  end_date date := (now() at time zone 'utc')::date;
  start_date date;
begin
  perform private.require_grokbot_connector(p_token);
  if p_days is null or p_days not in (7, 30) then raise exception 'invalid_reporting_period'; end if;
  start_date := end_date - (p_days - 1);
  return (public.website_metric_report(start_date) - 'rows') ||
    jsonb_build_object('source', 'first_party', 'startDateUtc', start_date, 'endDateUtc', end_date);
end; $$;

create function public.grokbot_articles(p_token text, p_limit integer) returns jsonb
language sql stable security invoker set search_path='' as $$
  select private.grokbot_articles(p_token, p_limit);
$$;
create function public.grokbot_publish_article(p_token text, p_id uuid, p_version integer) returns jsonb
language sql security invoker set search_path='' as $$
  select private.grokbot_publish_article(p_token, p_id, p_version);
$$;
create function public.grokbot_website_analytics(p_token text, p_days integer) returns jsonb
language sql stable security invoker set search_path='' as $$
  select private.grokbot_website_analytics(p_token, p_days);
$$;

revoke all on function private.grokbot_articles(text, integer), public.grokbot_articles(text, integer),
  private.grokbot_publish_article(text, uuid, integer), public.grokbot_publish_article(text, uuid, integer),
  private.grokbot_website_analytics(text, integer), public.grokbot_website_analytics(text, integer)
  from public, anon, authenticated;
grant execute on function private.grokbot_articles(text, integer), public.grokbot_articles(text, integer),
  private.grokbot_publish_article(text, uuid, integer), public.grokbot_publish_article(text, uuid, integer),
  private.grokbot_website_analytics(text, integer), public.grokbot_website_analytics(text, integer) to anon;
