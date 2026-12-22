import assert from "node:assert/strict";
import test from "node:test";
import { analyticsWindow, queryVercelAnalytics, WEBSITE_PROJECT_ID } from "./vercel-analytics-query.ts";

const now = Date.parse("2026-10-15T14:12:45Z");
const response = (data: unknown) => Response.json({ data });

test("periods use UTC calendar days and a bounded five-minute refresh window", () => {
  assert.deepEqual(analyticsWindow(7, now), { since: "2026-10-09T00:00:00.000Z", until: "2026-10-15T14:10:00.000Z" });
  assert.equal(analyticsWindow(30, now).since, "2026-09-16T00:00:00.000Z");
});

test("visitor totals remain provider totals rather than the sum of daily or page visitors", async () => {
  const requests: URL[] = [];
  const request: typeof fetch = async (input, options) => {
    const url = new URL(String(input)); requests.push(url);
    assert.equal(url.origin, "https://api.vercel.com");
    assert.equal(url.searchParams.get("projectId"), WEBSITE_PROJECT_ID);
    assert.equal(options?.redirect, "error");
    if (url.pathname.endsWith("/count")) {
      assert.equal(url.searchParams.get("until"), "2026-10-16T00:00:00.000Z", "Totals must include the current UTC day despite provider truncation");
      return response({ pageviews: 12, visitors: 3 });
    }
    assert.equal(url.searchParams.get("filter"), "environment eq 'production'");
    const by = url.searchParams.get("by")!;
    if (by === "day") return response([
      { timestamp: "2026-10-14T00:00:00Z", pageviews: 6, visitors: 3 },
      { timestamp: "2026-10-15T00:00:00Z", pageviews: 6, visitors: 3 },
    ]);
    if (by === "eventName") return response([{ eventName: "Lead CTA Clicked", count: 2, visitors: 1 }]);
    return response([{ [by]: "/", pageviews: 12, visitors: 3 }]);
  };
  const report = await queryVercelAnalytics("test-only-token", 7, request, now);
  assert.equal(report.status, "connected");
  assert.equal(report.totals?.visitors, 3);
  assert.equal(report.daily?.reduce((sum, row) => sum + row.visitors, 0), 6);
  assert(!JSON.stringify(report).includes("test-only-token"));
  assert.equal(requests.length, 11);
});

test("a failed breakdown stays unavailable while valid totals and other data survive", async () => {
  const request: typeof fetch = async (input) => {
    const url = new URL(String(input));
    if (url.pathname.endsWith("/count")) return response({ pageviews: 4, visitors: 2 });
    if (url.searchParams.get("by") === "country") return new Response("upstream failure", { status: 503 });
    return response([]);
  };
  const report = await queryVercelAnalytics("test-only-token", 30, request, now);
  assert.equal(report.status, "connected");
  assert.equal(report.totals?.pageviews, 4);
  assert.equal(report.breakdowns.country, null);
  assert.deepEqual(report.breakdowns.requestPath, []);
});

test("disabled collection and malformed totals cannot masquerade as zero traffic", async () => {
  for (const status of [401, 404, 429]) {
    const report = await queryVercelAnalytics("test-only-token", 7, async () => new Response("private upstream detail", { status }), now);
    assert.equal(report.status, "unavailable");
    assert.equal(report.totals, null);
    assert(!JSON.stringify(report).includes("private upstream detail"));
  }
  const report = await queryVercelAnalytics("test-only-token", 7, async () => response({ pageviews: -1, visitors: "unknown" }), now);
  assert.equal(report.status, "unavailable");
  assert.equal(report.totals, null);
});
