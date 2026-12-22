import Link from "next/link";
import { redirect } from "next/navigation";
import { authorizeSession } from "@/lib/auth/server-authorization";
import { getVercelAnalytics } from "@/lib/vercel-analytics";
import { analyticsWindow } from "@/lib/vercel-analytics-query";
import { VercelAnalyticsReport } from "@/components/vercel-analytics-report";

export default async function MetricsPage({ searchParams }: { searchParams: Promise<{ days?: string }> }) {
  const auth = await authorizeSession(["admin", "publisher", "reviewer", "editor", "viewer"]);
  if (!auth.ok) redirect("/");
  const days = (await searchParams).days === "7" ? 7 : 30;
  const since = analyticsWindow(days).since.slice(0, 10);
  const [{ data, error }, vercel] = await Promise.all([
    auth.supabase.rpc("website_metric_report", { p_since: since }), getVercelAnalytics(days),
  ]);
  const report = data as { pageviews: number; leadClicks: number; inquiries: number; rows: Array<{
    date: string; page_path: string; event_name: string; event_count: number; active_seconds: number;
  }> } | null;
  const rows = report?.rows ?? [];
  return <main className="mx-auto max-w-6xl space-y-8 p-6 sm:p-10">
    <Link href="/" className="text-sm underline">← Content workspace</Link>
    <header><h1 className="text-3xl font-semibold">Website performance</h1>
      <p className="mt-2 text-zinc-600">Herzen Co. · Last {days} days · UTC · Visitors who allowed analytics</p>
      <nav aria-label="Reporting period" className="mt-4 flex gap-3">{[7, 30].map((period) => <Link key={period} href={`/metrics?days=${period}`} aria-current={days === period ? "page" : undefined} className={`rounded-md border px-4 py-2 text-sm ${days === period ? "bg-[var(--color-ink)] text-[var(--color-paper)]" : ""}`}>{period} days</Link>)}</nav>
    </header>
    <VercelAnalyticsReport report={vercel} />
    <header className="border-t pt-8"><h2 className="text-xl font-semibold">First-party engagement and leads</h2><p className="mt-1 text-sm text-zinc-600">Shared Supabase V3 · Independent event counts · Active time counts visible, focused browsing</p></header>
    {error ? <p role="alert">Metrics are temporarily unavailable.</p> : <>
      <section className="grid gap-4 sm:grid-cols-3">
        {[["Page views", report?.pageviews ?? 0], ["Lead CTA clicks", report?.leadClicks ?? 0], ["Inquiries submitted", report?.inquiries ?? 0]].map(([label, value]) =>
          <div key={label} className="rounded-xl border p-5"><p className="text-sm text-zinc-600">{label}</p><p className="mt-2 text-3xl font-semibold">{value}</p></div>)}
      </section>
      <div className="overflow-x-auto"><table className="w-full text-left text-sm">
        <thead><tr>{["Date (UTC)", "Page", "Event", "Count", "Active seconds"].map((title) => <th key={title} className="border-b p-3">{title}</th>)}</tr></thead>
        <tbody>{rows.map((row) => <tr key={`${row.date}:${row.page_path}:${row.event_name}`}>
          <td className="border-b p-3">{row.date}</td><td className="border-b p-3">{row.page_path}</td>
          <td className="border-b p-3">{row.event_name.replaceAll("_", " ")}</td><td className="border-b p-3">{row.event_count}</td><td className="border-b p-3">{row.active_seconds}</td>
        </tr>)}</tbody>
      </table>{!rows.length && <p className="py-6 text-zinc-600">No consented visits recorded yet.</p>}</div>
    </>}
  </main>;
}
