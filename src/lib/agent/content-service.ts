import "server-only";

import { createHash, randomUUID } from "node:crypto";
import { getProvider } from "@/lib/ai/providers";
import type { AgentPrincipal } from "@/lib/agent/auth";
import { websiteProperty, type GrokbotAuthoring, type WebsiteDraftResult, type WebsiteDraftText, type WebsitePropertyContext } from "@/lib/agent/grokbot-authoring";
import { recordContentAudit, type ContentAuditChange } from "@/lib/content-audit";
import { triggerWebsiteBuild } from "@/lib/published-content";
import {
  recordResearchUsage,
  sunsetExpiredResearchForPropertyId,
} from "@/lib/property-knowledge";
import { createSupabaseAdminClient, getServerUser } from "@/utils/supabase/admin";

type ContentType = "article" | "newsletter" | "social_post";

interface GenerateDraftInput {
  property: string;
  prompt: string;
  contentType?: ContentType;
  requestedTitle?: string;
}

interface ReviseDraftInput {
  id: string;
  revisionRequest: string;
}

interface AddReviewCommentInput {
  id: string;
  body: string;
  anchorText?: string;
  authorEmail?: string;
}

interface AgentContentVersion {
  version: number;
  title: string;
  body_mdx?: string;
  excerpt: string;
  [key: string]: unknown;
}

interface QaCheck {
  name: string;
  score: number;
  passed: boolean;
  hard: boolean;
  detail: string;
}

interface QaResult {
  qualityScore: number;
  metaTitle: string;
  metaDescription: string;
  ogTitle: string;
  keywords: string[];
  checks: QaCheck[];
  model: string;
}

interface AgentContentRecord {
  id: string;
  reviewUrl: string;
  property: string;
  type: ContentType;
  status: string;
  qualityScore: number | null;
  publishAt: string | null;
  publishedAt: string | null;
  publishedUrl: string | null;
  unpublishedAt: string | null;
  unpublishedBy: string | null;
  unpublishReason: string | null;
  publicationSyncStatus: "pending" | "synced" | "failed" | null;
  publicationSyncError: string | null;
  publicationSyncUpdatedAt: string | null;
  createdAt: string;
  updatedAt: string;
  title: string | null;
  excerpt: string | null;
  version: number | null;
  latestVersion?: AgentContentVersion | null;
  versions?: AgentContentVersion[];
}

export async function listAgentProperties() {
  const admin = await createSupabaseAdminClient();
  const { data, error } = await admin
    .from("properties")
    .select("id, name, slug, base_url, language, active")
    .eq("active", true)
    .order("name");
  if (error) throw new Error(error.message);
  return data ?? [];
}

export async function listAgentContent(options: {
  property?: string;
  status?: string;
  limit?: number;
}) {
  const admin = await createSupabaseAdminClient();
  let query = admin
    .from("content_items")
    .select(
      "id, type, status, quality_score, publish_at, published_at, published_url, unpublished_at, unpublished_by, unpublish_reason, publication_sync_status, publication_sync_error, publication_sync_updated_at, created_at, updated_at, properties!inner(slug), content_versions(title, excerpt, version, created_at)",
    )
    .order("created_at", { ascending: false })
    .limit(Math.min(Math.max(options.limit ?? 20, 1), 100));
  if (options.property) query = query.eq("properties.slug", options.property);
  if (options.status) query = query.eq("status", options.status);
  const { data, error } = await query;
  if (error) throw new Error(error.message);
  return (data ?? []).map((record) => normalizeContentRecord(record));
}

export async function getAgentContent(id: string) {
  const admin = await createSupabaseAdminClient();
  const { data, error } = await admin
    .from("content_items")
    .select(
      "id, type, status, quality_score, publish_at, published_at, published_url, unpublished_at, unpublished_by, unpublish_reason, publication_sync_status, publication_sync_error, publication_sync_updated_at, created_at, updated_at, properties!inner(slug), content_versions(*, eval_results(*))",
    )
    .eq("id", id)
    .maybeSingle();
  if (error) throw new Error(error.message);
  if (!data) throw new Error("content_not_found");
  return normalizeContentRecord(data, true);
}

export async function listContentReviewComments(id: string) {
  await getAgentContent(id);
  const admin = await createSupabaseAdminClient();
  const { data, error } = await admin
    .from("content_review_comments")
    .select("id, content_item_id, content_version, author_user_id, author_email, body, anchor_text, status, applied_in_version, created_at, updated_at")
    .eq("content_item_id", id)
    .order("created_at", { ascending: true });
  if (error) throw new Error(error.message);
  return data ?? [];
}

export async function addContentReviewComment(
  input: AddReviewCommentInput,
  principal: AgentPrincipal,
) {
  const content = await getAgentContent(input.id);
  if (!content.version) throw new Error("content_version_missing");
  const admin = await createSupabaseAdminClient();
  let authorEmail = input.authorEmail?.trim().toLowerCase() ?? "";
  if (!authorEmail && principal.actorUserId) {
    const { data } = await getServerUser(admin, principal.actorUserId);
    authorEmail = data.user?.email?.toLowerCase() ?? "";
  }
  if (!authorEmail) authorEmail = "lupe@herzenco.co";
  const { data, error } = await admin
    .from("content_review_comments")
    .insert({
      content_item_id: input.id,
      content_version: content.version,
      author_user_id: principal.actorUserId,
      author_email: authorEmail,
      body: input.body.trim(),
      anchor_text: input.anchorText?.trim() || null,
    })
    .select("*")
    .single();
  if (error) throw new Error(error.message);
  await auditAgent(principal, "content.comment", "content_item", input.id, {
    commentId: data.id,
    contentVersion: content.version,
    version: content.version,
    changes: [{ field: "comment", before: null, after: input.body.trim() }],
    anchorText: input.anchorText?.trim() || null,
  });
  return data;
}

export async function listWorkspaceContent(limit = 100) {
  const admin = await createSupabaseAdminClient();
  const { data, error } = await admin
    .from("content_items")
    .select(
      "id, type, status, quality_score, publish_at, published_at, published_url, unpublished_at, unpublished_by, unpublish_reason, publication_sync_status, publication_sync_error, publication_sync_updated_at, created_at, updated_at, properties!inner(slug), content_versions(*, eval_results(*))",
    )
    .order("created_at", { ascending: false })
    .limit(Math.min(Math.max(limit, 1), 100));
  if (error) throw new Error(error.message);
  return (data ?? []).map((record) => normalizeContentRecord(record, true));
}

export async function publishWorkspaceContent(id: string, actorUserId: string | null) {
  const content = await getAgentContent(id);
  if (!content.latestVersion?.title) throw new Error("content_version_missing");
  const admin = await createSupabaseAdminClient();
  const { data, error } = await admin.rpc(process.env.SUPABASE_SERVICE_ROLE_KEY ? "publish_shared_article" : "publish_current_article", {
    p_content_id: id, p_actor_user_id: actorUserId, p_slug: slugify(content.latestVersion.title),
  });
  if (error) throw new Error(error.message);
  let websiteBuildTriggered = false;
  let websiteBuildError: string | null = null;
  try {
    await triggerWebsiteBuild(data.deployHookUrl);
    websiteBuildTriggered = true;
  } catch (error) {
    websiteBuildError = error instanceof Error ? error.message : "Website build trigger failed";
    await admin.from("content_items").update({ publication_sync_status: "failed", publication_sync_error: websiteBuildError,
      publication_sync_updated_at: new Date().toISOString() }).eq("id", id);
  }
  return { id: data.id, slug: data.slug, property: data.property, status: "published",
    publishedAt: data.publishedAt, publishedUrl: data.publishedUrl, websiteBuildTriggered, websiteBuildError };
}

export async function publishDueScheduledContent() {
  const admin = await createSupabaseAdminClient();
  const now = new Date().toISOString();
  const { data, error } = await admin
    .from("content_items")
    .select("id")
    .eq("status", "scheduled")
    .lte("publish_at", now)
    .order("publish_at", { ascending: true })
    .limit(25);
  if (error) throw new Error(error.message);

  const results = [];
  for (const item of data ?? []) {
    try {
      results.push(await publishWorkspaceContent(item.id, null));
    } catch (error) {
      results.push({
        id: item.id,
        status: "failed",
        error: error instanceof Error ? error.message : "Unknown error",
      });
    }
  }
  return { checkedAt: now, processed: results.length, results };
}

export function generateAgentDraft(input: GenerateDraftInput, principal: AgentPrincipal):
  Promise<AgentContentRecord & { qaStatus?: string; warnings?: string[] }>;
export function generateAgentDraft(input: GenerateDraftInput, principal: GrokbotAuthoring): Promise<WebsiteDraftResult>;
export async function generateAgentDraft(
  input: GenerateDraftInput,
  principal: AgentPrincipal | GrokbotAuthoring,
) {
  const connector = "getContext" in principal;
  if (connector && (input.property !== websiteProperty || (input.contentType && input.contentType !== "article"))) {
    throw new Error("article_not_found");
  }
  const context = connector ? formatPropertyContext(await principal.getContext()) : await loadPropertyContext(input.property);
  const contentType = input.contentType ?? (input.property === "herzenco-social" ? "social_post" : "article");
  if (input.property === "herzenco-social" && contentType !== "social_post") {
    throw new Error("social_property_requires_social_post");
  }
  if (input.property !== "herzenco-social" && contentType === "social_post") {
    throw new Error("website_property_does_not_accept_social_post");
  }

  const provider = getProvider("openai");
  const model = process.env.OPENAI_TEXT_MODEL?.trim() || "gpt-4.1-mini";
  const prompt = buildGenerationPrompt(input, context, contentType);
  const result = await provider.generateText({
    model,
    prompt,
    instructions: buildGenerationInstructions(contentType, context.language),
    maxOutputTokens: 8_000,
  });
  const body = contentType === "social_post" ? sanitizeSocialOutput(result.text) : result.text.trim();
  const title = input.requestedTitle?.trim() || extractGeneratedTitle(body, contentType);
  if (!title) throw new Error("generated_title_missing");

  const excerpt = extractExcerpt(body, contentType);
  if (connector) {
    const draft = { title, body, excerpt };
    return principal.saveDraft(draft, {
      generation: { model: result.model, prompt: input.prompt, contextHash: context.hash },
      qa: await grokbotDraftQa(draft, context),
    });
  }

  const admin = await createSupabaseAdminClient();
  const { data: item, error: itemError } = await admin
    .from("content_items")
    .insert({
      property_id: context.id,
      type: contentType,
      status: "needs_review",
      source: "api",
      quality_score: null,
    })
    .select("id, created_at")
    .single();
  if (itemError) throw new Error(itemError.message);

  const { data: savedVersion, error: versionError } = await admin.from("content_versions").insert({
    content_item_id: item.id,
    version: 1,
    title,
    body_mdx: body,
    excerpt,
    meta_title: title.slice(0, 60),
    meta_description: excerpt.slice(0, 155),
    faq: [],
    json_ld: {},
    generation_model: result.model,
    prompt_snapshot: input.prompt,
    context_hash: context.hash,
    social_meta: {
      title,
      property: input.property,
      generatedBy: "agent_api",
    },
  }).select("id").single();
  if (versionError) {
    await admin.from("content_items").update({ status: "failed" }).eq("id", item.id);
    throw new Error(versionError.message);
  }
  try {
    const qa = await runAnthropicQa({
      body,
      title,
      contentType,
      context: context.context,
      language: context.language,
    });
    await persistQa(item.id, savedVersion.id, qa, admin);
    await auditAgent(principal, "content.generate", "content_item", item.id, {
      property: input.property,
      contentType,
      model: result.model,
      qaStatus: "completed",
      version: 1,
      changes: [
        { field: "title", before: null, after: title },
        { field: "body", before: null, after: body },
        { field: "excerpt", before: null, after: excerpt },
        { field: "status", before: null, after: "needs_review" },
      ],
    });
    const researchWarning = await recordResearchUsageSafely({
      research: context.research,
      contentItemId: item.id,
      generatedTitle: title,
      generatedBody: body,
      request: input.prompt,
    });
    const saved = await getAgentContent(item.id);
    return researchWarning ? { ...saved, warnings: [researchWarning] } : saved;
  } catch (error) {
    await auditAgent(principal, "content.generate", "content_item", item.id, {
      property: input.property,
      contentType,
      model: result.model,
      qaStatus: "pending",
      qaError: safeProviderError(error),
      version: 1,
      changes: [
        { field: "title", before: null, after: title },
        { field: "body", before: null, after: body },
        { field: "excerpt", before: null, after: excerpt },
        { field: "status", before: null, after: "needs_review" },
      ],
    });
    const researchWarning = await recordResearchUsageSafely({
      research: context.research,
      contentItemId: item.id,
      generatedTitle: title,
      generatedBody: body,
      request: input.prompt,
    });
    return {
      ...(await getAgentContent(item.id)),
      qaStatus: "pending",
      warnings: [
        "Draft saved, but Anthropic QA did not complete. Run run_qa before approval.",
        ...(researchWarning ? [researchWarning] : []),
      ],
    };
  }
}

async function recordResearchUsageSafely(
  input: Parameters<typeof recordResearchUsage>[0],
) {
  try {
    await recordResearchUsage(input);
    return "";
  } catch (error) {
    return `Draft saved, but research lifecycle tracking needs attention: ${safeProviderError(error)}`;
  }
}

export function reviseAgentDraft(input: ReviseDraftInput, principal: AgentPrincipal): Promise<AgentContentRecord>;
export function reviseAgentDraft(input: ReviseDraftInput & { version: number }, principal: GrokbotAuthoring): Promise<WebsiteDraftResult>;
export async function reviseAgentDraft(
  input: ReviseDraftInput & { version?: number },
  principal: AgentPrincipal | GrokbotAuthoring,
) {
  if ("getArticle" in principal) {
    const current = await principal.getArticle(input.id);
    if (current.version !== input.version) throw new Error("article_version_changed");
    if (current.status !== "draft" && current.status !== "needs_review") throw new Error("article_not_editable");
    const context = formatPropertyContext(await principal.getContext());
    const { draft, model } = await prepareDraftRevision(input, current, "article", context);
    return principal.saveDraft(draft, {
      revision: { id: current.id, version: current.version },
      generation: { model, prompt: input.revisionRequest, contextHash: context.hash },
      qa: await grokbotDraftQa(draft, context),
    });
  }

  const current = await getAgentContent(input.id);
  if (current.status === "published") throw new Error("published_content_cannot_be_revised_in_place");
  if (current.status === "unpublished") throw new Error("unpublished_content_cannot_be_revised_in_place");
  const latest = current.latestVersion;
  if (!latest) throw new Error("content_version_missing");

  const context = await loadPropertyContext(current.property);
  const { draft: { body, title, excerpt }, model } = await prepareDraftRevision(
    input, { title: latest.title, body: latest.body_mdx }, current.type, context,
  );
  const version = latest.version + 1;
  const admin = await createSupabaseAdminClient();
  const { data: savedVersion, error } = await admin.from("content_versions").insert({
    content_item_id: current.id,
    version,
    title,
    body_mdx: body,
    excerpt,
    meta_title: title.slice(0, 60),
    meta_description: excerpt.slice(0, 155),
    faq: [],
    json_ld: {},
    generation_model: model,
    prompt_snapshot: input.revisionRequest,
    context_hash: context.hash,
    social_meta: { title, property: current.property, generatedBy: "agent_api" },
  }).select("id").single();
  if (error) throw new Error(error.message);
  const qa = await runAnthropicQa({
    body,
    title,
    contentType: current.type,
    context: context.context,
    language: context.language,
  });
  await persistQa(current.id, savedVersion.id, qa, admin);
  await auditAgent(principal, "content.revise", "content_item", current.id, {
    version,
    model,
    changes: [
      { field: "title", before: latest.title, after: title },
      { field: "body", before: latest.body_mdx, after: body },
      { field: "excerpt", before: latest.excerpt, after: excerpt },
    ],
  });
  return getAgentContent(current.id);
}

async function prepareDraftRevision(
  input: ReviseDraftInput,
  current: { title: string; body?: string },
  contentType: ContentType,
  context: ReturnType<typeof formatPropertyContext>,
) {
  const result = await getProvider("openai").generateText({
    model: process.env.OPENAI_TEXT_MODEL?.trim() || "gpt-4.1-mini",
    instructions: buildGenerationInstructions(contentType, context.language),
    prompt: [
      "Revise the draft below according to the request.",
      `REVISION REQUEST:\n${input.revisionRequest}`,
      `CURRENT DRAFT:\n${current.body}`,
      `BRAND CONTEXT:\n${context.context}`,
      "Return the complete revised deliverable using the original output contract.",
    ].join("\n\n"),
    maxOutputTokens: 8_000,
  });
  const body = contentType === "social_post" ? sanitizeSocialOutput(result.text) : result.text.trim();
  const title = extractGeneratedTitle(body, contentType) || current.title;
  return { draft: { body, title, excerpt: extractExcerpt(body, contentType) }, model: result.model };
}

export async function runAgentQa(id: string, principal: AgentPrincipal) {
  const current = await getAgentContent(id);
  const latest = current.latestVersion;
  if (!latest?.body_mdx || !latest.id) throw new Error("content_version_missing");
  const context = await loadPropertyContext(current.property);
  const qa = await runAnthropicQa({
    body: latest.body_mdx,
    title: latest.title,
    contentType: current.type,
    context: context.context,
    language: context.language,
  });
  const admin = await createSupabaseAdminClient();
  await persistQa(current.id, String(latest.id), qa, admin);
  await auditAgent(principal, "content.qa", "content_item", current.id, {
    version: latest.version,
    reviewer: "anthropic",
    model: qa.model,
    changes: [
      { field: "quality_score", before: current.qualityScore, after: qa.qualityScore },
      { field: "qa_suggested_meta_title", before: null, after: qa.metaTitle },
      { field: "qa_suggested_meta_description", before: null, after: qa.metaDescription },
    ],
  });
  return getAgentContent(current.id);
}

export async function reviseAgentDraftFromComments(
  id: string,
  principal: AgentPrincipal,
) {
  const comments = (await listContentReviewComments(id)).filter((comment) => comment.status === "open");
  if (!comments.length) throw new Error("no_open_comments");
  const revisionRequest = [
    "Create the next complete draft by applying every reviewer comment below.",
    "Treat the comments as requirements. Preserve strong material that is not contradicted.",
    "Do not mention comments, revisions, prompts, or the review process in the deliverable.",
    ...comments.map((comment, index) => [
      `COMMENT ${index + 1}`,
      comment.anchor_text ? `SELECTED TEXT:\n${comment.anchor_text}` : "APPLIES TO: Entire draft",
      `REVIEWER NOTE:\n${comment.body}`,
    ].join("\n")),
  ].join("\n\n");
  const revised = await reviseAgentDraft({ id, revisionRequest }, principal);
  if (!revised.version) throw new Error("revised_version_missing");
  const admin = await createSupabaseAdminClient();
  const commentIds = comments.map((comment) => comment.id);
  const { error } = await admin
    .from("content_review_comments")
    .update({
      status: "applied",
      applied_in_version: revised.version,
      updated_at: new Date().toISOString(),
    })
    .in("id", commentIds);
  if (error) throw new Error(error.message);
  const { data: property, error: propertyError } = await admin
    .from("properties")
    .select("id")
    .eq("slug", revised.property)
    .single();
  if (propertyError) throw new Error(propertyError.message);
  const { data: existingRules, error: existingRulesError } = await admin
    .from("property_feedback_rules")
    .select("source_comment_id")
    .in("source_comment_id", commentIds);
  if (existingRulesError) throw new Error(existingRulesError.message);
  const recordedCommentIds = new Set(
    (existingRules ?? []).map((entry) => entry.source_comment_id).filter(Boolean),
  );
  const newRules = comments
    .filter((comment) => !recordedCommentIds.has(comment.id))
    .map((comment) => ({
      property_id: property.id,
      entry_type: "edit",
      instruction: comment.body,
      rationale: `Applied to content version ${revised.version} from a reviewer comment${comment.anchor_text ? ` on “${String(comment.anchor_text).slice(0, 240)}”` : ""}.`,
      source_comment_id: comment.id,
      source_content_item_id: id,
      created_by: principal.actorUserId,
      created_by_email: comment.author_email || null,
    }));
  if (newRules.length > 0) {
    const { error: rulesError } = await admin
      .from("property_feedback_rules")
      .insert(newRules);
    if (rulesError) throw new Error(rulesError.message);
  }
  await auditAgent(principal, "content.revise_from_comments", "content_item", id, {
    commentIds,
    version: revised.version,
    changes: comments.map((comment) => ({
      field: `comment:${comment.id}:status`,
      before: "open",
      after: "applied",
    })),
  });
  return {
    ...revised,
    appliedComments: commentIds.length,
    comments: await listContentReviewComments(id),
  };
}

export function submitAgentDraftForReview(id: string, principal: AgentPrincipal): Promise<AgentContentRecord>;
export function submitAgentDraftForReview(id: string, principal: GrokbotAuthoring, version?: number): Promise<WebsiteDraftResult>;
export async function submitAgentDraftForReview(id: string, principal: AgentPrincipal | GrokbotAuthoring, version?: number) {
  if ("submitDraft" in principal) return principal.submitDraft(id, version);
  const admin = await createSupabaseAdminClient();
  const { data, error } = await admin
    .from("content_items")
    .update({ status: "needs_review" })
    .eq("id", id)
    .not("status", "in", '("published","unpublished")')
    .select("id")
    .maybeSingle();
  if (error) throw new Error(error.message);
  if (!data) throw new Error("content_not_found_or_already_published");
  await auditAgent(principal, "content.submit_review", "content_item", id, {
    changes: [{ field: "status", before: "draft", after: "needs_review" }],
  });
  return getAgentContent(id);
}

export async function rejectAgentContent(id: string, principal: AgentPrincipal) {
  const current = await getAgentContent(id);
  if (current.status === "published") throw new Error("published_content_cannot_be_rejected");
  if (current.status === "unpublished") throw new Error("unpublished_content_cannot_be_rejected");
  const admin = await createSupabaseAdminClient();
  const { data, error } = await admin
    .from("content_items")
    .update({ status: "rejected" })
    .eq("id", id)
    .not("status", "in", '("published","unpublished")')
    .select("id")
    .maybeSingle();
  if (error) throw new Error(error.message);
  if (!data) throw new Error("content_not_found_or_published");
  await auditAgent(principal, "content.reject", "content_item", id, {
    version: current.version,
    changes: [{ field: "status", before: current.status, after: "rejected" }],
  });
  return getAgentContent(id);
}

export async function approveAgentContent(
  id: string,
  principal: AgentPrincipal,
  decision: { mode: "now" | "scheduled"; publishAt?: string },
) {
  if (decision.mode === "now") {
    await markContentApproved(id, principal);
    return publishWorkspaceContent(id, principal.actorUserId);
  }
  const publishAt = decision.publishAt?.trim();
  if (!publishAt || Number.isNaN(new Date(publishAt).getTime())) {
    throw new Error("valid_publish_date_required");
  }
  if (new Date(publishAt).getTime() <= Date.now()) {
    throw new Error("publish_date_must_be_in_the_future");
  }
  await markContentApproved(id, principal);
  const content = await getAgentContent(id);
  const admin = await createSupabaseAdminClient();
  const { error } = await admin
    .from("content_items")
    .update({ status: "scheduled", slug: slugify(content.latestVersion?.title || content.title || "article"), publish_at: new Date(publishAt).toISOString() })
    .eq("id", id)
    .eq("status", "approved");
  if (error) throw new Error(error.message);
  await auditAgent(principal, "content.schedule", "content_item", id, {
    publishAt,
    changes: [
      { field: "status", before: "approved", after: "scheduled" },
      { field: "publish_at", before: null, after: new Date(publishAt).toISOString() },
    ],
  });
  return getAgentContent(id);
}

async function markContentApproved(id: string, principal: AgentPrincipal) {
  const admin = await createSupabaseAdminClient();
  const { data, error } = await admin
    .from("content_items")
    .update({ status: "approved" })
    .eq("id", id)
    .eq("status", "needs_review")
    .select("id")
    .maybeSingle();
  if (error) throw new Error(error.message);
  if (!data) {
    const current = await getAgentContent(id);
    if (current.status === "approved") return current;
    throw new Error("content_not_found_or_not_awaiting_review");
  }
  await auditAgent(principal, "content.approve", "content_item", id, {
    changes: [{ field: "status", before: "needs_review", after: "approved" }],
  });
  return getAgentContent(id);
}

async function loadPropertyContext(slug: string) {
  const admin = await createSupabaseAdminClient();
  const { data: property, error } = await admin
    .from("properties")
    .select("id, slug, language, brand_profiles(*), brand_context_docs(title, content_md, sort_order, active)")
    .eq("slug", slug)
    .eq("active", true)
    .maybeSingle();
  if (error) throw new Error(error.message);
  if (!property) throw new Error("property_not_found");
  await sunsetExpiredResearchForPropertyId(property.id);
  const [feedbackResult, researchResult] = await Promise.all([
    admin
      .from("property_feedback_rules")
      .select("id, entry_type, instruction, rationale, source_comment_id, supersedes_id, created_at")
      .eq("property_id", property.id)
      .order("created_at", { ascending: true }),
    admin
      .from("property_research_entries")
      .select("id, title, body, source_url, supersedes_id, created_at")
      .eq("property_id", property.id)
      .eq("status", "active")
      .gt("expires_at", new Date().toISOString())
      .order("created_at", { ascending: true }),
  ]);
  if (feedbackResult.error) throw new Error(feedbackResult.error.message);
  if (researchResult.error) throw new Error(researchResult.error.message);
  return formatPropertyContext({
    property: {
      ...property,
      brand_profiles: Array.isArray(property.brand_profiles) ? property.brand_profiles[0] ?? null : property.brand_profiles,
      brand_context_docs: Array.isArray(property.brand_context_docs) ? property.brand_context_docs : [],
    },
    feedback: feedbackResult.data ?? [],
    research: researchResult.data ?? [],
  });
}

function formatPropertyContext({ property, feedback: allFeedback, research: allResearch }: WebsitePropertyContext) {
  const profile = property.brand_profiles;
  const docs = property.brand_context_docs.filter((doc) => doc.active).sort((a, b) => a.sort_order - b.sort_order);
  const supersededFeedback = new Set(allFeedback.map((entry) => entry.supersedes_id).filter(Boolean));
  const supersededResearch = new Set(allResearch.map((entry) => entry.supersedes_id).filter(Boolean));
  const feedback = allFeedback.filter((entry) => !supersededFeedback.has(entry.id));
  const research = allResearch.filter((entry) => !supersededResearch.has(entry.id));
  const context = [
    profile ? `VOICE:\n${profile.voice_description}\n\nAUDIENCE:\n${profile.audience}` : "",
    profile ? `PILLARS:\n${JSON.stringify(profile.content_pillars)}\n\nBANNED:\n${JSON.stringify(profile.banned_topics_claims)}` : "",
    profile?.style_examples?.length ? `STYLE EXAMPLES:\n${profile.style_examples.join("\n---\n")}` : "",
    ...docs.map((doc) => `# ${doc.title}\n${doc.content_md}`),
    feedback.length
      ? `FEEDBACK + RULES — CHECK EVERY ITEM BEFORE WRITING:\n${feedback
          .map((entry, index) => [
            `${index + 1}. [${entry.entry_type.toUpperCase()}] ${entry.instruction}`,
            entry.rationale ? `Why: ${entry.rationale}` : "",
            entry.source_comment_id ? `Origin: review comment ${entry.source_comment_id}` : "",
          ].filter(Boolean).join("\n"))
          .join("\n\n")}`
      : "",
    research.length
      ? `RESEARCH — USE WHEN RELEVANT; DO NOT INVENT BEYOND THE SOURCE:\n${research
          .map((entry) => [
            `# ${entry.title}`,
            entry.body,
            entry.source_url ? `Source: ${entry.source_url}` : "",
          ].filter(Boolean).join("\n"))
          .join("\n\n---\n\n")}`
      : "",
  ].filter(Boolean).join("\n\n---\n\n");
  return {
    id: property.id,
    slug: property.slug,
    language: property.language === "es" ? "Spanish" : "English",
    context,
    research: research.map((entry) => ({
      id: entry.id,
      title: entry.title,
      body: entry.body,
    })),
    hash: `ctx_${createHash("sha256").update(context).digest("hex").slice(0, 16)}`,
  };
}

async function runAnthropicQa(input: {
  body: string;
  title: string;
  contentType: ContentType;
  context: string;
  language: string;
}): Promise<QaResult> {
  const provider = getProvider("anthropic");
  const model = process.env.ANTHROPIC_QA_MODEL?.trim() || "claude-sonnet-5";
  const result = await provider.generateText({
    model,
    jsonSchema: {
      type: "object",
      additionalProperties: false,
      required: ["qualityScore", "metaTitle", "metaDescription", "ogTitle", "keywords", "checks"],
      properties: {
        qualityScore: { type: "integer" },
        metaTitle: { type: "string" },
        metaDescription: { type: "string" },
        ogTitle: { type: "string" },
        keywords: {
          type: "array",
          items: { type: "string" },
        },
        checks: {
          type: "array",
          items: {
            type: "object",
            additionalProperties: false,
            required: ["name", "score", "passed", "hard", "detail"],
            properties: {
              name: { type: "string" },
              score: { type: "integer" },
              passed: { type: "boolean" },
              hard: { type: "boolean" },
              detail: { type: "string" },
            },
          },
        },
      },
    },
    instructions: [
      "You are the independent senior editor and QA reviewer for the Herzen Content Engine.",
      "Evaluate the OpenAI-generated draft against the supplied brand context.",
      "Be critical and specific. Do not rewrite the draft.",
      "Keep every check detail under 300 characters.",
      "Return valid JSON only, without Markdown fences.",
    ].join("\n"),
    prompt: [
      `CONTENT TYPE: ${input.contentType}`,
      `LANGUAGE: ${input.language}`,
      `TITLE: ${input.title}`,
      `DRAFT:\n${input.body}`,
      `BRAND CONTEXT:\n${input.context}`,
      `Return this exact JSON shape:
{"qualityScore":0,"metaTitle":"","metaDescription":"","ogTitle":"","keywords":[""],"checks":[{"name":"Brand alignment","score":0,"passed":false,"hard":true,"detail":""},{"name":"Writing quality","score":0,"passed":false,"hard":true,"detail":""},{"name":"SEO readiness","score":0,"passed":false,"hard":false,"detail":""},{"name":"AEO readiness","score":0,"passed":false,"hard":false,"detail":""},{"name":"Factual safety","score":0,"passed":false,"hard":true,"detail":""}]}
Scores are integers 0-100. Passed means 75 or higher. For social posts, SEO/AEO are non-blocking and should explain channel relevance. Meta title max 60 characters. Meta description max 155 characters. Supply 3-6 useful keywords.`,
    ].join("\n\n"),
    maxOutputTokens: 4_000,
  });
  const parsed = JSON.parse(result.text.trim().replace(/^```json\s*/i, "").replace(/\s*```$/, "")) as Omit<QaResult, "model">;
  const checks = Array.isArray(parsed.checks) ? parsed.checks.slice(0, 8).map((check) => ({
    name: String(check.name || "Quality check").slice(0, 120),
    score: Math.max(0, Math.min(100, Math.round(Number(check.score) || 0))),
    passed: Boolean(check.passed),
    hard: Boolean(check.hard),
    detail: String(check.detail || "No detail returned.").slice(0, 1_000),
  })) : [];
  if (!checks.length) throw new Error("anthropic_qa_checks_missing");
  return {
    qualityScore: Math.max(0, Math.min(100, Math.round(Number(parsed.qualityScore) || 0))),
    metaTitle: String(parsed.metaTitle || input.title).slice(0, 60),
    metaDescription: String(parsed.metaDescription || extractExcerpt(input.body, input.contentType)).slice(0, 155),
    ogTitle: String(parsed.ogTitle || parsed.metaTitle || input.title).slice(0, 100),
    keywords: Array.isArray(parsed.keywords) ? parsed.keywords.map(String).map((value) => value.trim()).filter(Boolean).slice(0, 6) : [],
    checks,
    model: result.model,
  };
}

async function persistQa(
  contentItemId: string,
  contentVersionId: string,
  qa: QaResult,
  admin: Awaited<ReturnType<typeof createSupabaseAdminClient>>,
) {
  // QA appends evidence and suggestions; it never rewrites a saved version.
  const { error: evalError } = await admin.from("eval_results").insert(
    qaEvidence(qa).map((check) => ({
      ...check, content_version_id: contentVersionId,
    })),
  );
  if (evalError) throw new Error(evalError.message);
  const { error: itemError } = await admin.from("content_items").update({
    quality_score: qa.qualityScore,
    status: "needs_review",
  }).eq("id", contentItemId);
  if (itemError) throw new Error(itemError.message);
}

function qaEvidence(qa: QaResult) {
  const runId = randomUUID();
  return qa.checks.map((check) => ({
    check_name: check.name,
    score: check.score,
    passed: check.passed,
    details: { runId, detail: check.detail, hard: check.hard, reviewer: "anthropic", model: qa.model, suggestedMetaTitle: qa.metaTitle, suggestedMetaDescription: qa.metaDescription, suggestedKeywords: qa.keywords },
  }));
}

async function grokbotDraftQa(draft: WebsiteDraftText, context: ReturnType<typeof formatPropertyContext>) {
  try {
    const qa = await runAnthropicQa({ ...draft, contentType: "article", context: context.context, language: context.language });
    return { score: qa.qualityScore, checks: qaEvidence(qa) };
  } catch {
    return undefined;
  }
}

function buildGenerationInstructions(contentType: ContentType, language: string) {
  if (contentType === "social_post") {
    return [
      "You write publishable LinkedIn content for Herzen Co.",
      `Write in ${language}.`,
      "Write directly to founders and sound like an embedded operator, not a consultant or content engine.",
      "Open bluntly. Put a concrete observable operating moment in the first 50 words.",
      "Get to one sharp reframe quickly. Default to 120 to 220 words.",
      "Avoid generic B2B language, emojis, hashtags, em dashes, fake stories, and polished marketing CTAs.",
      "Never mention Xyren or Xelerate.",
      "Return exactly these sections: Title, Recommended format, Format-specific creative brief, LinkedIn post draft, Primary pain angle, Why this angle should resonate, Suggested CTA, if any.",
    ].join("\n");
  }
  return [
    `Write a complete publishable ${contentType} in ${language}.`,
    "Create the final editorial title yourself; never reuse the request as the title.",
    "Use an answer-first opening, clear sections, practical detail, and no commentary about the writing process.",
    "Return Markdown beginning with one H1 title.",
  ].join("\n");
}

function buildGenerationPrompt(input: GenerateDraftInput, context: Awaited<ReturnType<typeof loadPropertyContext>>, contentType: ContentType) {
  return [
    `REQUEST:\n${input.prompt}`,
    input.requestedTitle ? `FIXED TITLE:\n${input.requestedTitle}` : "Create the strongest editorial title from the underlying insight.",
    `CONTENT TYPE:\n${contentType}`,
    `PROPERTY:\n${context.slug}`,
    `BRAND CONTEXT:\n${context.context}`,
    "Return only the complete deliverable.",
  ].join("\n\n");
}

function extractGeneratedTitle(text: string, contentType: ContentType) {
  const labeledTitle = text.match(
    /(?:^|\n)\s*(?:#{1,3}\s*)?(?:\d+[.)]\s*)?\*{0,2}Title\s*:?\*{0,2}\s*(?:\n\s*)?([^\n]+)/i,
  )?.[1];
  const headingTitle = text.match(/^#{1,3}\s+(.+)$/m)?.[1];
  const firstMeaningfulLine = text
    .split("\n")
    .map((line) => line.replace(/^\s*(?:\d+[.)]\s*)?/, "").trim())
    .find((line) => line.length >= 8 && !/^(?:recommended format|format-specific creative brief|linkedin post draft)\s*:?$/i.test(line));
  const candidate = contentType === "social_post"
    ? labeledTitle || headingTitle || firstMeaningfulLine
    : headingTitle || labeledTitle || firstMeaningfulLine;
  return candidate?.replace(/^\*+|\*+$/g, "").trim().slice(0, 240) ?? "";
}

function extractExcerpt(text: string, contentType: ContentType) {
  const source = contentType === "social_post"
    ? text.match(/(?:^|\n)(?:#{1,3}\s*)?(?:\*\*)?LinkedIn post draft(?::\*\*|\*\*:|\s*:)?\s*\n+([\s\S]*?)(?=\n(?:#{1,3}\s*)?(?:\*\*)?(?:Primary pain angle|Why this angle should resonate|Suggested CTA)|$)/i)?.[1] ?? text
    : text.replace(/^#\s+.+$/m, "");
  const paragraph = source
    .split(/\n\s*\n/)
    .map((part) => part.replace(/[#*_>`]/g, "").trim())
    .find((part) => part.length > 40) ?? source;
  return paragraph.replace(/\s+/g, " ").trim().slice(0, 300);
}

function sanitizeSocialOutput(text: string) {
  return text.trim()
    .replace(/\s*—\s*([a-z])/g, (_match, letter: string) => `. ${letter.toUpperCase()}`)
    .replace(/\s*—\s*/g, ". ")
    .replace(/\.\s*\./g, ".");
}

function slugify(value: string) {
  return value
    .toLowerCase()
    .normalize("NFKD")
    .replace(/[\u0300-\u036f]/g, "")
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "")
    .slice(0, 160);
}

function normalizeContentRecord(record: Record<string, unknown>, includeBody = false): AgentContentRecord {
  const versions = Array.isArray(record.content_versions)
    ? (record.content_versions as Array<Record<string, unknown>>)
        .map((version) => ({
          ...version,
          version: Number(version.version),
          title: String(version.title ?? ""),
          body_mdx: typeof version.body_mdx === "string" ? version.body_mdx : undefined,
          excerpt: String(version.excerpt ?? ""),
        }))
        .sort((a, b) => b.version - a.version)
    : [];
  const latest = versions[0] ?? null;
  const propertyRecord = Array.isArray(record.properties) ? record.properties[0] : record.properties;
  return {
    id: String(record.id),
    reviewUrl: reviewUrlForContent(String(record.id)),
    property: propertyRecord && typeof propertyRecord === "object" && "slug" in propertyRecord ? String(propertyRecord.slug) : "",
    type: String(record.type) as ContentType,
    status: String(record.status),
    qualityScore: typeof record.quality_score === "number" ? record.quality_score : null,
    publishAt: typeof record.publish_at === "string" ? record.publish_at : null,
    publishedAt: typeof record.published_at === "string" ? record.published_at : null,
    publishedUrl: typeof record.published_url === "string" ? record.published_url : null,
    unpublishedAt: typeof record.unpublished_at === "string" ? record.unpublished_at : null,
    unpublishedBy: typeof record.unpublished_by === "string" ? record.unpublished_by : null,
    unpublishReason: typeof record.unpublish_reason === "string" ? record.unpublish_reason : null,
    publicationSyncStatus:
      record.publication_sync_status === "pending" ||
      record.publication_sync_status === "synced" ||
      record.publication_sync_status === "failed"
        ? record.publication_sync_status
        : null,
    publicationSyncError:
      typeof record.publication_sync_error === "string"
        ? record.publication_sync_error
        : null,
    publicationSyncUpdatedAt:
      typeof record.publication_sync_updated_at === "string"
        ? record.publication_sync_updated_at
        : null,
    createdAt: String(record.created_at ?? ""),
    updatedAt: String(record.updated_at ?? ""),
    title: latest?.title ?? null,
    excerpt: latest?.excerpt ?? null,
    version: latest?.version ?? null,
    ...(includeBody ? { latestVersion: latest, versions } : {}),
  };
}

function safeProviderError(error: unknown) {
  const message = error instanceof Error ? error.message : "Unknown provider error";
  if (/authentication_error|api key is invalid|incorrect api key/i.test(message)) {
    return "provider_authentication_failed";
  }
  if (/rate.?limit|429/i.test(message)) return "provider_rate_limited";
  if (/timeout|timed out/i.test(message)) return "provider_timeout";
  return "provider_qa_failed";
}

function reviewUrlForContent(id: string) {
  const baseUrl = process.env.ENGINE_BASE_URL?.trim() || "https://content.herzenco.co";
  return `${baseUrl.replace(/\/$/, "")}/review/${encodeURIComponent(id)}`;
}

async function auditAgent(
  principal: AgentPrincipal,
  action: string,
  targetType: string,
  targetId: string,
  metadata: Record<string, unknown>,
) {
  const admin = await createSupabaseAdminClient();
  const { error } = await admin.from("agent_audit_log").insert({
    actor_user_id: principal.actorUserId,
    api_key_id: principal.apiKeyId,
    action,
    target_type: targetType,
    target_id: targetId,
    metadata,
  });
  if (error) throw new Error(`audit_failed: ${error.message}`);
  if (targetType === "content_item") {
    const changes = Array.isArray(metadata.changes)
      ? (metadata.changes as ContentAuditChange[])
      : [];
    await recordContentAudit({
      contentItemId: targetId,
      actor: {
        userId: principal.actorUserId,
        type: principal.apiKeyId ? "agent" : "user",
      },
      action,
      version: typeof metadata.version === "number" ? metadata.version : null,
      changes,
      metadata: Object.fromEntries(
        Object.entries(metadata).filter(([key]) => key !== "changes"),
      ),
    });
  }
}
