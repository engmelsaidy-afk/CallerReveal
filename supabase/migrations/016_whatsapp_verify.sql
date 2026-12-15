-- 016: sign up / sign in by WhatsApp ("reverse verification").
-- The app asks for a code, the user sends "CallerReveal: K7P2Q9" from WhatsApp to the app's number,
-- the webhook sees it came from the same phone, and the app signs in. Costs nothing.

insert into public.app_settings (key, value, description) values
  ('wa_number', '+15556584331', 'WhatsApp number users send the code to (test number now, Egyptian line later)'),
  ('wa_code_minutes', '10', 'Minutes a WhatsApp verification code stays valid')
on conflict (key) do nothing;

create table if not exists public.wa_verifications (
  id          uuid primary key default gen_random_uuid(),
  code        text not null unique,
  phone_hash  text not null,
  nonce_hash  text not null,
  mode        text not null check (mode in ('signup', 'login', 'link')),
  link_user   uuid references auth.users(id) on delete cascade,
  status      text not null default 'pending' check (status in ('pending', 'verified', 'used')),
  created_at  timestamptz not null default now(),
  verified_at timestamptz
);
create index if not exists wa_verifications_phone on public.wa_verifications(phone_hash, created_at);
alter table public.wa_verifications enable row level security;
revoke all on public.wa_verifications from anon, authenticated;
grant all on public.wa_verifications to service_role;

-- Start: returns the code to send, or an error (daily limit).
create or replace function public.api_wa_start(p_phone_hash text, p_nonce_hash text, p_mode text, p_link_user uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_code text;
  v_id   uuid;
begin
  delete from public.wa_verifications where id in
    (select id from public.wa_verifications where created_at < now() - interval '2 days' limit 500);
  if (select count(*) from public.wa_verifications
       where phone_hash = p_phone_hash and created_at > now() - interval '24 hours')
     >= private.setting_int('otp_daily_limit') then
    return jsonb_build_object('error', 'otp_daily_limit');
  end if;
  loop
    v_code := private.new_referral_code();
    exit when not exists (select 1 from public.wa_verifications where code = v_code);
  end loop;
  insert into public.wa_verifications (code, phone_hash, nonce_hash, mode, link_user)
  values (v_code, p_phone_hash, p_nonce_hash, p_mode, p_link_user)
  returning id into v_id;
  return jsonb_build_object('id', v_id, 'code', v_code,
           'wa_number', private.setting_text('wa_number'),
           'minutes', private.setting_int('wa_code_minutes'));
end $$;

-- Webhook: a WhatsApp message with a code arrived from this phone.
create or replace function public.api_wa_match(p_code text, p_from_hash text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid;
begin
  update public.wa_verifications
     set status = 'verified', verified_at = now()
   where code = upper(p_code) and status = 'pending' and phone_hash = p_from_hash
     and created_at > now() - make_interval(mins => private.setting_int('wa_code_minutes'))
  returning id into v_id;
  return jsonb_build_object('matched', v_id is not null);
end $$;

-- App asks: is it verified? Only the app that started it (holds the nonce) gets the answer, once.
create or replace function public.api_wa_take(p_id uuid, p_nonce_hash text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v public.wa_verifications;
begin
  select * into v from public.wa_verifications where id = p_id and nonce_hash = p_nonce_hash;
  if not found then return jsonb_build_object('error', 'not_found'); end if;
  if v.status = 'pending' then
    if v.created_at < now() - make_interval(mins => private.setting_int('wa_code_minutes')) then
      return jsonb_build_object('status', 'expired');
    end if;
    return jsonb_build_object('status', 'pending');
  end if;
  if v.status = 'used' then return jsonb_build_object('status', 'used'); end if;
  update public.wa_verifications set status = 'used' where id = p_id;
  return jsonb_build_object('status', 'verified', 'mode', v.mode, 'link_user', v.link_user,
                            'phone_hash', v.phone_hash);
end $$;

-- Find the account that owns a phone (auth.users keeps it without "+").
create or replace function public.api_user_by_phone(p_phone text)
returns uuid language sql stable security definer set search_path = '' as $$
  select id from auth.users where phone = ltrim(p_phone, '+') limit 1
$$;

revoke execute on function public.api_wa_start(text, text, text, uuid) from public, anon, authenticated;
revoke execute on function public.api_wa_match(text, text)             from public, anon, authenticated;
revoke execute on function public.api_wa_take(uuid, text)              from public, anon, authenticated;
revoke execute on function public.api_user_by_phone(text)              from public, anon, authenticated;
grant  execute on function public.api_wa_start(text, text, text, uuid) to service_role;
grant  execute on function public.api_wa_match(text, text)             to service_role;
grant  execute on function public.api_wa_take(uuid, text)              to service_role;
grant  execute on function public.api_user_by_phone(text)              to service_role;
