-- 009: report state, caller ID on the phone, OTP daily limit, rewarded ads.

-- ---------- New settings (editable) ----------
insert into public.app_settings (key, value, description) values
  ('otp_daily_limit', '3', 'Login codes a phone number can request per day'),
  ('points_per_ad',   '1', 'Points for watching one rewarded ad to the end'),
  ('ads_daily_limit', '5', 'Rewarded ads that give points per user per day')
on conflict (key) do nothing;

-- ---------- Number summary: my own report, counts that match the score ----------
create or replace function private.number_summary(p_id bigint, p_user uuid)
returns jsonb language sql stable set search_path = '' as $$
  select jsonb_build_object(
    'best_name',   pn.best_name,
    'confidence',  pn.confidence,
    'spam_score',  pn.spam_score,
    'spam_reason', pn.spam_reason,
    'is_mine',     pn.owner_user_id = p_user,
    'names',       private.names_list(pn.id, p_user),
    -- Same window as the score, so "score" and "number of reports" always agree.
    'spam_reports', (select count(*) from public.spam_reports r
                      where r.number_id = pn.id and r.reason <> 'safe'
                        and r.created_at > now() - make_interval(days => private.setting_int('spam_report_days'))),
    'my_report',   (select r.reason from public.spam_reports r
                     where r.number_id = pn.id and r.reporter_id = p_user),
    'avg_calls_per_day', (select round(coalesce(sum(lookups), 0) / 30.0, 1)
                            from public.daily_stats d
                           where d.number_id = pn.id and d.day > current_date - 30),
    'photo_path',  (select p.photo_path from public.profiles p
                     where p.user_id = pn.owner_user_id and p.photo_status = 'visible'),
    'owner_is_pro', pn.owner_user_id is not null
                    and private.has_feature(pn.owner_user_id, 'pro_badge'),
    'blocked',     exists (select 1 from public.blocks b where b.user_id = p_user and b.number_id = pn.id),
    'has_data',    pn.best_name is not null
                   or exists (select 1 from public.names n where n.number_id = pn.id and n.status <> 'hidden')
                   or exists (select 1 from public.spam_reports r where r.number_id = pn.id)
                   or exists (select 1 from public.daily_stats d where d.number_id = pn.id))
  from public.phone_numbers pn where pn.id = p_id
$$;

-- ---------- Report / block / unblock now return the whole updated number ----------
create or replace function public.api_report(p_user uuid, p_hash text, p_country text, p_reason text, p_note text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_id bigint;
begin
  if p_reason not in ('sales','fraud','harassment','robocall','other','safe') then
    return jsonb_build_object('error', 'invalid_reason');
  end if;
  v_id := private.ensure_number(p_hash, p_country);
  if (select owner_user_id from public.phone_numbers where id = v_id) = p_user then
    return jsonb_build_object('error', 'own_number');
  end if;
  -- One report per person per number.
  if exists (select 1 from public.spam_reports where number_id = v_id and reporter_id = p_user) then
    return jsonb_build_object('error', 'already_reported');
  end if;

  insert into public.spam_reports (number_id, reporter_id, reason, note)
  values (v_id, p_user, p_reason, left(p_note, 200));
  perform private.recalc_spam(v_id);
  return jsonb_build_object('ok', true) || private.number_summary(v_id, p_user);
end $$;

create or replace function public.api_block(p_user uuid, p_hash text, p_country text,
                                            p_number_enc text, p_reason text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_id bigint;
begin
  if p_reason not in ('sales','fraud','harassment','robocall','other') then
    return jsonb_build_object('error', 'invalid_reason');
  end if;
  v_id := private.ensure_number(p_hash, p_country);
  if (select owner_user_id from public.phone_numbers where id = v_id) = p_user then
    return jsonb_build_object('error', 'own_number');
  end if;

  insert into public.blocks (user_id, number_id, number_enc, reason)
  values (p_user, v_id, p_number_enc, p_reason)
  on conflict (user_id, number_id) do update set reason = excluded.reason, number_enc = excluded.number_enc;

  -- Blocking counts as a spam report (only if I haven't reported it already).
  insert into public.spam_reports (number_id, reporter_id, reason)
  values (v_id, p_user, p_reason)
  on conflict (number_id, reporter_id) do nothing;
  perform private.recalc_spam(v_id);

  return jsonb_build_object('ok', true) || private.number_summary(v_id, p_user);
end $$;

create or replace function public.api_unblock(p_user uuid, p_hash text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_id bigint;
begin
  select id into v_id from public.phone_numbers where number_hash = p_hash;
  delete from public.blocks where user_id = p_user and number_id = v_id;
  if v_id is null then return jsonb_build_object('ok', true); end if;
  return jsonb_build_object('ok', true) || private.number_summary(v_id, p_user);
end $$;

-- ---------- Caller ID on the phone: a long-lived device token ----------
-- The Android call screening service can't use the app's login session safely,
-- so each phone gets its own token. Only its SHA-256 is stored.
create table if not exists public.device_tokens (
  token_hash text primary key check (token_hash ~ '^[0-9a-f]{64}$'),
  user_id    uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  last_used  timestamptz
);
create index if not exists device_tokens_user on public.device_tokens(user_id);
alter table public.device_tokens enable row level security;
revoke all on public.device_tokens from anon, authenticated;
grant all on public.device_tokens to service_role;

create or replace function public.api_device_token(p_user uuid, p_token_hash text)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  -- Keep at most 3 phones per account.
  delete from public.device_tokens
   where token_hash in (select token_hash from public.device_tokens
                         where user_id = p_user order by created_at desc offset 2);
  insert into public.device_tokens (token_hash, user_id) values (p_token_hash, p_user);
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.api_revoke_device(p_token_hash text)
returns jsonb language sql security definer set search_path = '' as $$
  delete from public.device_tokens where token_hash = p_token_hash;
  select jsonb_build_object('ok', true);
$$;

-- Incoming call: who is it? Counts the call, no search limit.
create or replace function public.api_cid_lookup(p_token_hash text, p_hash text, p_country text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid;
  v_res  jsonb;
begin
  update public.device_tokens set last_used = now()
   where token_hash = p_token_hash returning user_id into v_user;
  if v_user is null then return jsonb_build_object('error', 'not_signed_in'); end if;
  v_res := public.api_lookup(v_user, p_hash, p_country, false);
  return jsonb_build_object(
    'best_name',   v_res->>'best_name',
    'confidence',  v_res->>'confidence',
    'spam_score',  coalesce((v_res->>'spam_score')::int, 0),
    'spam_reason', v_res->>'spam_reason',
    'spam_reports', coalesce((v_res->>'spam_reports')::int, 0),
    'blocked',     coalesce((v_res->>'blocked')::boolean, false),
    'removed',     coalesce((v_res->>'removed')::boolean, false));
end $$;

-- ---------- Rewarded ads ----------
create table if not exists public.ad_views (
  user_id uuid not null references auth.users(id) on delete cascade,
  day     date not null default current_date,
  views   int  not null default 0,
  primary key (user_id, day)
);
alter table public.ad_views enable row level security;
revoke all on public.ad_views from anon, authenticated;
grant all on public.ad_views to service_role;

create or replace function public.api_ad_reward(p_user uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_views int;
  v_limit int := private.setting_int('ads_daily_limit');
  v_pts   int := private.setting_int('points_per_ad');
begin
  insert into public.ad_views (user_id, day, views) values (p_user, current_date, 1)
  on conflict (user_id, day) do update set views = public.ad_views.views + 1
  returning views into v_views;
  if v_views > v_limit then
    update public.ad_views set views = views - 1 where user_id = p_user and day = current_date;
    return jsonb_build_object('error', 'ads_limit', 'limit', v_limit);
  end if;
  update public.profiles set points = points + v_pts where user_id = p_user;
  insert into public.points_ledger (user_id, delta, reason) values (p_user, v_pts, 'ad');
  return jsonb_build_object('ok', true, 'earned', v_pts,
           'points', (select points from public.profiles where user_id = p_user),
           'ads_left', v_limit - v_views);
end $$;

-- How many rewarded ads still give points today (the app shows it on the button).
create or replace function public.api_ads_left(p_user uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'ads_left', greatest(0, private.setting_int('ads_daily_limit')
                     - coalesce((select views from public.ad_views
                                  where user_id = p_user and day = current_date), 0)),
    'points_per_ad', private.setting_int('points_per_ad'))
$$;

-- ---------- Login codes: max N per phone number per day ----------
-- Supabase calls this "Send SMS hook" before sending every code.
create table if not exists private.otp_requests (
  phone      text not null,
  created_at timestamptz not null default now()
);
create index if not exists otp_requests_phone on private.otp_requests(phone, created_at);

create or replace function public.hook_send_sms(event jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_phone text := coalesce(event->'user'->>'phone', '');
  v_count int;
  v_limit int := private.setting_int('otp_daily_limit');
begin
  delete from private.otp_requests where created_at < now() - interval '2 days';
  select count(*) into v_count from private.otp_requests
   where phone = v_phone and created_at > now() - interval '24 hours';
  if v_count >= v_limit then
    return jsonb_build_object('error', jsonb_build_object(
      'http_code', 429, 'message', 'otp_daily_limit'));
  end if;
  insert into private.otp_requests (phone) values (v_phone);
  -- Sending: not wired to an SMS/WhatsApp sender yet (test numbers don't need one).
  return '{}'::jsonb;
end $$;

grant execute on function public.hook_send_sms(jsonb) to supabase_auth_admin;
revoke execute on function public.hook_send_sms(jsonb) from public, anon, authenticated;

-- ---------- Only the Edge Function (service_role) may call the API ----------
revoke execute on function public.api_device_token(uuid, text)        from public, anon, authenticated;
revoke execute on function public.api_revoke_device(text)             from public, anon, authenticated;
revoke execute on function public.api_cid_lookup(text, text, text)    from public, anon, authenticated;
revoke execute on function public.api_ad_reward(uuid)                 from public, anon, authenticated;
revoke execute on function public.api_ads_left(uuid)                  from public, anon, authenticated;
grant  execute on function public.api_device_token(uuid, text)        to service_role;
grant  execute on function public.api_revoke_device(text)             to service_role;
grant  execute on function public.api_cid_lookup(text, text, text)    to service_role;
grant  execute on function public.api_ad_reward(uuid)                 to service_role;
grant  execute on function public.api_ads_left(uuid)                  to service_role;
