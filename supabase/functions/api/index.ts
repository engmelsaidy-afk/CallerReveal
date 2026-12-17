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
//   buy_search                           -> spend points for one extra search today
//   who_searched                         -> who looked up my number (Pro free, else points)
//   set_private_search { on }            -> Pro: my searches don't show my name
//   block        { number, reason }      -> block a number (stored on the server, encrypted)
//   unblock      { number }
//   blocks                               -> my block list (numbers decrypted for me only)
//   set_photo    { image, type }         -> base64 jpeg/png/webp, max 512 KB
//   remove_photo
//   report_photo { number }              -> report the photo shown for a number
//   apply_referral { code }              -> enter a friend's invite code late (within N days)
//   ad_reward                            -> points for a rewarded ad watched to the end
//   device_token                         -> long-lived token for the phone's caller ID service
//   revoke_device { device_token }
//   cid_lookup   { device_token, number } -> incoming call lookup, no login session needed
//   cid_vote     { device_token, number, name_id, vote } -> 👍 correct / 👎 wrong after a call
//   discard_empty                        -> delete my account if it has no phone and no profile
//   send_log     { text, note, device }  -> diagnostic log the user chose to send (saved in Storage)
//   report_error { message, stack, device } -> automatic error report
//   family_status / family_join { code } / family_leave / family_remove { member_id }
//
//   WhatsApp sign-in (no login needed, except mode "link"):
//   wa_start { number, mode, nonce }     -> code to send from WhatsApp + the app's WhatsApp number
//   wa_take  { id, nonce, number }       -> pending / expired / verified (+ one-time password to sign in)
//   app_info                             -> theme and other values the app shows before sign-in
//
//   offline_list { since? }              -> spam numbers and business names for the phone (short hashes), changes after since
//   cid_sync     { device_token, events } -> calls and 👍 / 👎 the phone collected (batch)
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

// ---------- Encryption for stored block lists ----------
// AES-256-GCM, key derived from NUMBER_HASH_KEY with HKDF. Stored as base64(iv || ciphertext).
let aesKey: CryptoKey | null = null;

async function getAesKey(): Promise<CryptoKey | null> {
  if (aesKey) return aesKey;
  const secret = Deno.env.get("NUMBER_HASH_KEY");
  if (!secret || secret.length < 16) return null;
  const base = await crypto.subtle.importKey(
    "raw", new TextEncoder().encode(secret), "HKDF", false, ["deriveKey"],
  );
  aesKey = await crypto.subtle.deriveKey(
    { name: "HKDF", hash: "SHA-256", salt: new TextEncoder().encode("callerreveal"),
      info: new TextEncoder().encode("blocks-v1") },
    base, { name: "AES-GCM", length: 256 }, false, ["encrypt", "decrypt"],
  );
  return aesKey;
}

const b64 = (u: Uint8Array) => btoa(String.fromCharCode(...u));
const unb64 = (s: string) => Uint8Array.from(atob(s), (c) => c.charCodeAt(0));

async function encryptNumber(e164: string): Promise<string | null> {
  const key = await getAesKey();
  if (!key) return null;
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const ct = new Uint8Array(await crypto.subtle.encrypt(
    { name: "AES-GCM", iv }, key, new TextEncoder().encode(e164)));
  const out = new Uint8Array(iv.length + ct.length);
  out.set(iv); out.set(ct, iv.length);
  return b64(out);
}

async function decryptNumber(enc: string): Promise<string | null> {
  try {
    const key = await getAesKey();
    if (!key) return null;
    const raw = unb64(enc);
    const pt = await crypto.subtle.decrypt(
      { name: "AES-GCM", iv: raw.slice(0, 12) }, key, raw.slice(12));
    return new TextDecoder().decode(pt);
  } catch {
    return null;
  }
}

// ---------- Photos (private bucket, shown through short-lived signed links) ----------
const PHOTO_BUCKET = "photos";
const PHOTO_MAX = 512 * 1024;

function imageType(bytes: Uint8Array): string | null {
  if (bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff) return "jpg";
  if (bytes[0] === 0x89 && bytes[1] === 0x50 && bytes[2] === 0x4e && bytes[3] === 0x47) return "png";
  if (String.fromCharCode(...bytes.slice(0, 4)) === "RIFF" &&
      String.fromCharCode(...bytes.slice(8, 12)) === "WEBP") return "webp";
  return null;
}
const mimeOf: Record<string, string> = { jpg: "image/jpeg", png: "image/png", webp: "image/webp" };

async function signedPhoto(path: unknown): Promise<string | null> {
  if (typeof path !== "string" || !path) return null;
  const { data } = await admin.storage.from(PHOTO_BUCKET).createSignedUrl(path, 3600);
  return data?.signedUrl ?? null;
}

// Replace the private storage path with a signed link before the app sees it.
async function withPhoto(res: Response): Promise<Response> {
  const data = await res.clone().json().catch(() => null);
  if (!data || typeof data !== "object" || !("photo_path" in data)) return res;
  const { photo_path, ...rest } = data as Record<string, unknown>;
  return json({ ...rest, photo_url: await signedPhoto(photo_path) }, res.status);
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

async function sha256Hex(text: string): Promise<string> {
  const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return Array.from(new Uint8Array(d), (b) => b.toString(16).padStart(2, "0")).join("");
}

// Same on the phone: sha256("cr-offline-v1:+E164"), first 16 hex characters.
async function offlineHash(e164: string): Promise<string> {
  return (await sha256Hex("cr-offline-v1:" + e164)).slice(0, 16);
}

// A number with spam or a business name goes into the phone's offline file (58),
// by a short hash the phone can compute. The file itself only carries business names.
async function markOffline(res: Response, hash: string, e164: string): Promise<Response> {
  if (res.status !== 200) return res;
  try {
    const d = await res.clone().json();
    if (Number(d?.spam_score ?? 0) > 0 || d?.confidence === "verified") {
      await admin.rpc("api_set_offline_hash", { p_hash: hash, p_offline: await offlineHash(e164) });
    }
  } catch { /* the reply is still sent */ }
  return res;
}

// Calls and 👍 / 👎 the phone collected, sent in one batch (57).
// events: [{ kind: "call" | "vote", number, at, name_id?, vote? }]
async function cidSync(body: Record<string, unknown>): Promise<Response> {
  const token = String(body.device_token ?? "");
  if (!/^[0-9a-f]{64}$/.test(token)) return json({ error: "not_signed_in" }, 401);
  if (!Array.isArray(body.events)) return json({ error: "bad_request" }, 400);
  const events: Record<string, unknown>[] = [];
  for (const raw of (body.events as unknown[]).slice(0, 300)) {
    if (!raw || typeof raw !== "object") continue;
    const e = raw as Record<string, unknown>;
    const kind = String(e.kind ?? "");
    if (kind !== "call" && kind !== "vote") continue;
    const target = toE164(e.number);
    if (!target) continue;
    const hash = await hashNumber(target);
    if (!hash) return json({ error: "server_error" }, 500);
    const at = typeof e.at === "string" && !isNaN(Date.parse(e.at)) ? e.at : new Date().toISOString();
    if (kind === "call") {
      events.push({ kind, hash, at });
    } else {
      const nameId = Number(e.name_id);
      const vote = String(e.vote ?? "");
      if (!Number.isSafeInteger(nameId) || nameId <= 0) continue;
      if (vote !== "correct" && vote !== "wrong") continue;
      events.push({ kind, hash, at, name_id: nameId, vote });
    }
  }
  return rpc("api_cid_sync", { p_token_hash: await sha256Hex(token), p_events: events });
}

// Incoming call lookup from the Android call screening service (device token, no session).
async function cidLookup(body: Record<string, unknown>): Promise<Response> {
  const token = String(body.device_token ?? "");
  if (!/^[0-9a-f]{64}$/.test(token)) return json({ error: "not_signed_in" }, 401);
  const target = toE164(body.number);
  if (!target) return json({ error: "invalid_number" }, 400);
  const hash = await hashNumber(target);
  if (!hash) return json({ error: "server_error" }, 500);
  return markOffline(await rpc("api_cid_lookup", {
    p_token_hash: await sha256Hex(token),
    p_hash: hash,
    p_country: countryOf(target),
  }), hash, target);
}

// 👍 / 👎 on the name shown during a call, from the card after the call.
async function cidVote(body: Record<string, unknown>): Promise<Response> {
  const token = String(body.device_token ?? "");
  if (!/^[0-9a-f]{64}$/.test(token)) return json({ error: "not_signed_in" }, 401);
  const target = toE164(body.number);
  if (!target) return json({ error: "invalid_number" }, 400);
  const nameId = Number(body.name_id);
  if (!Number.isSafeInteger(nameId) || nameId <= 0) return json({ error: "bad_request" }, 400);
  const vote = String(body.vote ?? "");
  if (vote !== "correct" && vote !== "wrong") return json({ error: "bad_request" }, 400);
  const hash = await hashNumber(target);
  if (!hash) return json({ error: "server_error" }, 500);
  return rpc("api_cid_vote", {
    p_token_hash: await sha256Hex(token),
    p_hash: hash,
    p_name_id: nameId,
    p_vote: vote,
  });
}

// ---------- Diagnostic logs: text files in a private bucket, opened through a signed link ----------
const LOG_BUCKET = "app-logs";
const LOG_DAYS = 30;

async function saveLog(userId: string, text: string): Promise<{ path: string; url: string } | null> {
  const day = new Date().toISOString().slice(0, 10);
  const path = `${day}/${userId}-${Date.now()}.txt`;
  const { error } = await admin.storage.from(LOG_BUCKET)
    .upload(path, new TextEncoder().encode(text), { contentType: "text/plain; charset=utf-8", upsert: false });
  if (error) {
    console.error("log upload", error.message);
    return null;
  }
  const { data } = await admin.storage.from(LOG_BUCKET).createSignedUrl(path, LOG_DAYS * 86400);
  return { path, url: data?.signedUrl ?? "" };
}

// Delete the day folders older than LOG_DAYS (the rows go in the daily clean-up).
async function purgeOldLogs() {
  try {
    const { data: days } = await admin.storage.from(LOG_BUCKET).list("", { limit: 100 });
    const cutoff = new Date(Date.now() - (LOG_DAYS + 1) * 86400_000).toISOString().slice(0, 10);
    for (const d of days ?? []) {
      if (!/^\d{4}-\d{2}-\d{2}$/.test(d.name) || d.name >= cutoff) continue;
      const { data: files } = await admin.storage.from(LOG_BUCKET).list(d.name, { limit: 1000 });
      if (files?.length) {
        await admin.storage.from(LOG_BUCKET).remove(files.map((f) => `${d.name}/${f.name}`));
      }
    }
  } catch (e) {
    console.error("purge logs", String(e));
  }
}

const randomHex = (n: number) =>
  Array.from(crypto.getRandomValues(new Uint8Array(n)), (b) => b.toString(16).padStart(2, "0")).join("");

// Signed-in user from the Authorization header, or null.
async function userFrom(req: Request) {
  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  if (!token) return null;
  const { data, error } = await admin.auth.getUser(token);
  return error ? null : data?.user ?? null;
}

// ---------- WhatsApp sign-in ("reverse verification") ----------
async function waStart(req: Request, body: Record<string, unknown>): Promise<Response> {
  const e164 = toE164(body.number);
  if (!e164) return json({ error: "invalid_number" }, 400);
  const mode = String(body.mode ?? "");
  if (!["signup", "login", "link"].includes(mode)) return json({ error: "bad_request" }, 400);
  const nonce = String(body.nonce ?? "");
  if (!/^[0-9a-f]{32,128}$/.test(nonce)) return json({ error: "bad_request" }, 400);

  let linkUser: string | null = null;
  if (mode === "link") {
    const user = await userFrom(req);
    if (!user) return json({ error: "not_signed_in" }, 401);
    linkUser = user.id;
  }
  const { data: existing } = await admin.rpc("api_user_by_phone", { p_phone: e164 });
  if (mode === "login" && !existing) return json({ error: "no_account" }, 400);
  if (mode === "link" && existing && existing !== linkUser) return json({ error: "phone_in_use" }, 400);

  const hash = await hashNumber(e164);
  if (!hash) return json({ error: "server_error" }, 500);
  const res = await rpc("api_wa_start", {
    p_phone_hash: hash,
    p_nonce_hash: await sha256Hex(nonce),
    p_mode: mode,
    p_link_user: linkUser,
  });
  if (res.status !== 200) return res;
  const d = await res.json();
  return json({ ...d, message: `CallerReveal: ${d.code}`, existing: !!existing });
}

async function waTake(req: Request, body: Record<string, unknown>): Promise<Response> {
  const e164 = toE164(body.number);
  const id = String(body.id ?? "");
  const nonce = String(body.nonce ?? "");
  if (!e164 || !/^[0-9a-f-]{36}$/.test(id) || !/^[0-9a-f]{32,128}$/.test(nonce)) {
    return json({ error: "bad_request" }, 400);
  }
  const { data: v, error } = await admin.rpc("api_wa_take", { p_id: id, p_nonce_hash: await sha256Hex(nonce) });
  if (error || !v) return json({ error: "server_error" }, 500);
  if (v.error) return json(v, 400);
  if (v.status !== "verified") return json({ status: v.status });
  if (v.phone_hash !== await hashNumber(e164)) return json({ error: "bad_request" }, 400);

  if (v.mode === "link") {
    const user = await userFrom(req);
    if (!user || user.id !== v.link_user) return json({ error: "not_signed_in" }, 401);
    const { error: e } = await admin.auth.admin.updateUserById(user.id, { phone: e164, phone_confirm: true });
    if (e) {
      console.error("wa link", e.message);
      return json({ error: /already|exists|registered/i.test(e.message) ? "phone_in_use" : "server_error" }, 400);
    }
    return json({ status: "verified", linked: true });
  }

  // Sign up or sign in: find (or create) the account, give the app a one-time password.
  let { data: uid } = await admin.rpc("api_user_by_phone", { p_phone: e164 });
  const created = !uid;
  if (!uid) {
    const { data: c, error: e } = await admin.auth.admin.createUser({ phone: e164, phone_confirm: true });
    if (e || !c?.user) {
      console.error("wa create", e?.message);
      return json({ error: "server_error" }, 500);
    }
    uid = c.user.id;
  }
  const password = randomHex(24);
  const { error: pe } = await admin.auth.admin.updateUserById(uid, { password });
  if (pe) {
    console.error("wa password", pe.message);
    return json({ error: "server_error" }, 500);
  }
  return json({ status: "verified", phone: e164, password, created });
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);

  // WhatsApp sign-in works before the user has an account.
  if (req.headers.get("x-wa-auth") === "1") {
    let b: Record<string, unknown>;
    try {
      b = await req.json();
    } catch {
      return json({ error: "bad_request" }, 400);
    }
    if (b.action === "wa_start") return waStart(req, b);
    if (b.action === "wa_take") return waTake(req, b);
    if (b.action === "app_info") return rpc("api_app_info", {});
    return json({ error: "bad_request" }, 400);
  }

  // Caller ID service and sign-out cleanup use the device token instead of a login.
  if (req.headers.get("x-device-token-call") === "1") {
    let b: Record<string, unknown>;
    try {
      b = await req.json();
    } catch {
      return json({ error: "bad_request" }, 400);
    }
    if (b.action === "cid_lookup") return cidLookup(b);
    if (b.action === "cid_vote") return cidVote(b);
    if (b.action === "cid_sync") return cidSync(b);
    if (b.action === "revoke_device" && /^[0-9a-f]{64}$/.test(String(b.device_token ?? ""))) {
      return rpc("api_revoke_device", { p_token_hash: await sha256Hex(String(b.device_token)) });
    }
    return json({ error: "bad_request" }, 400);
  }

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
    case "me": {
      const res = await withPhoto(await rpc("api_me", {
        p_user: user.id,
        p_own_hash: ownHash,
        p_country: own ? countryOf(own) : null,
      }));
      if (res.status !== 200) return res;
      const { data: ads } = await admin.rpc("api_ads_left", { p_user: user.id });
      const { data: info } = await admin.rpc("api_app_info");
      return json({ ...(await res.json()), ...(ads ?? {}), ...(info ?? {}) });
    }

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
      return markOffline(await withPhoto(await rpc("api_lookup", {
        p_user: user.id,
        p_hash: targetHash,
        p_country: countryOf(target),
        p_manual: action === "search",
      })), targetHash!, target);

    case "report": {
      if (!target) return json({ error: "invalid_number" }, 400);
      const res = await withPhoto(await rpc("api_report", {
        p_user: user.id,
        p_hash: targetHash,
        p_country: countryOf(target),
        p_reason: String(body.reason ?? ""),
        p_note: body.note ? String(body.note) : null,
      }));
      // A number reported as spam goes into the offline list (by a short hash the phone can compute).
      if (res.status === 200 && String(body.reason ?? "") !== "safe") {
        await admin.rpc("api_set_offline_hash", { p_hash: targetHash, p_offline: await offlineHash(target) });
      }
      return res;
    }

    case "offline_list": {
      // since: the "now" of the last download; the reply has only the changes after it.
      const since = typeof body.since === "string" && !isNaN(Date.parse(body.since)) ? body.since : null;
      return rpc("api_offline_list", since ? { p_since: since } : {});
    }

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

    case "buy_search":
      return rpc("api_buy_search", { p_user: user.id });

    case "who_searched":
      if (!own) return json({ error: "no_verified_phone" }, 400);
      return rpc("api_who_searched", { p_user: user.id, p_own_hash: ownHash });

    case "set_private_search":
      return rpc("api_set_private_search", { p_user: user.id, p_on: body.on === true });

    case "block": {
      if (!target) return json({ error: "invalid_number" }, 400);
      if (target === own) return json({ error: "own_number" }, 400);
      const enc = await encryptNumber(target);
      if (!enc) return json({ error: "server_error" }, 500);
      return withPhoto(await rpc("api_block", {
        p_user: user.id,
        p_hash: targetHash,
        p_country: countryOf(target),
        p_number_enc: enc,
        p_reason: String(body.reason ?? "other"),
      }));
    }

    case "unblock":
      if (!target) return json({ error: "invalid_number" }, 400);
      return withPhoto(await rpc("api_unblock", { p_user: user.id, p_hash: targetHash }));

    case "blocks": {
      const { data, error } = await admin.rpc("api_blocks", { p_user: user.id });
      if (error) return json({ error: "server_error" }, 500);
      const list = (data?.blocks ?? []) as Record<string, unknown>[];
      const blocks = await Promise.all(list.map(async (b) => {
        const { number_enc, ...rest } = b;
        return { ...rest, number: await decryptNumber(String(number_enc)) };
      }));
      return json({ blocks: blocks.filter((b) => b.number) });
    }

    case "set_photo": {
      let bytes: Uint8Array;
      try {
        bytes = unb64(String(body.image ?? ""));
      } catch {
        return json({ error: "bad_image" }, 400);
      }
      if (bytes.length === 0) return json({ error: "bad_image" }, 400);
      if (bytes.length > PHOTO_MAX) return json({ error: "image_too_big" }, 400);
      const ext = imageType(bytes);
      if (!ext) return json({ error: "bad_image" }, 400);

      // Remove the old photos, then save the new one under a fresh name.
      const folder = user.id;
      const { data: old } = await admin.storage.from(PHOTO_BUCKET).list(folder);
      if (old?.length) {
        await admin.storage.from(PHOTO_BUCKET).remove(old.map((f) => `${folder}/${f.name}`));
      }
      const path = `${folder}/${Date.now()}.${ext}`;
      const { error: upErr } = await admin.storage.from(PHOTO_BUCKET)
        .upload(path, bytes, { contentType: mimeOf[ext], upsert: false });
      if (upErr) {
        console.error("upload", upErr.message);
        return json({ error: "server_error" }, 500);
      }
      const res = await rpc("api_set_photo", { p_user: user.id, p_path: path });
      if (res.status !== 200) return res;
      return json({ ok: true, photo_url: await signedPhoto(path) });
    }

    case "remove_photo": {
      const folder = user.id;
      const { data: old } = await admin.storage.from(PHOTO_BUCKET).list(folder);
      if (old?.length) {
        await admin.storage.from(PHOTO_BUCKET).remove(old.map((f) => `${folder}/${f.name}`));
      }
      return rpc("api_set_photo", { p_user: user.id, p_path: null });
    }

    case "report_photo":
      if (!target) return json({ error: "invalid_number" }, 400);
      return rpc("api_report_photo", { p_user: user.id, p_hash: targetHash });

    case "apply_referral":
      return rpc("api_apply_referral", {
        p_user: user.id,
        p_code: String(body.code ?? "").slice(0, 20),
      });

    case "ad_reward":
      return rpc("api_ad_reward", { p_user: user.id });

    case "device_token": {
      const raw = crypto.getRandomValues(new Uint8Array(32));
      const token = Array.from(raw, (b) => b.toString(16).padStart(2, "0")).join("");
      const res = await rpc("api_device_token", { p_user: user.id, p_token_hash: await sha256Hex(token) });
      if (res.status !== 200) return res;
      return json({ ok: true, device_token: token });
    }

    case "discard_empty": {
      const { data: empty } = await admin.rpc("api_is_empty_account", { p_user: user.id });
      if (empty !== true) return json({ ok: true, deleted: false });
      const { error } = await admin.auth.admin.deleteUser(user.id);
      if (error) {
        console.error("discard_empty", error.message);
        return json({ error: "server_error" }, 500);
      }
      return json({ ok: true, deleted: true });
    }

    case "send_log": {
      const { data: allowed } = await admin.rpc("api_can_send_log", { p_user: user.id });
      if (allowed !== true) return json({ error: "logs_limit" }, 400);
      const saved = await saveLog(user.id, String(body.text ?? "").slice(0, 80000));
      if (!saved) return json({ error: "server_error" }, 500);
      const res = await rpc("api_send_log", {
        p_user: user.id,
        p_app: String((body.device as Record<string, unknown>)?.app ?? ""),
        p_device: body.device ?? {},
        p_note: String(body.note ?? "").slice(0, 300),
        p_log_path: saved.path,
        p_log_url: saved.url,
      });
      await purgeOldLogs();
      return res;
    }

    case "report_error":
      return rpc("api_report_error", {
        p_user: user.id,
        p_app: String((body.device as Record<string, unknown>)?.app ?? ""),
        p_device: body.device ?? {},
        p_message: String(body.message ?? "").slice(0, 1000),
        p_stack: String(body.stack ?? "").slice(0, 4000),
      });

    case "view":
      if (!target) return json({ error: "invalid_number" }, 400);
      return markOffline(await withPhoto(await rpc("api_view", {
        p_user: user.id,
        p_hash: targetHash,
        p_country: countryOf(target),
      })), targetHash!, target);

    case "scramble":
      // Old builds call this after WhatsApp sign-in. Changing the password signs the
      // user out (Supabase ends all sessions), so it does nothing now. The one-time
      // password is 48 random hex characters, replaced at every WhatsApp sign-in.
      return json({ ok: true });

    case "family_status":
      return rpc("api_family_status", { p_user: user.id });

    case "family_join":
      return rpc("api_family_join", { p_user: user.id, p_code: String(body.code ?? "").slice(0, 20) });

    case "family_leave":
      return rpc("api_family_leave", { p_user: user.id });

    case "family_remove": {
      const member = String(body.member_id ?? "");
      if (!/^[0-9a-f-]{36}$/.test(member)) return json({ error: "bad_request" }, 400);
      return rpc("api_family_remove", { p_owner: user.id, p_member: member });
    }

    default:
      return json({ error: "unknown_action" }, 400);
  }
});
