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

  switch (action) {
    case "me":
      return rpc("api_me", { p_user: user.id });

    case "set_profile": {
      // The number comes from the verified login, never from the request.
      const own = toE164(user.phone ? "+" + user.phone.replace(/^\+/, "") : "");
      if (!own) return json({ error: "no_verified_phone" }, 400);
      return rpc("api_set_profile", {
        p_user: user.id,
        p_e164: own,
        p_name: String(body.name ?? ""),
      });
    }

    case "search":
    case "lookup": {
      const number = toE164(body.number);
      if (!number) return json({ error: "invalid_number" }, 400);
      return rpc("api_lookup", {
        p_user: user.id,
        p_e164: number,
        p_manual: action === "search",
      });
    }

    case "report": {
      const number = toE164(body.number);
      if (!number) return json({ error: "invalid_number" }, 400);
      return rpc("api_report", {
        p_user: user.id,
        p_e164: number,
        p_reason: String(body.reason ?? ""),
        p_note: body.note ? String(body.note) : null,
      });
    }

    case "label": {
      const number = toE164(body.number);
      if (!number) return json({ error: "invalid_number" }, 400);
      return rpc("api_suggest_label", {
        p_user: user.id,
        p_e164: number,
        p_label: String(body.name ?? ""),
      });
    }

    default:
      return json({ error: "unknown_action" }, 400);
  }
});
