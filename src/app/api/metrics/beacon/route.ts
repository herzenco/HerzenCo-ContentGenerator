import { timingSafeEqual } from "node:crypto";
import { createSupabasePublicClient } from "@/utils/supabase/admin";
import { z } from "zod";

export const runtime = "nodejs";
const schema = z.object({
  eventId: z.string().uuid(),
  event: z.enum(["page_viewed", "page_engagement_completed", "lead_cta_clicked", "inquiry_submitted"]),
  pagePath: z.string().max(300).regex(/^\/(?:[a-zA-Z0-9/_-]*)$/),
  activeSeconds: z.number().int().min(0).max(86400).optional(),
});

export async function POST(request: Request) {
  const expected = process.env.METRICS_INGEST_SECRET || "";
  const provided = request.headers.get("authorization")?.replace(/^Bearer /, "") || "";
  const left = Buffer.from(provided), right = Buffer.from(expected);
  if (!right.length || left.length !== right.length || !timingSafeEqual(left, right)) {
    return Response.json({ error: "unauthorized" }, { status: 401 });
  }
  const body = await request.text();
  if (Buffer.byteLength(body) > 2048) return Response.json({ error: "request_too_large" }, { status: 413 });
  let raw: unknown;
  try { raw = JSON.parse(body); } catch { return Response.json({ error: "invalid_json" }, { status: 400 }); }
  const parsed = schema.safeParse(raw);
  if (!parsed.success) return Response.json({ error: "invalid_metric" }, { status: 400 });
  const { error } = await createSupabasePublicClient().rpc("ingest_shared_metric", {
    p_secret: expected,
    p_event_id: parsed.data.eventId, p_event_name: parsed.data.event,
    p_page_path: parsed.data.pagePath, p_active_seconds: parsed.data.activeSeconds ?? 0,
  });
  if (error) {
    console.error("Metric persistence failed", { code: error.code });
    return Response.json({ error: "metrics_unavailable" }, { status: 503 });
  }
  return Response.json({ ok: true }, { status: 202 });
}
