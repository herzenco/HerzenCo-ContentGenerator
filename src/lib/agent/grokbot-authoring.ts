import "server-only";

import type { SupabaseClient } from "@supabase/supabase-js";

export const websiteProperty = "herzenco";

export interface WebsiteDraftText {
  title: string;
  body: string;
  excerpt: string;
}

export interface WebsiteDraftResult {
  id: string;
  version: number;
  status: string;
  qaStatus?: "completed" | "pending";
}

export interface WebsiteArticle extends WebsiteDraftResult, WebsiteDraftText {
  slug: string | null;
  comments: Record<string, unknown>[];
}

export interface WebsitePropertyContext {
  property: {
    id: string;
    slug: string;
    language: string;
    brand_profiles: {
      voice_description: string;
      audience: string;
      content_pillars: unknown;
      banned_topics_claims: unknown;
      style_examples: string[] | null;
    } | null;
    brand_context_docs: { title: string; content_md: string; sort_order: number; active: boolean }[];
  };
  feedback: {
    id: string;
    entry_type: string;
    instruction: string;
    rationale: string | null;
    source_comment_id: string | null;
    supersedes_id: string | null;
  }[];
  research: {
    id: string;
    title: string;
    body: string;
    source_url: string | null;
    supersedes_id: string | null;
  }[];
}

export function grokbotAuthoring(db: SupabaseClient, token: string) {
  async function call<T>(name: string, args: Record<string, unknown> = {}): Promise<T> {
    const { data, error } = await db.rpc(name, { ...args, p_token: token });
    if (error) throw new Error(error.message);
    return data;
  }

  return {
    getArticle: (id: string) => call<WebsiteArticle>("grokbot_get_article", { p_id: id }),
    getContext: () => call<WebsitePropertyContext>("grokbot_authoring_context"),
    saveDraft: (draft: WebsiteDraftText, options: {
      slug?: string;
      revision?: { id: string; version: number };
      generation?: { model: string; prompt: string; contextHash: string };
      qa?: { score: number; checks: Record<string, unknown>[] };
    } = {}) => call<WebsiteDraftResult>("grokbot_save_draft", {
      p_title: draft.title,
      p_body: draft.body,
      p_excerpt: draft.excerpt,
      p_slug: options.slug ?? null,
      p_id: options.revision?.id ?? null,
      p_version: options.revision?.version ?? null,
      p_generation: options.generation ?? null,
      p_qa: options.qa ?? null,
    }),
    submitDraft: (id: string, version?: number) => call<WebsiteDraftResult>("grokbot_submit_draft", {
      p_id: id, p_version: version ?? null,
    }),
  };
}

export type GrokbotAuthoring = ReturnType<typeof grokbotAuthoring>;
