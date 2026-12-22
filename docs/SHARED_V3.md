# Shared Herzen Co. database

Both apps now use the existing **Herzen Co. - V3** project, `cdxrdjtzmjprjabltkjw`.
The historical content generator project reference was `cxfdwlbbalofjmgwlrhx`; it is not
part of this deployment. This setup does not claim to migrate inaccessible historic data.

## Data flow

- `content.herzenco.co`: authenticated drafting, review, append-only revisions, brand settings,
  versioned context documents, publication, and metrics reporting.
- `www.herzenco.co`: static resource pages built from V3's RLS-protected public feed.
- The generator calls the website's authenticated `/api/content-rebuild` endpoint. The existing
  Vercel rebuild hook stays in the website's secret store; its value is not copied into the generator.
- With analytics consent, the website sends allowlisted events through `/api/metrics` to the
  generator's authenticated `/api/metrics/beacon`. UTC daily aggregates live in V3.
- `/metrics` on the generator reports website totals. The property Performance view reads
  article-level counts from the same database. Search Console metrics remain unset until that
  separate integration is configured; no historical metrics are fabricated.

The existing public article was imported from the committed website, preserving its pathname,
body, excerpt, publication dates, and SEO metadata. Future builds use V3 as the source of truth.

## Schema

`supabase/shared-v3/` contains the ordered fresh-project baseline and forward-only additions
applied through the Supabase migration API. These are separate from the legacy migration chain,
which includes superseded view replacements and mutable-content behavior. Do not run the legacy
chain against this initialized project, reset the database, or reseed production.

Content versions cannot be updated or deleted. Content items cannot be deleted. Public visitors
can select only visible feed rows and have no access to drafts, authoring tables, metrics writes,
or publisher RPCs. Authenticated access uses server-controlled app metadata and the signed-in user’s session, not a copied database service key. The verified
`herzen@herzenco.co` account receives the admin role through a private allowlist; confirming email
is required. Other accounts are not automatically granted content access.

## Environment

Generator, Production only:

- `NEXT_PUBLIC_SUPABASE_URL`, `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY`
- `ENGINE_BASE_URL=https://content.herzenco.co`
- `METRICS_INGEST_SECRET`, `CONTENT_PUBLISH_SECRET`, `CRON_SECRET`
- `OPENAI_TEXT_MODEL=gpt-4.1-mini`, `ANTHROPIC_TEXT_MODEL=claude-sonnet-4-6`

Website, Production:

- `SUPABASE_URL`, `SUPABASE_PUBLISHABLE_KEY`: only the public published feed is read.
- Matching `METRICS_INGEST_SECRET` and `CONTENT_PUBLISH_SECRET`.
- The website's existing `VERCEL_DEPLOY_HOOK_URL` and analytics configuration remain on that project.

The optional legacy `SUPABASE_SERVICE_ROLE_KEY` is not configured or needed for this human writing workflow. External legacy agent integrations would require a separate, reviewed configuration. Metrics and scheduled publishing use narrow private functions behind public invoker wrappers; only digests of their scoped credentials are stored in the database.

Preview builds receive no new private database or ingestion credentials. Public feed configuration
may be used for local verification; tests use synthetic analytics tokens only in ignored build output.

Without direct provider API keys, generation uses Vercel AI Gateway with the content project's
short-lived OIDC identity. A minimal OpenAI generation through that identity was verified. Gateway
usage follows the team's existing billing and limits. Image generation still requires its configured
direct provider; it is not a condition for text publishing.

Set Supabase Auth's Site URL to `https://content.herzenco.co` and allow the exact
`https://content.herzenco.co/auth/confirm` redirect. Public signup is disabled in Supabase Auth, anonymous sign-ins are disabled,
and the app offers sign-in only. Magic links use `shouldCreateUser: false`.

New operators require explicit approval from the owner before any account or permission is added.
Provision approved accounts through the trusted Supabase Auth admin API or dashboard, with signup
remaining disabled, then assign only the approved role in the private allowlist and trusted app
metadata. Do not insert hand-crafted credentials into `auth.users`, expose an account-creation
endpoint, or reopen public signup. Use the supported invitation or password-setup flow so the user
sets their own password. Deployment scripts never generate, copy, or change owner passwords.

## Verification and remaining operational boundaries

### Vercel Web Analytics dashboard

`/metrics` displays Vercel Web Analytics beside the existing first-party V3 metrics, with
7- and 30-day UTC periods. Vercel supplies its own period totals, daily traffic, top pages,
referrers, countries, devices, browsers, operating systems, campaign sources, campaigns, and
custom events through the official Web Analytics API. First-party engagement and lead counts
remain independent and are never summed with Vercel's traffic or events. Daily visitor counts
are not summed to derive period visitors.

All provider requests run on the server after session/role authorization, use the fixed website
project and production environment, and are cached in five-minute windows. No new raw visitor
data or provider credentials are stored in V3. The authenticated reporting endpoint is
`/api/workspace/metrics/vercel?days=30`. Missing credentials, disabled collection, provider errors,
or missing breakdowns appear as unavailable, never fabricated zero totals. The existing first-party
report remains available when Vercel is unavailable.

Activation requires Web Analytics enabled for the website project in Vercel and a server-only
`VERCEL_ANALYTICS_TOKEN` in the content project's production environment. Use a dedicated
project-scoped token for `herzen-co-unified`, with an expiration and rotation reminder; personal
API tokens may still permit writes within that single project, so never use a full-account or
team-wide token. The application makes only GET requests to fixed analytics endpoints.
The website's Web Analytics collection is already enabled and has real data. The connected app
cannot mint a personal access token; the owner must create the project-scoped credential and
save it in the content project's production environment. Do not re-enable collection or change
the team's plan. The count API truncates its exclusive end to a UTC day, so total queries use
tomorrow's midnight to include the current day; aggregate queries use the current reporting cutoff.

Run typecheck, lint, build, publication tests, and both content-protection checks before release.
The website's tests cover feed pagination, private-field stripping in metrics, and scoped rebuild
authorization. Database checks verify private-table privileges, immutable versions, and metric
idempotency using rolled-back test transactions.

Publication commits its item state, public feed, and audit event atomically. Website deployment
is asynchronous: `published` means the feed is available, while publication synchronization must
be checked against the final website page. Keep the saved draft/version if a build or QA call fails.

Website contact-form delivery still uses the pre-existing OCC inquiry integration; this change
covers content publishing and metrics, not a migration of lead handling. Existing Mixpanel and
Vercel historical analytics are not backfilled into V3 by this change.
