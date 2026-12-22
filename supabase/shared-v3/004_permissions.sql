-- Supabase default grants can include anon; remove them explicitly.
revoke all on all tables in schema public from anon;
grant select on public.published_content_feed to anon;
revoke all on public.website_metrics_daily from authenticated;
grant select on public.website_metrics_daily to authenticated;
revoke execute on all functions in schema public from public,anon;
grant execute on all functions in schema public to service_role;
grant execute on function public.has_app_role(variadic text[]) to authenticated;
alter type public.content_status add value if not exists 'rejected';
