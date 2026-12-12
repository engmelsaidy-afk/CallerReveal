// CallerReveal API: the only way the app reaches the data.
// POST /functions/v1/api  with  Authorization: Bearer <user access token>
// Body: { "action": "...", ...fields }
//
//   me                                   -> display name, searches left today
//   set_profile  { name }                -> sets my name, claims MY verified number
//   search       { number }              -> manual search (daily limit)
//   lookup       { number }              -> incoming-call lookup (no limit, counts the call)
//   report       { number, reason, note? }   reason: sales|fraud|harassment|robocall|other|safe
//   label        { number, name }        -> suggest a name for someone else's number
//   vote_name    { name_id, vote }       -> vote: correct | wrong | none
//   choose_best  { number, name_id }     -> pick the most accurate name for a number
//
//   set_profile also takes an optional { ref_code } on first sign-up.
//
// Phone numbers never reach the database: this function sends
// HMAC-SHA256(NUMBER_HASH_KEY, "+E164") instead. The key is an Edge Function secret,
// kept outside the database.

import { createClient } from "npm:@supabase/supabase-js@2";

const url = Deno.env.get("SUPABASE_URL")!;
const secretKeys = Deno.env.get("SUPABASE_SECRET_KEYS");
const serviceKey = secretKeys
  ? JSON.parse(secretKeys)["default"]
  : Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;

const admin = createClient(url, serviceKey, {
  auth: { persistSession: false, autoRefreshToken: false },
});

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });

// ---------- Hashing ----------
let hmacKey: CryptoKey | null = null;

async function getHmacKey(): Promise<CryptoKey | null> {
  if (hmacKey) return hmacKey;
  const secret = Deno.env.get("NUMBER_HASH_KEY");
  if (!secret || secret.length < 16) {
    console.error("NUMBER_HASH_KEY is missing or too short");
    return null;
  }
  hmacKey = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  return hmacKey;
}

async function hashNumber(e164: string): Promise<string | null> {
  const key = await getHmacKey();
  if (!key) return null;
  const sig = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(e164));
  return Array.from(new Uint8Array(sig), (b) => b.toString(16).padStart(2, "0")).join("");
}

const countryOf = (e164: string) => (e164.startsWith("+20") ? "EG" : "XX");

// Turn what the user typed into E.164 (+201001234567). Egypt is the default country.
export function toE164(raw: unknown): string | null {
  if (typeof raw !== "string") return null;
  // Arabic-Indic digits to Latin
  const latin = raw.replace(/[٠-٩]/g, (d) =>
    String(d.charCodeAt(0) - 0x0660)
  );
  const hadPlus = latin.trim().startsWith("+");
  let digits = latin.replace(/\D/g, "");
  if (!digits) return null;

  if (hadPlus) {
    // already international
  } else if (digits.startsWith("00")) {
    digits = digits.slice(2);
  } else if (digits.startsWith("0")) {
    digits = "20" + digits.slice(1); // local Egyptian number
  } else if (digits.startsWith("20") && digits.length >= 11) {
    // Egyptian number written without + or 0
  } else if (digits.startsWith("1") && digits.length === 10) {
    digits = "20" + digits; // mobile written without the leading 0
  } else {
    return null;
  }

  if (digits.length < 8 || digits.length > 15) return null;
  // Egyptian mobiles must be 01x + 8 digits
  if (digits.startsWith("201") && digits.length !== 12) return null;
  return "+" + digits;
}

async function rpc(fn: string, args: Record<string, unknown>) {
  const { data, error } = await admin.rpc(fn, args);
  if (error) {
    console.error(fn, error.message);
    return json({ error: "server_error" }, 500);
  }
  const status = data && typeof data === "object" && "error" in data ? 400 : 200;
  return json(data, status);
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);

  // 1. Who is calling? Verify the user's session token.
  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  if (!token) return json({ error: "not_signed_in" }, 401);
  const { data: auth, error: authError } = await admin.auth.getUser(token);
  if (authError || !auth?.user) return json({ error: "not_signed_in" }, 401);
  const user = auth.user;

  // 2. What do they want?
  let body: Record<string, unknown>;
  try {
    body = await req.json();
  } catch {
    return json({ error: "bad_request" }, 400);
  }
  const action = body.action;

  // The user's own number always comes from the verified login, never from the request.
  const own = user.phone ? toE164("+" + user.phone.replace(/^\+/, "")) : null;

  // The number the request is about (search, lookup, report, label).
  const target = toE164(body.number);

  const ownHash = own ? await hashNumber(own) : null;
  const targetHash = target ? await hashNumber(target) : null;
  if ((own && !ownHash) || (target && !targetHash)) {
    return json({ error: "server_error" }, 500); // NUMBER_HASH_KEY missing
  }

  switch (action) {
    case "me":
      return rpc("api_me", {
        p_user: user.id,
        p_own_hash: ownHash,
        p_country: own ? countryOf(own) : null,
      });

    case "set_profile":
      if (!own) return json({ error: "no_verified_phone" }, 400);
      return rpc("api_set_profile", {
        p_user: user.id,
        p_own_hash: ownHash,
        p_country: countryOf(own),
        p_name: String(body.name ?? ""),
        p_ref_code: body.ref_code ? String(body.ref_code).slice(0, 20) : null,
      });

    case "search":
    case "lookup":
      if (!target) return json({ error: "invalid_number" }, 400);
      return rpc("api_lookup", {
        p_user: user.id,
        p_hash: targetHash,
        p_country: countryOf(target),
        p_manual: action === "search",
      });

    case "report":
      if (!target) return json({ error: "invalid_number" }, 400);
      return rpc("api_report", {
        p_user: user.id,
        p_hash: targetHash,
        p_country: countryOf(target),
        p_reason: String(body.reason ?? ""),
        p_note: body.note ? String(body.note) : null,
      });

    case "label":
      if (!target) return json({ error: "invalid_number" }, 400);
      return rpc("api_suggest_label", {
        p_user: user.id,
        p_hash: targetHash,
        p_country: countryOf(target),
        p_label: String(body.name ?? ""),
      });

    case "vote_name": {
      const nameId = Number(body.name_id);
      if (!Number.isSafeInteger(nameId) || nameId <= 0) return json({ error: "bad_request" }, 400);
      return rpc("api_vote_name", {
        p_user: user.id,
        p_name_id: nameId,
        p_vote: String(body.vote ?? ""),
      });
    }

    case "choose_best": {
      const nameId = Number(body.name_id);
      if (!target) return json({ error: "invalid_number" }, 400);
      if (!Number.isSafeInteger(nameId) || nameId <= 0) return json({ error: "bad_request" }, 400);
      return rpc("api_choose_best", {
        p_user: user.id,
        p_hash: targetHash,
        p_country: countryOf(target),
        p_name_id: nameId,
      });
    }

    default:
      return json({ error: "unknown_action" }, 400);
  }
});
