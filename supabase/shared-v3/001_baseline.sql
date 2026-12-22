-- Fresh shared V3 baseline. Historical migrations remain immutable.
-- Run only against an empty public schema; no existing content is replaced.
create extension if not exists pgcrypto;

create type public.property_language as enum ('en', 'es');

create type public.topic_status as enum ('backlog', 'briefed', 'drafted', 'published', 'rejected');

create type public.topic_source as enum ('manual', 'ai_suggested', 'lupe');

create type public.content_type as enum ('article', 'newsletter', 'social_post');

create type public.content_status as enum (
  'draft',
  'in_qa',
  'needs_review',
  'approved',
  'scheduled',
  'published',
  'failed', 'unpublished'
);

create type public.content_source as enum (
  'schedule',
  'quick_generate',
  'api',
  'repurpose', 'autopilot'
);

create type public.job_type as enum (
  'generate_brief',
  'generate_draft',
  'run_qa',
  'publish',
  'distribute',
  'suggest_topics'
);

create type public.job_status as enum ('pending', 'running', 'done', 'failed');

create type public.prompt_task as enum ('brief', 'draft', 'qa', 'faq', 'meta', 'autopilot_prompt');

create type public.schedule_content_type as enum ('article', 'newsletter', 'social_post');

create or replace function public.set_updated_at()
returns trigger
language plpgsql
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

create table public.properties (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  name text not null,
  slug text not null unique,
  base_url text not null,
  language public.property_language not null,
  revalidate_url text,
  revalidate_secret text,
  auto_publish_threshold integer not null default 75 check (
    auto_publish_threshold >= 0 and auto_publish_threshold <= 100
  ),
  active boolean not null default true
);

create table public.brand_profiles (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  property_id uuid not null references public.properties(id) on delete restrict,
  voice_description text not null,
  audience text not null,
  content_pillars jsonb not null default '[]'::jsonb,
  banned_topics_claims jsonb not null default '[]'::jsonb,
  style_examples text[] not null default '{}',
  cta_defaults jsonb not null default '{}'::jsonb,
  unique (property_id)
);

create table public.topics (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  property_id uuid not null references public.properties(id) on delete restrict,
  title text not null,
  angle text,
  keywords text[] not null default '{}',
  priority integer not null default 0,
  status public.topic_status not null default 'backlog',
  source public.topic_source not null default 'manual',
  brief jsonb
);

create table public.content_items (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  property_id uuid not null references public.properties(id) on delete restrict,
  topic_id uuid references public.topics(id) on delete set null,
  type public.content_type not null default 'article',
  slug text,
  status public.content_status not null default 'draft',
  quality_score integer check (quality_score is null or (quality_score >= 0 and quality_score <= 100)),
  publish_at timestamptz,
  published_at timestamptz,
  source public.content_source not null default 'quick_generate',
  hero_image_url text
);

create table public.content_versions (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  content_item_id uuid not null references public.content_items(id) on delete restrict,
  version integer not null,
  title text not null,
  body_mdx text not null,
  excerpt text not null,
  meta_title text not null check (char_length(meta_title) <= 60),
  meta_description text not null check (char_length(meta_description) <= 155),
  faq jsonb not null default '[]'::jsonb,
  json_ld jsonb not null default '{}'::jsonb,
  generation_model text,
  prompt_snapshot text,
  unique (content_item_id, version)
);

create table public.eval_results (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  content_version_id uuid not null references public.content_versions(id) on delete restrict,
  check_name text not null,
  score integer not null check (score >= 0 and score <= 100),
  passed boolean not null,
  details jsonb not null default '{}'::jsonb
);

create table public.jobs (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  type public.job_type not null,
  payload jsonb not null default '{}'::jsonb,
  status public.job_status not null default 'pending',
  attempts integer not null default 0 check (attempts >= 0),
  last_error text,
  run_at timestamptz not null default now()
);

create table public.job_runs (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  job_id uuid not null references public.jobs(id) on delete restrict,
  status public.job_status not null,
  model text,
  prompt_template_id uuid,
  prompt_template_version integer,
  tokens_in integer check (tokens_in is null or tokens_in >= 0),
  tokens_out integer check (tokens_out is null or tokens_out >= 0),
  latency_ms integer check (latency_ms is null or latency_ms >= 0),
  error text,
  metadata jsonb not null default '{}'::jsonb
);

create table public.schedules (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  property_id uuid not null references public.properties(id) on delete restrict,
  cadence text not null,
  content_type public.schedule_content_type not null default 'article',
  active boolean not null default true
);

create table public.api_keys (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  name text not null,
  key_hash text not null unique,
  scopes text[] not null default '{}',
  last_used_at timestamptz
);

create table public.prompt_templates (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  name text not null,
  task public.prompt_task not null,
  template text not null,
  model text not null,
  version integer not null default 1 check (version > 0),
  active boolean not null default true,
  unique (name, version)
);

alter table public.job_runs
  add constraint job_runs_prompt_template_id_fkey
  foreign key (prompt_template_id)
  references public.prompt_templates(id)
  on delete set null;

create unique index content_items_property_slug_unique
  on public.content_items(property_id, slug)
  where slug is not null;

create index topics_property_status_priority_idx
  on public.topics(property_id, status, priority desc, created_at asc);

create index content_items_property_status_published_idx
  on public.content_items(property_id, status, published_at desc);

create index content_items_scheduled_publish_at_idx
  on public.content_items(status, publish_at asc)
  where status = 'scheduled';

create index jobs_status_run_at_idx
  on public.jobs(status, run_at asc);

create index eval_results_content_version_idx
  on public.eval_results(content_version_id);

create trigger set_properties_updated_at
  before update on public.properties
  for each row execute function public.set_updated_at();

create trigger set_brand_profiles_updated_at
  before update on public.brand_profiles
  for each row execute function public.set_updated_at();

create trigger set_topics_updated_at
  before update on public.topics
  for each row execute function public.set_updated_at();

create trigger set_content_items_updated_at
  before update on public.content_items
  for each row execute function public.set_updated_at();

create trigger set_eval_results_updated_at
  before update on public.eval_results
  for each row execute function public.set_updated_at();

create trigger set_jobs_updated_at
  before update on public.jobs
  for each row execute function public.set_updated_at();

create trigger set_job_runs_updated_at
  before update on public.job_runs
  for each row execute function public.set_updated_at();

create trigger set_schedules_updated_at
  before update on public.schedules
  for each row execute function public.set_updated_at();

create trigger set_api_keys_updated_at
  before update on public.api_keys
  for each row execute function public.set_updated_at();

create trigger set_prompt_templates_updated_at
  before update on public.prompt_templates
  for each row execute function public.set_updated_at();

alter table public.properties enable row level security;

alter table public.brand_profiles enable row level security;

alter table public.topics enable row level security;

alter table public.content_items enable row level security;

alter table public.content_versions enable row level security;

alter table public.eval_results enable row level security;

alter table public.jobs enable row level security;

alter table public.job_runs enable row level security;

alter table public.schedules enable row level security;

alter table public.api_keys enable row level security;

alter table public.prompt_templates enable row level security;

grant usage on schema public to authenticated, service_role;

grant all on all tables in schema public to authenticated, service_role;

grant usage, select on all sequences in schema public to authenticated, service_role;

grant execute on function public.set_updated_at() to authenticated, service_role;

create table public.brand_context_docs (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  property_id uuid not null references public.properties(id) on delete restrict,
  title text not null,
  content_md text not null check (char_length(content_md) <= 50000),
  source text not null check (source in ('upload', 'written')),
  active boolean not null default true,
  sort_order integer not null default 0
);

create table public.content_metrics_daily (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  content_item_id uuid not null references public.content_items(id) on delete restrict,
  date date not null,
  pageviews integer not null default 0 check (pageviews >= 0),
  gsc_impressions integer check (gsc_impressions is null or gsc_impressions >= 0),
  gsc_clicks integer check (gsc_clicks is null or gsc_clicks >= 0),
  gsc_avg_position numeric check (gsc_avg_position is null or gsc_avg_position >= 0),
  unique (content_item_id, date)
);

alter table public.content_versions
  add column context_hash text,
  add column social_meta jsonb not null default '{}'::jsonb;

create index brand_context_docs_property_order_idx
  on public.brand_context_docs(property_id, active, sort_order asc);

create index content_metrics_daily_item_date_idx
  on public.content_metrics_daily(content_item_id, date desc);

create trigger set_brand_context_docs_updated_at
  before update on public.brand_context_docs
  for each row execute function public.set_updated_at();

create trigger set_content_metrics_daily_updated_at
  before update on public.content_metrics_daily
  for each row execute function public.set_updated_at();

alter table public.brand_context_docs enable row level security;

alter table public.content_metrics_daily enable row level security;

grant all on public.brand_context_docs to authenticated, service_role;

grant all on public.content_metrics_daily to authenticated, service_role;

create table public.models (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  provider text not null check (provider in ('anthropic', 'openai', 'google', 'replicate')),
  model_id text not null,
  display_name text not null,
  capabilities text[] not null default '{}',
  cost_input_per_mtok numeric,
  cost_output_per_mtok numeric,
  cost_per_image numeric,
  quality_tier text not null check (quality_tier in ('fast', 'standard', 'premium')),
  active boolean not null default true,
  unique (provider, model_id)
);

create table public.routing_rules (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  task text not null,
  property_id uuid references public.properties(id) on delete restrict,
  content_type text,
  language text,
  model_chain uuid[] not null default '{}',
  priority integer not null default 0,
  active boolean not null default true,
  notes text
);

alter table public.properties
  add column images_enabled boolean not null default false;

alter table public.brand_profiles
  add column visual_style_description text,
  add column visual_palette text,
  add column visual_rules jsonb;

alter table public.content_versions
  add column hero_image_alt text;

alter table public.job_runs
  add column registry_model_id uuid references public.models(id) on delete set null,
  add column fallback_used boolean not null default false,
  add column provider_errors jsonb not null default '[]'::jsonb;

create index models_provider_active_idx
  on public.models(provider, active);

create index models_capabilities_idx
  on public.models using gin(capabilities);

create index routing_rules_match_idx
  on public.routing_rules(active, task, priority desc);

create trigger set_models_updated_at
  before update on public.models
  for each row execute function public.set_updated_at();

create trigger set_routing_rules_updated_at
  before update on public.routing_rules
  for each row execute function public.set_updated_at();

alter table public.models enable row level security;

alter table public.routing_rules enable row level security;

grant all on public.models to authenticated, service_role;

grant all on public.routing_rules to authenticated, service_role;

insert into public.models (
  provider,
  model_id,
  display_name,
  capabilities,
  cost_input_per_mtok,
  cost_output_per_mtok,
  cost_per_image,
  quality_tier,
  active
)
values
  (
    'anthropic',
    'claude-sonnet-4-6',
    'Claude Sonnet 4.6',
    array['text'],
    null,
    null,
    null,
    'premium',
    true
  ),
  (
    'anthropic',
    'claude-haiku-4-6',
    'Claude Haiku 4.6',
    array['text'],
    null,
    null,
    null,
    'fast',
    true
  ),
  (
    'openai',
    'gpt-4.1-mini',
    'OpenAI GPT-4.1 mini',
    array['text'],
    null,
    null,
    null,
    'standard',
    true
  ),
  (
    'openai',
    'gpt-image-1',
    'OpenAI Images',
    array['image_gen', 'vision'],
    null,
    null,
    null,
    'premium',
    true
  )
on conflict do nothing;

insert into storage.buckets (id, name, public)
values ('hero-images', 'hero-images', true)
on conflict do nothing;

create extension if not exists vector;

alter table public.routing_rules
  add constraint routing_rules_task_check check (
    task in (
      'brief',
      'draft',
      'qa',
      'faq',
      'meta',
      'autopilot_prompt',
      'image_brief',
      'image_gen',
      'image_check'
    )
  );

create table if not exists public.autopilot_settings (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  property_id uuid not null references public.properties(id) on delete restrict,
  enabled boolean not null default false,
  cadence text not null default 'weekly' check (
    cadence in ('daily', 'weekly', 'biweekly', 'monthly', 'custom')
  ),
  custom_cron text,
  pieces_per_cycle integer not null default 1 check (
    pieces_per_cycle >= 1 and pieces_per_cycle <= 5
  ),
  publish_time time,
  publish_days text[],
  content_type public.content_type not null default 'article',
  max_queued integer not null default 3 check (max_queued >= 1),
  backlog_priority_threshold integer not null default 7 check (
    backlog_priority_threshold >= 1 and backlog_priority_threshold <= 10
  ),
  last_run_at timestamptz,
  next_run_at timestamptz,
  unique (property_id)
);

alter table public.content_items
  add column if not exists title_embedding vector(1536);

create index if not exists content_items_title_embedding_idx
  on public.content_items
  using ivfflat (title_embedding vector_cosine_ops)
  with (lists = 100)
  where title_embedding is not null;

create trigger set_autopilot_settings_updated_at
  before update on public.autopilot_settings
  for each row execute function public.set_updated_at();

alter table public.autopilot_settings enable row level security;

grant all on public.autopilot_settings to authenticated, service_role;

insert into public.autopilot_settings (
  property_id,
  enabled,
  cadence,
  pieces_per_cycle,
  publish_time,
  publish_days,
  content_type,
  max_queued,
  backlog_priority_threshold
)
select
  properties.id,
  false,
  'weekly',
  1,
  '09:00'::time,
  array['tue'],
  'article'::public.content_type,
  3,
  7
from public.properties
on conflict (property_id) do nothing;

insert into public.models (
  provider,
  model_id,
  display_name,
  capabilities,
  cost_input_per_mtok,
  cost_output_per_mtok,
  cost_per_image,
  quality_tier,
  active
)
values
  (
    'openai',
    'gpt-4.1',
    'OpenAI GPT-4.1',
    array['text'],
    null,
    null,
    null,
    'premium',
    true
  )
on conflict do nothing;

with chain as (
  select array_agg(id order by route_order)::uuid[] as model_chain
  from (
    select id, 1 as route_order
    from public.models
    where provider = 'openai' and model_id = 'gpt-4.1'
    union all
    select id, 2 as route_order
    from public.models
    where provider = 'anthropic' and model_id = 'claude-sonnet-4-6'
  ) models
)
insert into public.routing_rules (
  task,
  property_id,
  content_type,
  language,
  model_chain,
  priority,
  active,
  notes
)
select
  'draft',
  null,
  null,
  null,
  chain.model_chain,
  0,
  true,
  'Update 03 routing flip: OpenAI drafts first, Anthropic premium fallback.'
from chain
where cardinality(chain.model_chain) > 0;

with chain as (
  select array_agg(id order by route_order)::uuid[] as model_chain
  from (
    select id, 1 as route_order
    from public.models
    where provider = 'anthropic' and model_id = 'claude-sonnet-4-6'
    union all
    select id, 2 as route_order
    from public.models
    where provider = 'openai' and model_id = 'gpt-4.1-mini'
  ) models
)
insert into public.routing_rules (
  task,
  property_id,
  content_type,
  language,
  model_chain,
  priority,
  active,
  notes
)
select
  'qa',
  null,
  null,
  null,
  chain.model_chain,
  0,
  true,
  'Update 03 routing flip: Anthropic QA first, OpenAI standard fallback.'
from chain
where cardinality(chain.model_chain) > 0;

with chain as (
  select array_agg(id order by route_order)::uuid[] as model_chain
  from (
    select id, 1 as route_order
    from public.models
    where provider = 'anthropic' and model_id = 'claude-sonnet-4-6'
    union all
    select id, 2 as route_order
    from public.models
    where provider = 'openai' and model_id = 'gpt-4.1-mini'
  ) models
)
insert into public.routing_rules (
  task,
  property_id,
  content_type,
  language,
  model_chain,
  priority,
  active,
  notes
)
select
  'autopilot_prompt',
  null,
  null,
  null,
  chain.model_chain,
  0,
  true,
  'Default routed model call for Autopilot prompt generation.'
from chain
where cardinality(chain.model_chain) > 0;

create table public.published_content_feed (
  id uuid primary key references public.content_items(id) on delete restrict,
  property_slug text not null,
  type public.content_type not null,
  slug text not null,
  title text not null,
  body_mdx text not null,
  excerpt text not null,
  meta_title text not null,
  meta_description text not null,
  faq jsonb not null default '[]'::jsonb,
  json_ld jsonb not null default '{}'::jsonb,
  hero_image_url text,
  published_at timestamptz not null,
  updated_at timestamptz not null default now(),
  unique (property_slug, slug)
);

alter table public.published_content_feed enable row level security;

grant select on public.published_content_feed to anon;

grant all on public.published_content_feed to authenticated, service_role;

alter table public.api_keys
  add column if not exists actor_user_id uuid references auth.users(id) on delete restrict,
  add column if not exists token_prefix text,
  add column if not exists expires_at timestamptz,
  add column if not exists revoked_at timestamptz;

create index if not exists api_keys_actor_user_idx
  on public.api_keys(actor_user_id, revoked_at);

create table if not exists public.agent_audit_log (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  actor_user_id uuid references auth.users(id) on delete set null,
  api_key_id uuid references public.api_keys(id) on delete set null,
  action text not null,
  target_type text not null,
  target_id text,
  metadata jsonb not null default '{}'::jsonb
);

create index if not exists agent_audit_actor_created_idx
  on public.agent_audit_log(actor_user_id, created_at desc);

alter table public.agent_audit_log enable row level security;

create or replace function public.has_app_role(variadic allowed_roles text[])
returns boolean
language sql
stable
set search_path = ''
as $$
  select coalesce(
    (select auth.jwt() -> 'app_metadata' ->> 'role') = any(allowed_roles),
    false
  );
$$;

grant execute on function public.has_app_role(variadic text[]) to authenticated, service_role;

revoke all on public.api_keys from authenticated;

grant select, insert, update, delete on public.api_keys to authenticated, service_role;

grant select on public.agent_audit_log to authenticated;

grant all on public.agent_audit_log to service_role;

create index if not exists agent_audit_api_key_idx
  on public.agent_audit_log(api_key_id);

create index if not exists content_items_topic_idx
  on public.content_items(topic_id);

create or replace function public.set_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

create table if not exists public.content_review_comments (
  id uuid primary key default gen_random_uuid(),
  content_item_id uuid not null references public.content_items(id) on delete restrict,
  content_version integer not null check (content_version > 0),
  author_user_id uuid references auth.users(id) on delete set null,
  author_email text not null check (char_length(author_email) between 3 and 320),
  body text not null check (char_length(body) between 1 and 5000),
  anchor_text text check (anchor_text is null or char_length(anchor_text) <= 5000),
  status text not null default 'open' check (status in ('open', 'applied')),
  applied_in_version integer check (applied_in_version is null or applied_in_version > content_version),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists content_review_comments_item_status_idx
  on public.content_review_comments(content_item_id, status, created_at);

create index if not exists content_review_comments_author_idx
  on public.content_review_comments(author_user_id);

alter table public.content_review_comments enable row level security;

grant select, insert, update on public.content_review_comments to authenticated;

grant all on public.content_review_comments to service_role;

alter table public.content_items
  add column if not exists published_url text;

comment on column public.content_items.published_url is
  'Canonical public URL returned to agents after publication and replaceable by the website confirmation callback.';

create table if not exists public.content_audit_events (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  content_item_id uuid not null references public.content_items(id) on delete restrict,
  actor_user_id uuid references auth.users(id) on delete set null,
  actor_email text not null,
  actor_type text not null check (actor_type in ('user', 'agent', 'system', 'website')),
  action text not null,
  content_version integer,
  changes jsonb not null default '[]'::jsonb,
  metadata jsonb not null default '{}'::jsonb
);

create index if not exists content_audit_events_item_created_idx
  on public.content_audit_events(content_item_id, created_at desc);

create index if not exists content_audit_events_actor_created_idx
  on public.content_audit_events(actor_user_id, created_at desc);

alter table public.content_audit_events enable row level security;

revoke insert, update, delete on public.content_audit_events from anon, authenticated;

grant select on public.content_audit_events to authenticated;

grant all on public.content_audit_events to service_role;

insert into public.content_audit_events (
  created_at,
  content_item_id,
  actor_user_id,
  actor_email,
  actor_type,
  action,
  content_version,
  changes,
  metadata
)
select
  log.created_at,
  log.target_id::uuid,
  log.actor_user_id,
  coalesce(users.email, case when log.api_key_id is not null then 'lupe@herzenco.co' else 'system@herzenco.co' end),
  case when log.api_key_id is not null then 'agent' else 'user' end,
  log.action,
  case when (log.metadata ->> 'version') ~ '^[0-9]+$' then (log.metadata ->> 'version')::integer else null end,
  '[]'::jsonb,
  log.metadata || jsonb_build_object('historical', true)
from public.agent_audit_log log
left join auth.users users on users.id = log.actor_user_id
where log.target_type = 'content_item'
  and log.target_id ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$'
  and exists (select 1 from public.content_items item where item.id = log.target_id::uuid);

insert into public.content_audit_events (
  created_at,
  content_item_id,
  actor_email,
  actor_type,
  action,
  content_version,
  changes,
  metadata
)
select
  version.created_at,
  version.content_item_id,
  'historical@system'::text,
  'system',
  'content.version_snapshot',
  version.version,
  jsonb_build_array(
    jsonb_build_object('field', 'title', 'before', null, 'after', version.title),
    jsonb_build_object('field', 'body', 'before', null, 'after', version.body_mdx),
    jsonb_build_object('field', 'excerpt', 'before', null, 'after', version.excerpt),
    jsonb_build_object('field', 'meta_title', 'before', null, 'after', version.meta_title),
    jsonb_build_object('field', 'meta_description', 'before', null, 'after', version.meta_description)
  ),
  jsonb_build_object('historical', true, 'source', 'content_versions_backfill')
from public.content_versions version
where not exists (
  select 1 from public.content_audit_events audit
  where audit.content_item_id = version.content_item_id
    and audit.action = 'content.version_snapshot'
    and audit.content_version = version.version
);

create index if not exists content_audit_events_actor_created_idx
  on public.content_audit_events(actor_user_id, created_at desc);

alter table public.content_items
  add column if not exists unpublished_at timestamptz,
  add column if not exists unpublished_by uuid references auth.users(id) on delete set null,
  add column if not exists unpublish_reason text,
  add column if not exists publication_sync_status text,
  add column if not exists publication_sync_error text,
  add column if not exists publication_sync_updated_at timestamptz;

alter table public.published_content_feed
  add column if not exists visible boolean not null default true;

alter table public.content_items
  add constraint content_items_publication_sync_status_check
  check (
    publication_sync_status is null
    or publication_sync_status in ('pending', 'synced', 'failed')
  );

create index if not exists content_items_publication_sync_idx
  on public.content_items(publication_sync_status, publication_sync_updated_at)
  where publication_sync_status in ('pending', 'failed');

create or replace function public.enforce_unpublished_content_transition()
returns trigger
language plpgsql
security invoker
set search_path = public
as $$
begin
  if new.status = 'unpublished' and old.status <> 'published' then
    raise exception 'only_published_content_can_be_unpublished';
  end if;
  if old.status = 'unpublished' and new.status <> 'unpublished' and new.status <> 'published' then
    raise exception 'unpublished_content_can_only_be_republished';
  end if;
  return new;
end;
$$;

create trigger enforce_unpublished_content_transition
  before update of status on public.content_items
  for each row
  when (old.status is distinct from new.status)
  execute function public.enforce_unpublished_content_transition();

create or replace function public.unpublish_content_item(
  p_content_id uuid,
  p_actor_user_id uuid,
  p_actor_email text,
  p_reason text default null
)
returns jsonb
language plpgsql
security invoker
set search_path = public
as $$
declare
  v_item public.content_items%rowtype;
  v_version integer;
  v_now timestamptz := now();
begin
  if p_actor_user_id is null or nullif(trim(p_actor_email), '') is null then
    raise exception 'actor_identity_required';
  end if;
  if not exists (
    select 1
      from auth.users
     where id = p_actor_user_id
       and lower(email) = lower(trim(p_actor_email))
       and raw_app_meta_data ->> 'role' in ('admin', 'publisher')
  ) then
    raise exception 'admin_or_publisher_required';
  end if;

  select *
    into v_item
    from public.content_items
   where id = p_content_id
   for update;

  if not found then
    raise exception 'content_not_found';
  end if;
  if v_item.status <> 'published' then
    raise exception 'only_published_content_can_be_unpublished';
  end if;

  select max(version) into v_version
    from public.content_versions
   where content_item_id = p_content_id;

  update public.content_items
     set status = 'unpublished',
         unpublished_at = v_now,
         unpublished_by = p_actor_user_id,
         unpublish_reason = nullif(trim(p_reason), ''),
         publication_sync_status = 'pending',
         publication_sync_error = null,
         publication_sync_updated_at = v_now
   where id = p_content_id;

  update public.published_content_feed
     set visible = false,
         updated_at = v_now
   where id = p_content_id;

  insert into public.content_audit_events (
    content_item_id, actor_user_id, actor_email, actor_type, action,
    content_version, changes, metadata
  )
  values (
    p_content_id, p_actor_user_id, lower(trim(p_actor_email)), 'user',
    'content.unpublish', v_version,
    jsonb_build_array(
      jsonb_build_object('field', 'status', 'before', 'published', 'after', 'unpublished'),
      jsonb_build_object('field', 'unpublished_at', 'before', v_item.unpublished_at, 'after', v_now),
      jsonb_build_object('field', 'unpublished_by', 'before', v_item.unpublished_by, 'after', p_actor_user_id),
      jsonb_build_object('field', 'unpublish_reason', 'before', v_item.unpublish_reason, 'after', nullif(trim(p_reason), '')),
      jsonb_build_object('field', 'publication_sync_status', 'before', v_item.publication_sync_status, 'after', 'pending')
    ),
    jsonb_build_object(
      'published_at', v_item.published_at,
      'published_url', v_item.published_url,
      'reversible', true
    )
  );

  return jsonb_build_object(
    'id', p_content_id,
    'status', 'unpublished',
    'unpublishedAt', v_now,
    'unpublishedBy', p_actor_user_id,
    'unpublishReason', nullif(trim(p_reason), ''),
    'publicationSyncStatus', 'pending',
    'publishedAt', v_item.published_at,
    'publishedUrl', v_item.published_url
  );
end;
$$;

create or replace function public.republish_content_item(
  p_content_id uuid,
  p_actor_user_id uuid,
  p_actor_email text
)
returns jsonb
language plpgsql
security invoker
set search_path = public
as $$
declare
  v_item public.content_items%rowtype;
  v_version public.content_versions%rowtype;
  v_property_slug text;
  v_now timestamptz := now();
begin
  if p_actor_user_id is null or nullif(trim(p_actor_email), '') is null then
    raise exception 'actor_identity_required';
  end if;
  if not exists (
    select 1
      from auth.users
     where id = p_actor_user_id
       and lower(email) = lower(trim(p_actor_email))
       and raw_app_meta_data ->> 'role' in ('admin', 'publisher')
  ) then
    raise exception 'admin_or_publisher_required';
  end if;

  select *
    into v_item
    from public.content_items
   where id = p_content_id
   for update;

  if not found then
    raise exception 'content_not_found';
  end if;
  if v_item.status <> 'unpublished' then
    raise exception 'only_unpublished_content_can_be_republished';
  end if;
  if v_item.slug is null then
    raise exception 'published_slug_missing';
  end if;

  select *
    into v_version
    from public.content_versions
   where content_item_id = p_content_id
   order by version desc
   limit 1;

  if not found then
    raise exception 'content_version_missing';
  end if;

  select slug into v_property_slug
    from public.properties
   where id = v_item.property_id;

  if v_property_slug is null then
    raise exception 'property_not_found';
  end if;

  update public.content_items
     set status = 'published',
         published_at = v_now,
         publication_sync_status = 'pending',
         publication_sync_error = null,
         publication_sync_updated_at = v_now
   where id = p_content_id;

  insert into public.published_content_feed (
    id, property_slug, type, slug, title, body_mdx, excerpt, meta_title,
    meta_description, faq, json_ld, hero_image_url, published_at, updated_at,
    visible
  )
  values (
    p_content_id, v_property_slug, v_item.type, v_item.slug, v_version.title,
    v_version.body_mdx, v_version.excerpt, v_version.meta_title,
    v_version.meta_description, v_version.faq, v_version.json_ld,
    v_item.hero_image_url, v_now, v_now, true
  )
  on conflict (id) do update set
    property_slug = excluded.property_slug,
    type = excluded.type,
    slug = excluded.slug,
    title = excluded.title,
    body_mdx = excluded.body_mdx,
    excerpt = excluded.excerpt,
    meta_title = excluded.meta_title,
    meta_description = excluded.meta_description,
    faq = excluded.faq,
    json_ld = excluded.json_ld,
    hero_image_url = excluded.hero_image_url,
    published_at = excluded.published_at,
    updated_at = excluded.updated_at,
    visible = true;

  insert into public.content_audit_events (
    content_item_id, actor_user_id, actor_email, actor_type, action,
    content_version, changes, metadata
  )
  values (
    p_content_id, p_actor_user_id, lower(trim(p_actor_email)), 'user',
    'content.republish', v_version.version,
    jsonb_build_array(
      jsonb_build_object('field', 'status', 'before', 'unpublished', 'after', 'published'),
      jsonb_build_object('field', 'published_at', 'before', v_item.published_at, 'after', v_now),
      jsonb_build_object('field', 'publication_sync_status', 'before', v_item.publication_sync_status, 'after', 'pending')
    ),
    jsonb_build_object(
      'prior_unpublished_at', v_item.unpublished_at,
      'prior_unpublished_by', v_item.unpublished_by,
      'prior_unpublish_reason', v_item.unpublish_reason,
      'republication', true
    )
  );

  return jsonb_build_object(
    'id', p_content_id,
    'status', 'published',
    'publishedAt', v_now,
    'publishedUrl', v_item.published_url,
    'publicationSyncStatus', 'pending',
    'version', v_version.version
  );
end;
$$;

revoke all on function public.unpublish_content_item(uuid, uuid, text, text) from public, anon, authenticated;

revoke all on function public.republish_content_item(uuid, uuid, text) from public, anon, authenticated;

revoke all on function public.enforce_unpublished_content_transition() from public, anon, authenticated;

grant execute on function public.unpublish_content_item(uuid, uuid, text, text) to service_role;

grant execute on function public.republish_content_item(uuid, uuid, text) to service_role;

comment on function public.unpublish_content_item(uuid, uuid, text, text) is
  'Atomically unpublishes content, hides its preserved public-feed record, and records the human audit event.';

comment on function public.republish_content_item(uuid, uuid, text) is
  'Atomically restores unpublished content from its latest preserved version and records the human audit event.';

create table if not exists public.property_feedback_rules (
  id uuid primary key default gen_random_uuid(),
  property_id uuid not null references public.properties(id) on delete restrict,
  entry_type text not null check (entry_type in ('feedback', 'edit', 'rule')),
  instruction text not null check (length(trim(instruction)) > 0),
  rationale text,
  source_comment_id uuid references public.content_review_comments(id) on delete restrict,
  source_content_item_id uuid references public.content_items(id) on delete restrict,
  supersedes_id uuid references public.property_feedback_rules(id) on delete restrict,
  created_by uuid references auth.users(id) on delete set null,
  created_by_email text,
  created_at timestamptz not null default now()
);

create index if not exists property_feedback_rules_property_created_idx
  on public.property_feedback_rules(property_id, created_at desc);

create unique index if not exists property_feedback_rules_comment_idx
  on public.property_feedback_rules(source_comment_id)
  where source_comment_id is not null;

alter table public.property_feedback_rules enable row level security;

revoke insert, update, delete on public.property_feedback_rules from anon, authenticated;

grant select on public.property_feedback_rules to authenticated;

grant all on public.property_feedback_rules to service_role;

create table if not exists public.property_research_entries (
  id uuid primary key default gen_random_uuid(),
  property_id uuid not null references public.properties(id) on delete restrict,
  title text not null check (length(trim(title)) > 0),
  body text not null check (length(trim(body)) > 0),
  source_url text,
  original_filename text,
  status text not null default 'active' check (status in ('active', 'sunset')),
  expires_at timestamptz not null default (now() + interval '90 days'),
  sunset_at timestamptz,
  sunset_reason text,
  supersedes_id uuid references public.property_research_entries(id) on delete restrict,
  created_by uuid references auth.users(id) on delete set null,
  created_by_email text,
  created_at timestamptz not null default now()
);

create index if not exists property_research_entries_property_created_idx
  on public.property_research_entries(property_id, created_at desc);

create index if not exists property_research_entries_active_expiry_idx
  on public.property_research_entries(property_id, expires_at)
  where status = 'active';

alter table public.property_research_entries enable row level security;

revoke insert, update, delete on public.property_research_entries from anon, authenticated;

grant select on public.property_research_entries to authenticated;

grant all on public.property_research_entries to service_role;

create table if not exists public.property_research_usage (
  id uuid primary key default gen_random_uuid(),
  research_entry_id uuid not null references public.property_research_entries(id) on delete restrict,
  content_item_id uuid not null references public.content_items(id) on delete restrict,
  match_score numeric(5,4) not null,
  match_detail text,
  created_at timestamptz not null default now(),
  unique (research_entry_id, content_item_id)
);

create index if not exists property_research_usage_entry_created_idx
  on public.property_research_usage(research_entry_id, created_at desc);

alter table public.property_research_usage enable row level security;

revoke insert, update, delete on public.property_research_usage from anon, authenticated;

grant select on public.property_research_usage to authenticated;

grant all on public.property_research_usage to service_role;

alter table public.content_items
  add column if not exists unpublished_at timestamptz,
  add column if not exists unpublished_by uuid references auth.users(id) on delete set null,
  add column if not exists unpublish_reason text,
  add column if not exists publication_sync_status text,
  add column if not exists publication_sync_error text,
  add column if not exists publication_sync_updated_at timestamptz,
  add column if not exists external_source text,
  add column if not exists external_source_id text,
  add column if not exists destination text,
  add column if not exists canonical_path text,
  add column if not exists approved_content_hash text,
  add column if not exists publication_metadata jsonb not null default '{}'::jsonb;

alter table public.content_versions
  add column if not exists content_hash text,
  add column if not exists keywords text[] not null default '{}'::text[],
  add column if not exists media jsonb not null default '[]'::jsonb,
  add column if not exists author_name text,
  add column if not exists tags text[] not null default '{}'::text[],
  add column if not exists categories text[] not null default '{}'::text[],
  add column if not exists destination text,
  add column if not exists canonical_path text,
  add column if not exists source_snapshot jsonb not null default '{}'::jsonb;

alter table public.published_content_feed
  add column if not exists visible boolean not null default true,
  add column if not exists keywords text[] not null default '{}'::text[],
  add column if not exists media jsonb not null default '[]'::jsonb,
  add column if not exists author_name text,
  add column if not exists tags text[] not null default '{}'::text[],
  add column if not exists categories text[] not null default '{}'::text[],
  add column if not exists destination text,
  add column if not exists canonical_path text,
  add column if not exists external_source_id text,
  add column if not exists approved_content_hash text;

create unique index if not exists content_items_external_source_id_idx
  on public.content_items(external_source, external_source_id)
  where external_source is not null and external_source_id is not null;

create unique index if not exists content_versions_item_hash_idx
  on public.content_versions(content_item_id, content_hash)
  where content_hash is not null;

create index if not exists content_items_destination_idx
  on public.content_items(property_id, destination, status);

grant all on public.content_items, public.content_versions, public.published_content_feed to service_role;

comment on column public.content_items.external_source_id is
  'Stable source-system record identity used to update, never duplicate, website content.';

comment on column public.content_versions.content_hash is
  'Hash of the immutable approved content package; identical retries reuse the existing version.';

create index if not exists content_items_unpublished_by_idx
  on public.content_items(unpublished_by)
  where unpublished_by is not null;

create policy "Admins can manage properties"
  on public.properties for all to authenticated
  using (public.has_app_role('admin')) with check (public.has_app_role('admin'));

create policy "Admins can manage brand profiles"
  on public.brand_profiles for all to authenticated
  using (public.has_app_role('admin')) with check (public.has_app_role('admin'));

create policy "Admins can manage brand context docs"
  on public.brand_context_docs for all to authenticated
  using (public.has_app_role('admin')) with check (public.has_app_role('admin'));

create policy "Admins can manage content metrics"
  on public.content_metrics_daily for all to authenticated
  using (public.has_app_role('admin')) with check (public.has_app_role('admin'));

create policy "Admins can manage jobs"
  on public.jobs for all to authenticated
  using (public.has_app_role('admin')) with check (public.has_app_role('admin'));

create policy "Admins can manage job runs"
  on public.job_runs for all to authenticated
  using (public.has_app_role('admin')) with check (public.has_app_role('admin'));

create policy "Admins can manage schedules"
  on public.schedules for all to authenticated
  using (public.has_app_role('admin')) with check (public.has_app_role('admin'));

create policy "Admins can manage API keys"
  on public.api_keys for all to authenticated
  using (public.has_app_role('admin')) with check (public.has_app_role('admin'));

create policy "Admins can manage prompt templates"
  on public.prompt_templates for all to authenticated
  using (public.has_app_role('admin')) with check (public.has_app_role('admin'));

create policy "Admins can manage models"
  on public.models for all to authenticated
  using (public.has_app_role('admin')) with check (public.has_app_role('admin'));

create policy "Admins can manage routing rules"
  on public.routing_rules for all to authenticated
  using (public.has_app_role('admin')) with check (public.has_app_role('admin'));

create policy "Admins can manage autopilot settings"
  on public.autopilot_settings for all to authenticated
  using (public.has_app_role('admin')) with check (public.has_app_role('admin'));

create policy "Publishers can manage published content feed"
  on public.published_content_feed for all to authenticated
  using (public.has_app_role('admin', 'publisher'))
  with check (public.has_app_role('admin', 'publisher'));

create policy "Admins can read agent audit log"
  on public.agent_audit_log for select to authenticated
  using (public.has_app_role('admin'));

create policy "Team can read properties"
  on public.properties for select to authenticated
  using (public.has_app_role('admin', 'publisher', 'reviewer', 'editor', 'viewer'));

create policy "Team can read brand profiles"
  on public.brand_profiles for select to authenticated
  using (public.has_app_role('admin', 'publisher', 'reviewer', 'editor', 'viewer'));

create policy "Team can read brand context docs"
  on public.brand_context_docs for select to authenticated
  using (public.has_app_role('admin', 'publisher', 'reviewer', 'editor', 'viewer'));

create policy "Team can read content items"
  on public.content_items for select to authenticated
  using (public.has_app_role('admin', 'publisher', 'reviewer', 'editor', 'viewer'));

create policy "Editors can create review content"
  on public.content_items for insert to authenticated
  with check (
    public.has_app_role('admin', 'publisher')
    or (
      public.has_app_role('reviewer', 'editor')
      and status in ('draft', 'in_qa', 'needs_review', 'failed')
    )
  );

create policy "Editors can update review content"
  on public.content_items for update to authenticated
  using (public.has_app_role('admin', 'publisher', 'reviewer', 'editor'))
  with check (
    public.has_app_role('admin', 'publisher')
    or (public.has_app_role('reviewer') and status in ('draft', 'in_qa', 'needs_review', 'approved', 'failed'))
    or (public.has_app_role('editor') and status in ('draft', 'in_qa', 'needs_review', 'failed'))
  );

create policy "Team can read content versions"
  on public.content_versions for select to authenticated
  using (public.has_app_role('admin', 'publisher', 'reviewer', 'editor', 'viewer'));

create policy "Editors can create content versions"
  on public.content_versions for insert to authenticated
  with check (public.has_app_role('admin', 'publisher', 'reviewer', 'editor'));

create policy "Team can read topics"
  on public.topics for select to authenticated
  using (public.has_app_role('admin', 'publisher', 'reviewer', 'editor', 'viewer'));

create policy "Editors can manage topics"
  on public.topics for all to authenticated
  using (public.has_app_role('admin', 'publisher', 'reviewer', 'editor'))
  with check (public.has_app_role('admin', 'publisher', 'reviewer', 'editor'));

create policy "Team can read eval results"
  on public.eval_results for select to authenticated
  using (public.has_app_role('admin', 'publisher', 'reviewer', 'editor', 'viewer'));

create policy "Editors can manage eval results"
  on public.eval_results for all to authenticated
  using (public.has_app_role('admin', 'publisher', 'reviewer', 'editor'))
  with check (public.has_app_role('admin', 'publisher', 'reviewer', 'editor'));

create policy "Team can read content metrics"
  on public.content_metrics_daily for select to authenticated
  using (public.has_app_role('admin', 'publisher', 'reviewer', 'editor', 'viewer'));

create policy "Team can read review comments"
  on public.content_review_comments for select to authenticated
  using (public.has_app_role('admin', 'publisher', 'reviewer', 'editor', 'viewer'));

create policy "Review team can create comments"
  on public.content_review_comments for insert to authenticated
  with check (
    public.has_app_role('admin', 'publisher', 'reviewer', 'editor')
    and (select auth.uid()) = author_user_id
  );

create policy "Review team can update comment status"
  on public.content_review_comments for update to authenticated
  using (public.has_app_role('admin', 'publisher', 'reviewer', 'editor'))
  with check (public.has_app_role('admin', 'publisher', 'reviewer', 'editor'));

create policy "Team can read content audit events"
  on public.content_audit_events for select to authenticated
  using (public.has_app_role('admin', 'publisher', 'reviewer', 'editor', 'viewer'));

create policy "Content team can read property feedback rules"
  on public.property_feedback_rules
  for select
  to authenticated
  using (
    coalesce(auth.jwt() -> 'app_metadata' ->> 'role', '') in
      ('admin', 'publisher', 'reviewer', 'editor', 'viewer')
  );

create policy "Content team can read property research"
  on public.property_research_entries
  for select
  to authenticated
  using (
    coalesce(auth.jwt() -> 'app_metadata' ->> 'role', '') in
      ('admin', 'publisher', 'reviewer', 'editor', 'viewer')
  );

create policy "Content team can read property research usage"
  on public.property_research_usage
  for select
  to authenticated
  using (
    coalesce(auth.jwt() -> 'app_metadata' ->> 'role', '') in
      ('admin', 'publisher', 'reviewer', 'editor', 'viewer')
  );

create policy "Public can read visible published content"
  on public.published_content_feed
  for select
  to anon
  using (visible);

revoke delete on public.content_items, public.content_versions, public.published_content_feed,
 public.content_review_comments, public.content_audit_events, public.brand_context_docs,
 public.eval_results, public.content_metrics_daily from authenticated, anon;
revoke update on public.content_versions from authenticated, anon;
create function public.preserve_authored_version() returns trigger
language plpgsql set search_path = '' as $$
begin
 raise exception 'Saved content versions are immutable; create a new version';
end; $$;
create trigger preserve_authored_version before update or delete on public.content_versions
for each row execute function public.preserve_authored_version();
create function public.preserve_content_record() returns trigger
language plpgsql set search_path = '' as $$
begin
 raise exception 'Saved content cannot be deleted; use an audited visibility change';
end; $$;
create trigger preserve_content_record before delete on public.content_items
for each row execute function public.preserve_content_record();
