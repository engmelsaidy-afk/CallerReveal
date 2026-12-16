// Helpers for the full emulator test only (run when asked, not on every build).
// POST with the test account's login: { "action": "fixture" | "cleanup" }
// The database allows them only for the test account (app_settings.test_phone),
// and they touch only the fake numbers +2019000000xx (019 is not a real prefix).

import { createClient } from "npm:@supabase/supabase-js@2";

const url = Deno.env.get("SUPABASE_URL")!;
const secretKeys = Deno.env.get("SUPABASE_SECRET_KEYS");
const serviceKey = secretKeys
  ? JSON.parse(secretKeys)["default"]
  : Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const admin = createClient(url, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });

const hex = (b: ArrayBuffer) => Array.from(new Uint8Array(b), (x) => x.toString(16).padStart(2, "0")).join("");

async function hashNumber(e164: string): Promise<string> {
  const key = await crypto.subtle.importKey(
    "raw", new TextEncoder().encode(Deno.env.get("NUMBER_HASH_KEY") ?? ""),
    { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return hex(await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(e164)));
}

async function offlineHash(e164: string): Promise<string> {
  return hex(await crypto.subtle.digest("SHA-256", new TextEncoder().encode("cr-offline-v1:" + e164))).slice(0, 16);
}

// 01900000001 spam, ...02 suspicious, ...03 business (confirmed), ...04 unconfirmed name, ...05 unknown
const ROLES = ["spam", "suspicious", "business", "unconfirmed", "unknown"];

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);
  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  const { data, error } = await admin.auth.getUser(token);
  if (error || !data?.user) return json({ error: "not_signed_in" }, 401);
  let body: Record<string, unknown> = {};
  try {
    body = await req.json();
  } catch {
    return json({ error: "bad_request" }, 400);
  }
  if (body.action === "fixture") {
    const numbers = await Promise.all(ROLES.map(async (role, i) => {
      const e164 = `+2019000000${String(i + 1).padStart(2, "0")}`;
      return { role, hash: await hashNumber(e164), offline: await offlineHash(e164) };
    }));
    const { data: r, error: e } = await admin.rpc("api_test_fixture", { p_user: data.user.id, p_numbers: numbers });
    if (e) return json({ error: "server_error", detail: e.message }, 500);
    return json(r, r?.error ? 403 : 200);
  }
  if (body.action === "cleanup") {
    const { data: r, error: e } = await admin.rpc("api_test_cleanup", { p_user: data.user.id });
    if (e) return json({ error: "server_error", detail: e.message }, 500);
    return json(r, r?.error ? 403 : 200);
  }
  return json({ error: "bad_request" }, 400);
});
