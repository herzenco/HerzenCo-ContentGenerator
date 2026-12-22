import { authorizeSession } from "@/lib/auth/server-authorization";

export async function GET() {
  const auth = await authorizeSession(["admin", "publisher", "reviewer", "editor", "viewer"]);
  if (!auth.ok) return auth.response;
  const db = auth.supabase;
  const since = new Date(Date.now() - 90 * 86400000).toISOString().slice(0, 10);
  const articles: { data: Array<{ content_item_id: string; date: string; pageviews: number;
    gsc_impressions: number | null; gsc_clicks: number | null; gsc_avg_position: number | null }>; error: unknown } = { data: [], error: null };
  for (let offset = 0; ; offset += 500) {
    const page = await db.from("content_metrics_daily").select("content_item_id,date,pageviews,gsc_impressions,gsc_clicks,gsc_avg_position")
      .gte("date", since).order("date").order("content_item_id").range(offset, offset + 499);
    if (page.error) { articles.error = page.error; break; }
    articles.data.push(...page.data);
    if (page.data.length < 500) break;
  }
  const website = await db.rpc("website_metric_report", { p_since: since });
  if (articles.error || website.error) return Response.json({ error: "metrics_unavailable" }, { status: 503 });
  return Response.json({ data: articles.data.map((row) => ({
    contentItemId: row.content_item_id, date: row.date, pageviews: row.pageviews,
    gscImpressions: row.gsc_impressions ?? undefined, gscClicks: row.gsc_clicks ?? undefined,
    gscAvgPosition: row.gsc_avg_position ?? undefined,
  })), website: website.data }, { headers: { "Cache-Control": "private, no-store" } });
}
