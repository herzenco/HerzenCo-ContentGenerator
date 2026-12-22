import "server-only";

import { createClient } from "@supabase/supabase-js";

export function createSupabasePublicClient() {
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL?.trim();
  const publishableKey = (
    process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY ??
    process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY
  )?.trim();

  if (!url || !publishableKey) {
    throw new Error("Supabase public credentials are not configured");
  }

  return createClient(url, publishableKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
}

export async function createSupabaseAdminClient() {
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL?.trim();
  const serviceRoleKey = process.env.SUPABASE_SERVICE_ROLE_KEY?.trim();

  if (!url) throw new Error("Supabase URL is not configured");
  if (!serviceRoleKey) {
    const { createServerSupabaseClient } = await import("@/utils/supabase/server");
    return createServerSupabaseClient();
  }

  return createClient(url, serviceRoleKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
}

export async function getServerUser(client: Awaited<ReturnType<typeof createSupabaseAdminClient>>, userId: string) {
  if (process.env.SUPABASE_SERVICE_ROLE_KEY) return client.auth.admin.getUserById(userId);
  const result = await client.auth.getUser();
  return { data: { user: result.data.user?.id === userId ? result.data.user : null }, error: result.error };
}
