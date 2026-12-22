-- Extend the connector with article-scoped authoring through the existing tables.
create or replace function private.grokbot_articles(p_token text, p_limit integer) returns jsonb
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
        and c.status in ('draft', 'needs_review', 'approved', 'published')
      order by c.updated_at desc, c.id limit least(greatest(p_limit, 1), 50)
    ) article), '[]'::jsonb);
end; $$;

create function private.grokbot_get_article(p_token text, p_id uuid) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare article jsonb;
begin
  perform private.require_grokbot_connector(p_token);
  select jsonb_build_object('id', c.id, 'status', c.status, 'slug', c.slug,
    'version', v.version, 'title', v.title, 'body', v.body_mdx, 'excerpt', v.excerpt,
    'comments', coalesce((select jsonb_agg(jsonb_build_object(
      'id', r.id, 'version', r.content_version, 'body', r.body, 'anchorText', r.anchor_text,
      'status', r.status, 'appliedInVersion', r.applied_in_version, 'createdAt', r.created_at
    ) order by r.created_at, r.id) from public.content_review_comments r where r.content_item_id = c.id), '[]'::jsonb))
  into article
  from public.content_items c join public.properties p on p.id = c.property_id
  cross join lateral (
    select version, title, body_mdx, excerpt from public.content_versions
    where content_item_id = c.id order by version desc limit 1
  ) v
  where c.id = p_id and p.slug = 'herzenco' and p.active and c.type = 'article';
  if not found then raise exception 'article_not_found'; end if;
  return article;
end; $$;

create function private.grokbot_authoring_context(p_token text) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare context jsonb;
begin
  perform private.require_grokbot_connector(p_token);
  select jsonb_build_object('property', jsonb_build_object('id', p.id, 'slug', p.slug, 'language', p.language,
    'brand_profiles', (select jsonb_build_object('voice_description', b.voice_description, 'audience', b.audience,
      'content_pillars', b.content_pillars, 'banned_topics_claims', b.banned_topics_claims, 'style_examples', b.style_examples)
      from public.brand_profiles b where b.property_id = p.id),
    'brand_context_docs', coalesce((select jsonb_agg(jsonb_build_object(
      'title', d.title, 'content_md', d.content_md, 'sort_order', d.sort_order, 'active', d.active)
      order by d.sort_order, d.id) from public.brand_context_docs d where d.property_id = p.id and d.active), '[]'::jsonb)),
    'feedback', coalesce((select jsonb_agg(jsonb_build_object('id', f.id, 'entry_type', f.entry_type,
      'instruction', f.instruction, 'rationale', f.rationale, 'source_comment_id', f.source_comment_id,
      'supersedes_id', f.supersedes_id) order by f.created_at, f.id)
      from public.property_feedback_rules f where f.property_id = p.id), '[]'::jsonb),
    'research', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'title', r.title, 'body', r.body,
      'source_url', r.source_url, 'supersedes_id', r.supersedes_id) order by r.created_at, r.id)
      from public.property_research_entries r where r.property_id = p.id and r.status = 'active'
      and r.expires_at > now()), '[]'::jsonb)) into context
  from public.properties p where p.slug = 'herzenco' and p.active;
  if not found then raise exception 'article_not_found'; end if;
  return context;
end; $$;

-- The same item lock serializes connector revisions, review and publication.
create function private.grokbot_lock_draft(p_id uuid, p_version integer)
returns table (status public.content_status, version integer)
language plpgsql security invoker set search_path='' as $$
begin
  select c.status into status from public.content_items c join public.properties p on p.id = c.property_id
  where c.id = p_id and p.slug = 'herzenco' and p.active and c.type = 'article' for update of c;
  if not found then raise exception 'article_not_found'; end if;
  select v.version into version from public.content_versions v
  where v.content_item_id = p_id order by v.version desc limit 1;
  if not found or (p_version is not null and version <> p_version) then raise exception 'article_version_changed'; end if;
  if status not in ('draft', 'needs_review') then raise exception 'article_not_editable'; end if;
  return next;
end; $$;

create function private.grokbot_draft_audit(p_actor uuid, p_id uuid, p_version integer, p_action text,
  p_before text, p_after text) returns void
language sql security invoker set search_path='' as $$
  insert into public.content_audit_events
    (content_item_id, actor_user_id, actor_email, actor_type, action, content_version, changes, metadata)
  values (p_id, p_actor, (select email from auth.users where id = p_actor), 'agent', p_action, p_version,
    jsonb_build_array(case when p_action = 'content.revise'
      then jsonb_build_object('field', 'version', 'before', p_version - 1, 'after', p_version)
      else jsonb_build_object('field', 'status', 'before', p_before, 'after', p_after) end),
    jsonb_build_object('connector', 'grokbot'));
$$;

create function private.grokbot_save_draft(p_token text, p_title text, p_body text, p_excerpt text,
  p_slug text, p_id uuid, p_version integer, p_generation jsonb, p_qa jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
  actor_id uuid := private.require_grokbot_connector(p_token);
  item_id uuid := p_id;
  version_id uuid;
  previous_status public.content_status;
  draft_status public.content_status;
  next_version integer;
  qa_score integer := (p_qa->>'score')::integer;
  property_id uuid;
begin
  if coalesce(length(btrim(p_title)), 0) not between 1 and 240
    or coalesce(length(btrim(p_body)), 0) not between 1 and 100000
    or p_body !~ '[^[:space:]]'
    or coalesce(length(btrim(p_excerpt)), 0) not between 1 and 5000
    or (p_slug is not null and (length(p_slug) > 160 or p_slug !~ '^[a-z0-9]+(-[a-z0-9]+)*$'))
  then raise exception 'invalid_article_draft'; end if;
  if p_generation is not null and (jsonb_typeof(p_generation) <> 'object'
    or coalesce(length(p_generation->>'model'), 0) not between 1 and 240
    or coalesce(length(p_generation->>'prompt'), 0) not between 1 and 100000
    or coalesce(p_generation->>'contextHash', '') !~ '^ctx_[0-9a-f]{16}$')
  then raise exception 'invalid_article_draft'; end if;
  if p_qa is not null and (p_generation is null or qa_score is null or qa_score not between 0 and 100
    or jsonb_typeof(p_qa->'checks') is distinct from 'array'
    or octet_length(p_qa::text) > 50000)
  then raise exception 'invalid_article_draft'; end if;

  if item_id is null then
    if p_version is not null then raise exception 'invalid_article_draft'; end if;
    select id into property_id from public.properties where slug = 'herzenco' and active;
    if not found then raise exception 'article_not_found'; end if;
    draft_status := case when p_generation is null then 'draft' else 'needs_review' end;
    insert into public.content_items(property_id, type, status, source, slug, quality_score)
    values (property_id, 'article', draft_status, 'api', p_slug, qa_score) returning id into item_id;
    next_version := 1;
  else
    if p_version is null or p_slug is not null then raise exception 'invalid_article_draft'; end if;
    select d.status, d.version + 1 into draft_status, next_version from private.grokbot_lock_draft(p_id, p_version) d;
    previous_status := draft_status;
    update public.content_items set quality_score = qa_score where id = item_id;
  end if;

  begin
    insert into public.content_versions(content_item_id, version, title, body_mdx, excerpt, meta_title,
      meta_description, generation_model, prompt_snapshot, context_hash, social_meta)
    values (item_id, next_version, btrim(p_title), p_body, btrim(p_excerpt), left(btrim(p_title), 60),
      left(btrim(p_excerpt), 155), p_generation->>'model', p_generation->>'prompt', p_generation->>'contextHash',
      jsonb_build_object('title', btrim(p_title), 'property', 'herzenco', 'generatedBy', 'grokbot'))
    returning id into version_id;
  exception when unique_violation then raise exception 'article_version_changed';
  end;
  if p_qa is not null then
    if jsonb_array_length(p_qa->'checks') not between 1 and 8 then raise exception 'invalid_article_draft'; end if;
    insert into public.eval_results(content_version_id, check_name, score, passed, details)
    select version_id, left(q.check_name, 120), q.score, q.passed,
      coalesce(q.details, '{}'::jsonb) || jsonb_build_object('connector', 'grokbot')
    from jsonb_to_recordset(p_qa->'checks') q(check_name text, score integer, passed boolean, details jsonb);
  end if;
  perform private.grokbot_draft_audit(actor_id, item_id, next_version,
    case when p_id is null then 'content.create_draft' else 'content.revise' end,
    previous_status::text, draft_status::text);

  return jsonb_strip_nulls(jsonb_build_object('id', item_id, 'version', next_version, 'status', draft_status,
    'qaStatus', case when p_qa is not null then 'completed' when p_generation is not null then 'pending' end));
end; $$;

create function private.grokbot_submit_draft(p_token text, p_id uuid, p_version integer) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
  actor_id uuid := private.require_grokbot_connector(p_token);
  draft record;
begin
  select * into draft from private.grokbot_lock_draft(p_id, p_version);
  if draft.status = 'draft' then
    update public.content_items set status = 'needs_review' where id = p_id;
    perform private.grokbot_draft_audit(actor_id, p_id, draft.version, 'content.submit_review', 'draft', 'needs_review');
  end if;
  return jsonb_build_object('id', p_id, 'version', draft.version, 'status', 'needs_review');
end; $$;

create function public.grokbot_get_article(p_token text, p_id uuid) returns jsonb
language sql stable security invoker set search_path='' as $$ select private.grokbot_get_article(p_token, p_id); $$;
create function public.grokbot_authoring_context(p_token text) returns jsonb
language sql stable security invoker set search_path='' as $$ select private.grokbot_authoring_context(p_token); $$;
create function public.grokbot_save_draft(p_token text, p_title text, p_body text, p_excerpt text,
  p_slug text, p_id uuid, p_version integer, p_generation jsonb, p_qa jsonb) returns jsonb
language sql security invoker set search_path='' as $$
  select private.grokbot_save_draft(p_token, p_title, p_body, p_excerpt, p_slug, p_id, p_version, p_generation, p_qa);
$$;
create function public.grokbot_submit_draft(p_token text, p_id uuid, p_version integer) returns jsonb
language sql security invoker set search_path='' as $$ select private.grokbot_submit_draft(p_token, p_id, p_version); $$;

revoke all on function private.grokbot_lock_draft(uuid, integer),
  private.grokbot_draft_audit(uuid, uuid, integer, text, text, text) from public, anon, authenticated;
revoke all on function private.grokbot_get_article(text, uuid), public.grokbot_get_article(text, uuid),
  private.grokbot_authoring_context(text), public.grokbot_authoring_context(text),
  private.grokbot_save_draft(text, text, text, text, text, uuid, integer, jsonb, jsonb),
  public.grokbot_save_draft(text, text, text, text, text, uuid, integer, jsonb, jsonb),
  private.grokbot_submit_draft(text, uuid, integer), public.grokbot_submit_draft(text, uuid, integer)
  from public, anon, authenticated;
grant execute on function private.grokbot_get_article(text, uuid), public.grokbot_get_article(text, uuid),
  private.grokbot_authoring_context(text), public.grokbot_authoring_context(text),
  private.grokbot_save_draft(text, text, text, text, text, uuid, integer, jsonb, jsonb),
  public.grokbot_save_draft(text, text, text, text, text, uuid, integer, jsonb, jsonb),
  private.grokbot_submit_draft(text, uuid, integer), public.grokbot_submit_draft(text, uuid, integer) to anon;
