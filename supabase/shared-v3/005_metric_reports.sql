create function public.website_metric_report(p_since date)
returns jsonb language sql stable security invoker set search_path='' as $$
 select jsonb_build_object(
 'pageviews',coalesce(sum(event_count) filter(where event_name='page_viewed'),0),
 'leadClicks',coalesce(sum(event_count) filter(where event_name='lead_cta_clicked'),0),
 'inquiries',coalesce(sum(event_count) filter(where event_name='inquiry_submitted'),0),
 'rows',coalesce(jsonb_agg(to_jsonb(m) order by date desc,page_path,event_name),'[]'::jsonb))
 from public.website_metrics_daily m where date>=greatest(p_since,(now() at time zone 'utc')::date-89);
$$;
revoke all on function public.website_metric_report(date) from public,anon;
grant execute on function public.website_metric_report(date) to authenticated,service_role;
