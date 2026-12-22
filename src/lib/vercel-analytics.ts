import "server-only";
import { analyticsWindow, queryVercelAnalytics } from "@/lib/vercel-analytics-query";

export async function getVercelAnalytics(days: 7 | 30) {
  const token = process.env.VERCEL_ANALYTICS_TOKEN?.trim();
  if (!token) return { source: "vercel" as const, status: "not_configured" as const, window: analyticsWindow(days) };
  return queryVercelAnalytics(token, days);
}
