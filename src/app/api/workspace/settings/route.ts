import { authorizeSession } from "@/lib/auth/server-authorization";
import { z } from "zod";

const roles = ["admin", "publisher", "reviewer", "editor", "viewer"] as const;
export async function GET() {
  const auth = await authorizeSession([...roles]);
  if (!auth.ok) return auth.response;
  const { data, error } = await auth.supabase.from("properties")
    .select("id,slug,name,base_url,language,auto_publish_threshold,images_enabled,brand_profiles(*),brand_context_docs(*)")
    .eq("active", true);
  if (error) return Response.json({ error: "settings_unavailable" }, { status: 503 });
  return Response.json({ data }, { headers: { "Cache-Control": "private, no-store" } });
}
const patchSchema = z.object({
  property: z.literal("herzenco"),
  patch: z.object({
    voice: z.string().max(20000).optional(), audience: z.string().max(20000).optional(),
    pillars: z.string().max(20000).optional(), banned: z.string().max(20000).optional(),
    cta: z.string().max(20000).optional(), styleExamples: z.array(z.string().max(20000)).max(20).optional(),
    visualStyleDescription: z.string().max(20000).optional(), visualPalette: z.string().max(2000).optional(),
    visualRules: z.string().max(20000).optional(),
  }),
});
export async function PATCH(request: Request) {
  const auth = await authorizeSession(["admin"]);
  if (!auth.ok) return auth.response;
  const parsed = patchSchema.safeParse(await request.json().catch(() => null));
  if (!parsed.success) return Response.json({ error: "invalid_settings" }, { status: 400 });
  const { data: property } = await auth.supabase.from("properties").select("id").eq("slug", parsed.data.property).single();
  if (!property) return Response.json({ error: "property_not_found" }, { status: 404 });
  const map: Record<string, string> = { voice: "voice_description", audience: "audience", pillars: "content_pillars",
    banned: "banned_topics_claims", cta: "cta_defaults", styleExamples: "style_examples",
    visualStyleDescription: "visual_style_description", visualPalette: "visual_palette", visualRules: "visual_rules" };
  const update: Record<string, unknown> = {};
  for (const [key, value] of Object.entries(parsed.data.patch)) {
    update[map[key]] = key === "pillars" || key === "banned" || key === "visualRules"
      ? String(value).split(/\n|;/).map((v) => v.trim()).filter(Boolean)
      : key === "cta" ? { guidance: value } : value;
  }
  if (!Object.keys(update).length) return Response.json({ ok: true });
  const { error } = await auth.supabase.from("brand_profiles").update(update).eq("property_id", property.id);
  return Response.json(error ? { error: "settings_save_failed" } : { ok: true }, { status: error ? 503 : 200 });
}
