import { createSupabasePublicClient } from "@/utils/supabase/admin";
import { triggerWebsiteBuild } from "@/lib/published-content";

export const runtime = "nodejs";

export async function GET(request: Request) {
  const configuredSecret = process.env.CRON_SECRET?.trim();
  const suppliedSecret = request.headers.get("authorization")?.replace(/^Bearer\s+/i, "").trim();
  if (!configuredSecret || suppliedSecret !== configuredSecret) {
    return Response.json({ error: "unauthorized" }, { status: 401 });
  }
  try {
    const { data, error } = await createSupabasePublicClient().rpc("publish_shared_due", { p_secret: configuredSecret });
    if (error) throw error;
    const results = [];
    for (const item of data ?? []) {
      try { await triggerWebsiteBuild(item.deployHookUrl); results.push({ id: item.id, buildTriggered: true }); }
      catch { results.push({ id: item.id, buildTriggered: false }); }
    }
    return Response.json({ data: { processed: results.length, results } });
  } catch (error) {
    return Response.json(
      { error: "scheduled_publish_failed", message: error instanceof Error ? error.message : "Unknown error" },
      { status: 500 },
    );
  }
}
