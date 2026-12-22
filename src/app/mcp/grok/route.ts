import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { WebStandardStreamableHTTPServerTransport } from "@modelcontextprotocol/sdk/server/webStandardStreamableHttp.js";
import { z } from "zod/v4";
import { triggerWebsiteBuild } from "@/lib/published-content";
import { getVercelAnalytics } from "@/lib/vercel-analytics";
import { createSupabasePublicClient } from "@/utils/supabase/admin";

export const runtime = "nodejs";

const endpoint = "https://content.herzenco.co";
const rebuildEndpoint = "https://www.herzenco.co/api/content-rebuild";
const headers = { "Cache-Control": "private, no-store" };
const readOnly = { readOnlyHint: true, openWorldHint: false };

export async function POST(request: Request) {
  const origin = request.headers.get("origin");
  if (origin && origin !== endpoint) return Response.json({ error: "invalid_origin" }, { status: 403, headers });

  const token = request.headers.get("authorization")?.match(/^Bearer ([0-9a-f]{64})$/i)?.[1];
  if (!token) return unauthorized();
  const db = createSupabasePublicClient();
  const { data: allowed, error: authError } = await db.rpc("grokbot_connector_authorized", { p_token: token });
  if (authError && authError.code !== "42501") {
    return Response.json({ error: "connector_unavailable" }, { status: 503, headers });
  }
  if (authError || allowed !== true) return unauthorized();

  const server = new McpServer({ name: "herzen-content-grok", version: "1.0.0" });

  server.registerTool("list_website_articles", {
    title: "Find Herzen Co. website articles",
    description: "List articles in review, approved, or published on www.herzenco.co. Use the returned ID and version to identify the exact article for publication.",
    inputSchema: z.object({ limit: z.number().int().min(1).max(50).default(20) }),
    annotations: readOnly,
  }, async ({ limit }) => {
    const { data, error } = await db.rpc("grokbot_articles", { p_token: token, p_limit: limit });
    if (error) return toolError("Website articles are unavailable.");
    return toolResult({ articles: data });
  });

  server.registerTool("publish_website_article", {
    title: "Publish a Herzen Co. website article",
    description: "Publish the specified saved article version to www.herzenco.co. Use only when the user explicitly asks to publish that article. The response distinguishes publication to the feed from the asynchronous website build.",
    inputSchema: z.object({ id: z.uuid(), version: z.number().int().positive() }),
    annotations: { readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: true },
  }, async ({ id, version }) => {
    const { data, error } = await db.rpc("grokbot_publish_article", { p_token: token, p_id: id, p_version: version });
    if (error) {
      if (error.message === "article_version_changed") return toolError("The article version changed. List articles again and confirm the version before publishing.");
      if (error.message === "article_not_found" || error.message === "article_not_ready_for_review") {
        return toolError("This article is unavailable for publication through the Herzen connector.");
      }
      return toolError("Article publication failed.");
    }

    const { requestBuild, ...article } = data;
    if (!requestBuild) return toolResult({ ...article, websiteBuild: "not_requested" });
    try {
      await triggerWebsiteBuild(rebuildEndpoint);
      return toolResult({ ...article, websiteBuild: "requested" });
    } catch {
      return toolResult({ ...article, websiteBuild: "request_failed", message: "The article is in the published feed. Retry this call to request another website build." });
    }
  });

  server.registerTool("get_website_analytics", {
    title: "Get Herzen Co. website analytics",
    description: "Report website pageviews, lead clicks and inquiries for the last 7 or 30 UTC days. Vercel visitors, acquisition breakdowns and events are included when configured. The two data sources report independently.",
    inputSchema: z.object({ days: z.union([z.literal(7), z.literal(30)]).default(30) }),
    annotations: readOnly,
  }, async ({ days }) => {
    const { data, error } = await db.rpc("grokbot_website_analytics", { p_token: token, p_days: days });
    if (error) return toolError("Website analytics are unavailable.");
    return toolResult({ site: "https://www.herzenco.co", firstParty: data, vercel: await getVercelAnalytics(days) });
  });

  const transport = new WebStandardStreamableHTTPServerTransport({ enableJsonResponse: true });
  await server.connect(transport);
  try {
    const response = await transport.handleRequest(request);
    response.headers.set("Cache-Control", headers["Cache-Control"]);
    return response;
  } finally {
    await server.close();
  }
}

export function GET() {
  return new Response(null, { status: 405, headers: { ...headers, Allow: "POST" } });
}

function unauthorized() {
  return Response.json({ error: "unauthorized" }, {
    status: 401, headers: { ...headers, "WWW-Authenticate": 'Bearer realm="Herzen Content"' },
  });
}

function toolResult(data: Record<string, unknown>) {
  return { content: [{ type: "text" as const, text: JSON.stringify(data) }], structuredContent: data };
}

function toolError(message: string) {
  return { isError: true, content: [{ type: "text" as const, text: message }] };
}
