import type { getVercelAnalytics } from "@/lib/vercel-analytics";
import { breakdowns, type Breakdown } from "@/lib/vercel-analytics-query";

const titles: Record<Breakdown, string> = {
  requestPath: "Top pages", referrerHostname: "Referring sites", country: "Countries",
  deviceType: "Devices", browserName: "Browsers", osName: "Operating systems",
  utmSource: "Campaign sources", utmCampaign: "Campaigns",
};
const format = (value: number) => value.toLocaleString("en-US");

export function VercelAnalyticsReport({ report }: { report: Awaited<ReturnType<typeof getVercelAnalytics>> }) {
  if (report.status !== "connected") {
    const message = report.status === "not_configured" ? "The Vercel connection is awaiting activation. First-party metrics remain available below."
      : report.error === "not_available" ? "Vercel analytics could not be accessed for herzenco.co. The connection needs review. First-party metrics remain available below."
      : report.error === "access_denied" ? "The Vercel connection needs its access renewed. First-party metrics remain available below."
      : "Vercel metrics are temporarily unavailable. First-party metrics remain available below.";
    return <section className="rounded-xl border p-6"><h2 className="text-xl font-semibold">Vercel Web Analytics</h2>
      <p role="status" className="mt-3 text-zinc-600">{message}</p>
      <a href="https://vercel.com/herzens-projects/herzen-co-unified/analytics" target="_blank" rel="noopener noreferrer" className="mt-3 inline-block text-sm underline">Open Vercel Analytics ↗</a>
    </section>;
  }
  const daily = [...(report.daily ?? [])].sort((a, b) => a.date.localeCompare(b.date));
  const maxViews = Math.max(1, ...daily.map((row) => row.pageviews));
  return <section className="space-y-6" aria-labelledby="vercel-analytics-title">
    <header className="flex flex-wrap items-start justify-between gap-3">
      <div><h2 id="vercel-analytics-title" className="text-xl font-semibold">Vercel Web Analytics</h2>
        <p className="mt-1 text-sm text-zinc-600">Production website traffic · Refresh the page to update · Cached for up to five minutes · Through {report.window.until.replace("T", " ").slice(0, 16)} UTC</p></div>
      <a href="https://vercel.com/herzens-projects/herzen-co-unified/analytics" target="_blank" rel="noopener noreferrer" className="text-sm underline">Open in Vercel ↗</a>
    </header>
    <div className="grid gap-4 sm:grid-cols-2">
      {[["Page views", report.totals!.pageviews], ["Visitors", report.totals!.visitors]].map(([label, value]) =>
        <div key={label} className="rounded-xl border p-5"><p className="text-sm text-zinc-600">{label}</p><p className="mt-2 text-3xl font-semibold">{format(Number(value))}</p></div>)}
    </div>
    <p className="text-sm text-zinc-600">Vercel totals are shown separately from first-party totals because they measure the same traffic. They are never added together. Visitor counts follow Vercel’s privacy-based identification.</p>
    <div className="rounded-xl border p-5">
      <h3 className="font-semibold">Daily traffic</h3>
      {report.daily === null ? <p className="mt-3 text-sm text-zinc-600">Daily traffic is temporarily unavailable.</p> : !daily.length ? <p className="mt-3 text-sm text-zinc-600">No traffic recorded in this period.</p> : <>
        <svg role="img" aria-label="Daily page views from Vercel" viewBox={`0 0 ${Math.max(daily.length, 1) * 20} 100`} className="mt-4 h-32 w-full" preserveAspectRatio="none">
          {daily.map((row, index) => <rect key={row.date} x={index * 20 + 2} y={100 - row.pageviews / maxViews * 100} width={16} height={row.pageviews / maxViews * 100} fill="var(--color-clay, #9b6049)"><title>{row.date.slice(0, 10)}: {row.pageviews} page views</title></rect>)}
        </svg>
        <details className="mt-4 text-sm"><summary className="cursor-pointer underline">View daily counts</summary>
          <table className="mt-3 w-full text-left"><thead><tr><th className="p-2">Date (UTC)</th><th className="p-2">Page views</th><th className="p-2">Visitors</th></tr></thead>
            <tbody>{daily.map((row) => <tr key={row.date}><td className="border-t p-2">{row.date.slice(0, 10)}</td><td className="border-t p-2">{format(row.pageviews)}</td><td className="border-t p-2">{format(row.visitors)}</td></tr>)}</tbody></table>
        </details>
      </>}
    </div>
    <div className="grid gap-4 lg:grid-cols-2">
      {breakdowns.map((dimension) => <div key={dimension} className="min-w-0 rounded-xl border p-5">
        <h3 className="font-semibold">{titles[dimension]}</h3>
        {report.breakdowns[dimension] === null ? <p className="mt-3 text-sm text-zinc-600">This breakdown is temporarily unavailable.</p>
          : !report.breakdowns[dimension]!.length ? <p className="mt-3 text-sm text-zinc-600">No data recorded in this period.</p>
          : <div className="overflow-x-auto"><table className="mt-3 w-full text-left text-sm"><thead><tr><th className="p-2">Source</th><th className="p-2">Views</th><th className="p-2">Visitors</th></tr></thead>
            <tbody>{report.breakdowns[dimension]!.map((row, index) => <tr key={`${row.label}:${index}`}><td className="max-w-72 break-words border-t p-2">{row.label || "Direct / none"}</td><td className="border-t p-2">{format(row.pageviews)}</td><td className="border-t p-2">{format(row.visitors)}</td></tr>)}</tbody></table></div>}
      </div>)}
    </div>
    <div className="rounded-xl border p-5"><h3 className="font-semibold">Vercel custom events</h3>
      {report.events === null ? <p className="mt-3 text-sm text-zinc-600">Custom events are temporarily unavailable.</p> : !report.events.length ? <p className="mt-3 text-sm text-zinc-600">No custom events recorded in this period.</p>
        : <table className="mt-3 w-full text-left text-sm"><thead><tr><th className="p-2">Event</th><th className="p-2">Count</th><th className="p-2">Visitors</th></tr></thead><tbody>{report.events.map((event, index) => <tr key={index}><td className="border-t p-2">{event.eventName ?? "Other"}</td><td className="border-t p-2">{format(event.count)}</td><td className="border-t p-2">{format(event.visitors)}</td></tr>)}</tbody></table>}
    </div>
  </section>;
}
