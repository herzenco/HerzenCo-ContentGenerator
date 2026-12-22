import { z } from "zod";

export const WEBSITE_PROJECT_ID = "prj_CsClHWJtQS79mDZE9ECdJ3fwuqzy";
const TEAM_ID = "team_5TSOBOtfAFPyjrRDDUENfyQd";
export const breakdowns = ["requestPath", "referrerHostname", "country", "deviceType", "browserName", "osName", "utmSource", "utmCampaign"] as const;
export type Breakdown = typeof breakdowns[number];
const count = z.number().int().nonnegative();
const totalsSchema = z.object({ data: z.object({ pageviews: count, visitors: count }) });
const visitsSchema = z.object({ data: z.array(z.object({ pageviews: count, visitors: count }).catchall(z.unknown())) });
const eventsSchema = z.object({ data: z.array(z.object({ count, visitors: count, eventName: z.string().nullable().optional() })) });

export function analyticsWindow(days: 7 | 30, now = Date.now()) {
  const until = new Date(Math.floor(now / 300000) * 300000);
  const since = new Date(until);
  since.setUTCHours(0, 0, 0, 0);
  since.setUTCDate(since.getUTCDate() - days + 1);
  return { since: since.toISOString(), until: until.toISOString() };
}

export function analyticsUrl(resource: "visits/count" | "visits/aggregate" | "events/aggregate", window: ReturnType<typeof analyticsWindow>, by?: string) {
  const url = new URL(`https://api.vercel.com/v1/query/web-analytics/${resource}`);
  for (const [key, value] of Object.entries({ projectId: WEBSITE_PROJECT_ID, teamId: TEAM_ID, ...window })) url.searchParams.set(key, value);
  if (resource === "visits/count") {
    // This endpoint truncates `until` to midnight and excludes that day. Include today.
    const end = new Date(window.until);
    end.setUTCHours(0, 0, 0, 0);
    end.setUTCDate(end.getUTCDate() + 1);
    url.searchParams.set("until", end.toISOString());
  }
  if (resource !== "visits/count") {
    url.searchParams.set("filter", "environment eq 'production'");
    url.searchParams.set("by", by!);
    url.searchParams.set("limit", by === "day" ? "31" : "10");
  }
  return url;
}

export async function queryVercelAnalytics(token: string, days: 7 | 30, request: typeof fetch = fetch, now = Date.now()) {
  const window = analyticsWindow(days, now);
  const get = async (resource: Parameters<typeof analyticsUrl>[0], by?: string) => {
    const response = await request(analyticsUrl(resource, window, by), {
      headers: { Authorization: `Bearer ${token}` },
      next: { revalidate: 300 }, signal: AbortSignal.timeout(12000), redirect: "error",
    });
    if (!response.ok) throw new Error(response.status === 404 ? "not_available" : response.status === 401 || response.status === 403 ? "access_denied" : "provider_unavailable");
    return response.json() as Promise<unknown>;
  };
  const [totals, daily, events, ...dimensions] = await Promise.allSettled([
    get("visits/count").then((data) => totalsSchema.parse(data).data),
    get("visits/aggregate", "day").then((data) => visitsSchema.parse(data).data.map((row) => ({
      date: z.string().datetime({ offset: true }).parse(row.timestamp), pageviews: row.pageviews, visitors: row.visitors,
    }))),
    get("events/aggregate", "eventName").then((data) => eventsSchema.parse(data).data),
    ...breakdowns.map(async (dimension) => visitsSchema.parse(await get("visits/aggregate", dimension)).data.map((row) => ({
      label: typeof row[dimension] === "string" ? row[dimension] as string : "Unknown / other",
      pageviews: row.pageviews, visitors: row.visitors,
    }))),
  ]);
  const errorCode = totals.status === "rejected" && totals.reason instanceof Error && ["not_available", "access_denied"].includes(totals.reason.message)
    ? totals.reason.message : "provider_unavailable";
  return {
    source: "vercel" as const, status: totals.status === "fulfilled" ? "connected" as const : "unavailable" as const,
    error: totals.status === "rejected" ? errorCode : undefined, window,
    totals: totals.status === "fulfilled" ? totals.value : null,
    daily: daily.status === "fulfilled" ? daily.value : null,
    events: events.status === "fulfilled" ? events.value : null,
    breakdowns: Object.fromEntries(breakdowns.map((dimension, index) => [dimension, dimensions[index].status === "fulfilled" ? dimensions[index].value : null])) as Record<Breakdown, Array<{ label: string; pageviews: number; visitors: number }> | null>,
  };
}
