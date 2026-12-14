-- 011: one phone per account, diagnostic logs, unconfirmed name for caller ID, Google linking.

insert into public.app_settings (key, value, description) values
  ('max_devices',     '1',  'Phones per account that can use caller ID (the newest wins)'),
  ('logs_per_day',    '3',  'Diagnostic logs a user can send per day'),
  ('errors_per_day',  '20', 'Automatic error reports kept per user per day'),
  ('logs_keep_days',  '30', 'Days to keep diagnostic logs and error reports')
on conflict (key) do nothing;

-- ---------- One phone per account (setting) ----------
create or replace function public.api_device_token(p_user uuid, p_token_hash text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_max int := greatest(1, private.setting_int('max_devices'));
begin
  insert into public.device_tokens (token_hash, user_id) values (p_token_hash, p_user);
  -- Keep only the newest N phones; older ones stop showing caller ID.
  delete from public.device_tokens
   where token_hash in (select token_hash from public.device_tokens
                         where user_id = p_user order by created_at desc offset v_max);
  return jsonb_build_object('ok', true);
end $$;

-- ---------- Caller ID: also the most-voted unconfirmed name ----------
create or replace function public.api_cid_lookup(p_token_hash text, p_hash text, p_country text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid;
  v_res  jsonb;
  v_top  text;
begin
  update public.device_tokens set last_used = now()
   where token_hash = p_token_hash returning user_id into v_user;
  if v_user is null then return jsonb_build_object('error', 'not_signed_in'); end if;
  v_res := public.api_lookup(v_user, p_hash, p_country, false);

  if v_res->>'best_name' is null then
    select n.name into v_top
      from public.names n
      join public.phone_numbers pn on pn.id = n.number_id and pn.number_hash = p_hash
     where n.status <> 'hidden'
     order by (select count(*) from public.name_votes v where v.name_id = n.id and v.vote = 1) desc,
              n.created_at
     limit 1;
  end if;

  return jsonb_build_object(
    'best_name',   v_res->>'best_name',
    'top_name',    v_top,
    'confidence',  v_res->>'confidence',
    'spam_score',  coalesce((v_res->>'spam_score')::int, 0),
    'spam_reason', v_res->>'spam_reason',
    'spam_reports', coalesce((v_res->>'spam_reports')::int, 0),
    'blocked',     coalesce((v_res->>'blocked')::boolean, false),
    'removed',     coalesce((v_res->>'removed')::boolean, false));
end $$;

-- ---------- Diagnostic logs and automatic error reports ----------
create table if not exists public.app_logs (
  id         bigint generated always as identity primary key,
  user_id    uuid references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  app        text,
  device     jsonb,
  note       text,
  log        text
);
create index if not exists app_logs_user_day on public.app_logs(user_id, created_at);

create table if not exists public.app_errors (
  id         bigint generated always as identity primary key,
  user_id    uuid references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  app        text,
  device     jsonb,
  message    text,
  stack      text
);
create index if not exists app_errors_user_day on public.app_errors(user_id, created_at);

alter table public.app_logs   enable row level security;
alter table public.app_errors enable row level security;
revoke all on public.app_logs, public.app_errors from anon, authenticated;
grant all on public.app_logs, public.app_errors to service_role;

create or replace function private.purge_logs()
returns void language sql set search_path = '' as $$
  delete from public.app_logs
   where id in (select id from public.app_logs
                 where created_at < now() - make_interval(days => private.setting_int('logs_keep_days')) limit 500);
  delete from public.app_errors
   where id in (select id from public.app_errors
                 where created_at < now() - make_interval(days => private.setting_int('logs_keep_days')) limit 500);
$$;

create or replace function public.api_send_log(p_user uuid, p_app text, p_device jsonb, p_note text, p_log text)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if (select count(*) from public.app_logs
       where user_id = p_user and created_at > now() - interval '24 hours')
     >= private.setting_int('logs_per_day') then
    return jsonb_build_object('error', 'logs_limit');
  end if;
  perform private.purge_logs();
  insert into public.app_logs (user_id, app, device, note, log)
  values (p_user, left(p_app, 60), p_device, left(p_note, 300), left(p_log, 80000));
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.api_report_error(p_user uuid, p_app text, p_device jsonb, p_message text, p_stack text)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if (select count(*) from public.app_errors
       where user_id = p_user and created_at > now() - interval '24 hours')
     >= private.setting_int('errors_per_day') then
    return jsonb_build_object('ok', true, 'dropped', true); -- quietly ignore the rest of today
  end if;
  perform private.purge_logs();
  insert into public.app_errors (user_id, app, device, message, stack)
  values (p_user, left(p_app, 60), p_device, left(p_message, 1000), left(p_stack, 4000));
  return jsonb_build_object('ok', true);
end $$;

-- ---------- Google linking helper: who owns this email? ----------
create or replace function public.api_email_owner(p_email text)
returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce((
    select jsonb_build_object(
             'user_id', u.id,
             'has_phone', coalesce(u.phone, '') <> '',
             'has_profile', exists (select 1 from public.profiles p where p.user_id = u.id))
      from auth.users u where lower(u.email) = lower(p_email) limit 1), '{}'::jsonb)
$$;

-- An account with no phone and no profile (Google sign-up that stopped half way).
create or replace function public.api_is_empty_account(p_user uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce((select coalesce(u.phone, '') = '' from auth.users u where u.id = p_user), false)
     and not exists (select 1 from public.profiles p where p.user_id = p_user)
$$;

revoke execute on function public.api_send_log(uuid, text, jsonb, text, text)     from public, anon, authenticated;
revoke execute on function public.api_report_error(uuid, text, jsonb, text, text) from public, anon, authenticated;
revoke execute on function public.api_email_owner(text)                           from public, anon, authenticated;
revoke execute on function public.api_is_empty_account(uuid)                      from public, anon, authenticated;
revoke execute on function private.purge_logs()                                   from public, anon, authenticated;
grant  execute on function public.api_send_log(uuid, text, jsonb, text, text)     to service_role;
grant  execute on function public.api_report_error(uuid, text, jsonb, text, text) to service_role;
grant  execute on function public.api_email_owner(text)                           to service_role;
grant  execute on function public.api_is_empty_account(uuid)                      to service_role;
