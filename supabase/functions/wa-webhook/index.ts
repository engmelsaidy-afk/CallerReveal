// WhatsApp webhook: Meta calls this when someone sends a message to the app's WhatsApp number.
// GET  = Meta checks the URL (verify token).  POST = incoming messages (signed with the app secret).
// Secrets: WHATSAPP_VERIFY_TOKEN, WHATSAPP_APP_SECRET, NUMBER_HASH_KEY.

import { createClient } from "npm:@supabase/supabase-js@2";

const url = Deno.env.get("SUPABASE_URL")!;
const secretKeys = Deno.env.get("SUPABASE_SECRET_KEYS");
const serviceKey = secretKeys
  ? JSON.parse(secretKeys)["default"]
  : Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const admin = createClient(url, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });

const enc = new TextEncoder();
const hex = (b: ArrayBuffer) => Array.from(new Uint8Array(b), (x) => x.toString(16).padStart(2, "0")).join("");

async function hmac(key: string, data: Uint8Array | string): Promise<string> {
  const k = await crypto.subtle.importKey("raw", enc.encode(key), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return hex(await crypto.subtle.sign("HMAC", k, typeof data === "string" ? enc.encode(data) : data));
}

function sameText(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let r = 0;
  for (let i = 0; i < a.length; i++) r |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return r === 0;
}

Deno.serve(async (req) => {
  const u = new URL(req.url);

  // Meta's one-time check when the webhook URL is saved.
  if (req.method === "GET") {
    const expected = Deno.env.get("WHATSAPP_VERIFY_TOKEN") ?? "";
    if (u.searchParams.get("hub.mode") === "subscribe" && expected &&
        u.searchParams.get("hub.verify_token") === expected) {
      return new Response(u.searchParams.get("hub.challenge") ?? "", { status: 200 });
    }
    return new Response("forbidden", { status: 403 });
  }
  if (req.method !== "POST") return new Response("method not allowed", { status: 405 });

  // Only accept messages really sent by Meta (signed with the app secret).
  const raw = new Uint8Array(await req.arrayBuffer());
  const appSecret = Deno.env.get("WHATSAPP_APP_SECRET") ?? "";
  const sig = (req.headers.get("x-hub-signature-256") ?? "").replace(/^sha256=/, "");
  if (!appSecret || !sig || !sameText(await hmac(appSecret, raw), sig)) {
    console.error("wa-webhook: bad or missing signature");
    return new Response("bad signature", { status: 401 });
  }

  const hashKey = Deno.env.get("NUMBER_HASH_KEY") ?? "";
  try {
    const body = JSON.parse(new TextDecoder().decode(raw));
    for (const entry of body.entry ?? []) {
      for (const change of entry.changes ?? []) {
        for (const m of change.value?.messages ?? []) {
          const from = "+" + String(m.from ?? "").replace(/\D/g, "");
          const text = m.type === "text" ? String(m.text?.body ?? "") : "";
          const fromHash = await hmac(hashKey, from);
          // "CallerReveal: K7P2Q9" -> sign-in code
          const code = text.toUpperCase().match(/CALLERREVEAL\W*([A-Z0-9]{6})/)?.[1];
          if (code) {
            const { data } = await admin.rpc("api_wa_match", { p_code: code, p_from_hash: fromHash });
            console.log("wa-webhook: code", data?.matched ? "matched" : "no match");
          }
          await admin.rpc("api_wa_inbound", {
            p_hash: fromHash,
            p_last3: from.slice(-3),
            p_type: String(m.type ?? ""),
            p_body: text,
          });
        }
      }
    }
  } catch (e) {
    console.error("wa-webhook: bad body", (e as Error).message);
  }
  // Always 200 so Meta doesn't keep retrying.
  return new Response("ok", { status: 200 });
});
