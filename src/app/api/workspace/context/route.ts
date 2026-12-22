import { authorizeSession } from "@/lib/auth/server-authorization";
import { z } from "zod";
const schema = z.object({ property: z.literal("herzenco"), previousId: z.string().uuid().nullable(),
  title: z.string().trim().min(1).max(240), contentMd: z.string().max(50000), source: z.enum(["written", "upload"]),
  active: z.boolean(), sortOrder: z.number().int().min(0).max(10000) });
export async function POST(request: Request) {
  const auth = await authorizeSession(["admin"]);
  if (!auth.ok) return auth.response;
  const parsed = schema.safeParse(await request.json().catch(() => null));
  if (!parsed.success) return Response.json({ error: "invalid_document" }, { status: 400 });
  const d = parsed.data;
  const { data, error } = await auth.supabase.rpc("save_brand_context", { p_property: d.property, p_previous_id: d.previousId,
    p_title: d.title, p_body: d.contentMd, p_source: d.source, p_active: d.active, p_sort_order: d.sortOrder });
  return Response.json(error ? { error: "document_save_failed", message: error.message } : { data }, { status: error ? 409 : 200 });
}
