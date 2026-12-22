import { authorizeSession } from "@/lib/auth/server-authorization";
import { getVercelAnalytics } from "@/lib/vercel-analytics";

export async function GET(request: Request) {
  const auth = await authorizeSession(["admin", "publisher", "reviewer", "editor", "viewer"]);
  if (!auth.ok) return auth.response;
  const days = new URL(request.url).searchParams.get("days") ?? "30";
  if (days !== "7" && days !== "30") return Response.json({ error: "invalid_period" }, { status: 400 });
  return Response.json(await getVercelAnalytics(Number(days) as 7 | 30), { headers: { "Cache-Control": "private, no-store" } });
}
