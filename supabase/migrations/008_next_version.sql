-- Next version: activity, lookup hit rate, photos, blocking, "who searched me",
-- spending points, Pro plans, and entering an invite code after sign-up.
-- Additive only: no table, column or function the current app uses is removed or renamed.

-- ======================================================================
-- Settings and Pro features (editable in Table Editor)
-- ======================================================================
insert into public.app_settings (key, value, description) values
  ('points_per_extra_search',  '1',  'Points a user pays for one search after the free ones run out'),
  ('points_who_searched',      '1',  'Points a user pays to see who searched for their number'),
  ('who_searched_days',        '30', 'How many days of searches "Who searched me" shows (and keeps)'),
  ('photo_hide_reports',       '3',  'Reports that hide a profile photo until the admin reviews it'),
  ('referral_late_days',       '7',  'Days after sign-up a user can still enter a friend''s invite code')
on conflict (key) do nothing;

create or replace function private.setting_int(p_key text)
returns int language sql stable set search_path = '' as $$
  select coalesce(
    (select btrim(value)::int from public.app_settings
      where key = p_key and btrim(value) ~ '^[0-9]{1,6}$'),
    case p_key
      when 'daily_search_limit'      then 10
      when 'bonus_searches_cap'      then 100
      when 'name_confirm_votes'      then 3
      when 'name_hide_votes'         then 3
      when 'owner_confirm_votes'     then 2
      when 'owner_dispute_votes'     then 3
      when 'max_names_per_user'      then 3
      when 'spam_points_per_report'  then 12
      when 'spam_reason_min_reports' then 5
      when 'spam_report_days'        then 90
      when 'points_per_extra_search' then 1
      when 'points_who_searched'     then 1
      when 'who_searched_days'       then 30
      when 'photo_hide_reports'      then 3
      when 'referral_late_days'      then 7
    end)
$$;

create table public.pro_features (
  feature      text primary key,
  enabled      boolean not null default true,
  description  text not null
);
insert into public.pro_features (feature, description) values
  ('unlimited_search', 'Search any number with no daily limit'),
  ('no_ads',           'No ads anywhere in the app'),
  ('who_searched',     'See who searched for your number, free'),
  ('private_search',   'Search without appearing in the other person''s "Who searched me"'),
  ('pro_badge',        'Pro badge next to your name');

-- One row per purchase. store 'manual' lets the owner grant Pro by hand for testing.
create table public.subscriptions (
  id              bigint generated always as identity primary key,
  user_id         uuid not null references auth.users on delete cascade,
  plan            text not null check (plan in ('monthly', 'yearly', 'lifetime')),
  status          text not null default 'active' check (status in ('active', 'cancelled', 'expired')),
  store           text not null default 'google_play' check (store in ('google_play', 'app_store', 'manual')),
  purchase_token  text,
  started_at      timestamptz not null default now(),
  expires_at      timestamptz,              -- null for lifetime
  created_at      timestamptz not null default now()
);
create index on public.subscriptions (user_id);

create or replace function private.pro_plan(p_user uuid)
returns text language sql stable set search_path = '' as $$
  select plan from public.subscriptions
   where user_id = p_user and status = 'active'
     and (expires_at is null or expires_at > now())
   order by case plan when 'lifetime' then 0 when 'yearly' then 1 else 2 end
   limit 1
$$;

create or replace function private.has_feature(p_user uuid, p_feature text)
returns boolean language sql stable set search_path = '' as $$
  select private.pro_plan(p_user) is not null
     and coalesce((select enabled from public.pro_features where feature = p_feature), false)
$$;

-- ======================================================================
-- Profiles: activity, photo, private search
-- ======================================================================
alter table public.profiles add column if not exists last_seen_at     timestamptz;
alter table public.profiles add column if not exists photo_path       text;
alter table public.profiles add column if not exists photo_status     text not null default 'none'
  check (photo_status in ('none', 'visible', 'hidden'));
alter table public.profiles add column if not exists photo_updated_at timestamptz;
alter table public.profiles add column if not exists private_search   boolean not null default false;

create table public.photo_reports (
  owner_user_id  uuid not null references auth.users on delete cascade,
  reporter_id    uuid not null references auth.users on delete cascade,
  created_at     timestamptz not null default now(),
  primary key (owner_user_id, reporter_id)
);

-- ======================================================================
-- Points ledger (every point given or spent)
-- ======================================================================
create table public.points_ledger (
  id          bigint generated always as identity primary key,
  user_id     uuid not null references auth.users on delete cascade,
  delta       int not null,
  reason      text not null,
  created_at  timestamptz not null default now()
);
create index on public.points_ledger (user_id, created_at);

create or replace function private.grant_rewards(p_user uuid, p_event text, p_count int)
returns void language plpgsql set search_path = '' as $$
declare
  r record;
begin
  for r in select * from public.reward_rules
            where event = p_event and active and p_count > 0 and p_count % every_n = 0
  loop
    if r.reward_type = 'daily_searches' then
      update public.profiles
         set bonus_searches = least(private.setting_int('bonus_searches_cap'), bonus_searches + r.amount)
       where user_id = p_user;
    elsif r.reward_type = 'points' then
      update public.profiles set points = points + r.amount where user_id = p_user;
      insert into public.points_ledger (user_id, delta, reason) values (p_user, r.amount, p_event);
    end if;
  end loop;
end $$;

-- Takes points if the user has enough; returns false otherwise.
create or replace function private.spend_points(p_user uuid, p_amount int, p_reason text)
returns boolean language plpgsql set search_path = '' as $$
begin
  if p_amount <= 0 then return true; end if;
  update public.profiles set points = points - p_amount
   where user_id = p_user and points >= p_amount;
  if not found then return false; end if;
  insert into public.points_ledger (user_id, delta, reason) values (p_user, -p_amount, p_reason);
  return true;
end $$;

-- ======================================================================
-- Searches: extra searches bought with points, search log, hit rate
-- ======================================================================
alter table public.search_usage add column if not exists extra integer not null default 0;

create or replace function private.daily_limit(p_user uuid)
returns int language sql stable set search_path = '' as $$
  select case when private.has_feature(p_user, 'unlimited_search') then 1000000
         else private.setting_int('daily_search_limit')
            + coalesce((select bonus_searches from public.profiles where user_id = p_user), 0)
            + coalesce((select extra from public.search_usage
                         where user_id = p_user and day = current_date), 0)
         end
$$;

create table public.search_log (
  id          bigint generated always as identity primary key,
  searcher    uuid not null references auth.users on delete cascade,
  number_id   bigint not null references public.phone_numbers on delete cascade,
  is_private  boolean not null default false,
  created_at  timestamptz not null default now()
);
create index on public.search_log (number_id, created_at);

-- How many lookups found a name (the caller-ID hit rate), per day and kind.
create table public.lookup_daily (
  day        date not null,
  kind       text not null check (kind in ('call', 'search')),
  found      int not null default 0,
  not_found  int not null default 0,
  primary key (day, kind)
);

-- ======================================================================
-- Blocking (each user's own list; the number is stored encrypted by the API)
-- ======================================================================
create table public.blocks (
  user_id     uuid not null references auth.users on delete cascade,
  number_id   bigint not null references public.phone_numbers on delete cascade,
  number_enc  text not null,
  reason      text not null check (reason in ('sales','fraud','harassment','robocall','other')),
  created_at  timestamptz not null default now(),
  primary key (user_id, number_id)
);

-- ---------- Lock the new tables ----------
alter table public.pro_features  enable row level security;
alter table public.subscriptions enable row level security;
alter table public.photo_reports enable row level security;
alter table public.points_ledger enable row level security;
alter table public.search_log    enable row level security;
alter table public.lookup_daily  enable row level security;
alter table public.blocks        enable row level security;
revoke all on public.pro_features, public.subscriptions, public.photo_reports, public.points_ledger,
              public.search_log, public.lookup_daily, public.blocks from anon, authenticated;
grant all on public.pro_features, public.subscriptions, public.photo_reports, public.points_ledger,
             public.search_log, public.lookup_daily, public.blocks to service_role;

-- ======================================================================
-- Number summary: adds the owner's photo and whether I blocked it
-- ======================================================================
create or replace function private.number_summary(p_id bigint, p_user uuid)
returns jsonb language sql stable set search_path = '' as $$
  select jsonb_build_object(
    'best_name',   pn.best_name,
    'confidence',  pn.confidence,
    'spam_score',  pn.spam_score,
    'spam_reason', pn.spam_reason,
    'is_mine',     pn.owner_user_id = p_user,
    'names',       private.names_list(pn.id, p_user),
    'spam_reports', (select count(*) from public.spam_reports r
                      where r.number_id = pn.id and r.reason <> 'safe'),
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

-- ======================================================================
-- API: who am I (now also marks activity and returns points, Pro and photo)
-- ======================================================================
create or replace function public.api_me(p_user uuid, p_own_hash text, p_country text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_profile public.profiles;
  v_used int;
  v_id bigint;
  v_plan text;
begin
  update public.profiles set last_seen_at = now() where user_id = p_user;
  select * into v_profile from public.profiles where user_id = p_user;

  if found and p_own_hash is not null then
    v_id := private.ensure_number(p_own_hash, p_country);
    if not exists (select 1 from public.names
                    where number_id = v_id and submitted_by = p_user and source = 'owner') then
      perform private.claim_number(p_user, v_id, v_profile.display_name);
    end if;
  end if;

  select searches into v_used from public.search_usage
   where user_id = p_user and day = current_date;
  v_plan := private.pro_plan(p_user);

  return jsonb_build_object(
    'display_name',  v_profile.display_name,
    'searches_left', private.daily_limit(p_user) - coalesce(v_used, 0),
    'unlimited',     private.has_feature(p_user, 'unlimited_search'),
    'points',        coalesce(v_profile.points, 0),
    'pro_plan',      v_plan,
    'pro_features',  case when v_plan is null then '[]'::jsonb
                     else (select coalesce(jsonb_agg(feature), '[]'::jsonb)
                             from public.pro_features where enabled) end,
    'private_search', coalesce(v_profile.private_search, false),
    'photo_path',    case when v_profile.photo_status <> 'none' then v_profile.photo_path end,
    'photo_status',  v_profile.photo_status,
    'can_enter_code', v_profile.referred_by is null
                      and v_profile.created_at > now() - make_interval(days => private.setting_int('referral_late_days')),
    'costs',         jsonb_build_object(
                       'extra_search', private.setting_int('points_per_extra_search'),
                       'who_searched', private.setting_int('points_who_searched')),
    'referral',      private.referral_status(p_user));
end $$;

-- ======================================================================
-- API: look up a number (now logs searches and the hit rate)
-- ======================================================================
create or replace function public.api_lookup(p_user uuid, p_hash text, p_country text, p_manual boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_id     bigint;
  v_limit  int;
  v_used   int;
  v_found  boolean;
  v_kind   text := case when p_manual then 'search' else 'call' end;
  v_days   int := private.setting_int('who_searched_days');
begin
  if p_manual then
    v_limit := private.daily_limit(p_user);
    insert into public.search_usage (user_id, day, searches)
    values (p_user, current_date, 1)
    on conflict (user_id, day) do update set searches = public.search_usage.searches + 1
    returning searches into v_used;
    if v_used > v_limit then
      update public.search_usage set searches = searches - 1
       where user_id = p_user and day = current_date;
      return jsonb_build_object('error', 'limit_reached', 'limit', v_limit,
               'points', (select points from public.profiles where user_id = p_user),
               'cost', private.setting_int('points_per_extra_search'));
    end if;
  end if;

  v_id := private.ensure_number(p_hash, p_country);

  if not p_manual then
    insert into public.daily_stats (number_id, day, lookups)
    values (v_id, current_date, 1)
    on conflict (number_id, day) do update set lookups = public.daily_stats.lookups + 1;
  end if;

  if p_manual and (select owner_user_id from public.phone_numbers where id = v_id) is distinct from p_user then
    insert into public.search_log (searcher, number_id, is_private)
    values (p_user, v_id,
            private.has_feature(p_user, 'private_search')
            and coalesce((select private_search from public.profiles where user_id = p_user), false));
    delete from public.search_log
     where id in (select id from public.search_log
                   where created_at < now() - make_interval(days => v_days) limit 100);
  end if;

  v_found := (select best_name is not null from public.phone_numbers where id = v_id);
  insert into public.lookup_daily (day, kind, found, not_found)
  values (current_date, v_kind, case when v_found then 1 else 0 end, case when v_found then 0 else 1 end)
  on conflict (day, kind) do update
    set found = public.lookup_daily.found + excluded.found,
        not_found = public.lookup_daily.not_found + excluded.not_found;

  if (select removed from public.phone_numbers where id = v_id) then
    return jsonb_build_object('removed', true);
  end if;

  return private.number_summary(v_id, p_user)
         || jsonb_build_object('searches_left', case when p_manual then v_limit - v_used end);
end $$;

-- ======================================================================
-- API: spend points for one more search today
-- ======================================================================
create or replace function public.api_buy_search(p_user uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_cost int := private.setting_int('points_per_extra_search');
begin
  if not private.spend_points(p_user, v_cost, 'extra_search') then
    return jsonb_build_object('error', 'not_enough_points', 'cost', v_cost,
             'points', (select points from public.profiles where user_id = p_user));
  end if;
  insert into public.search_usage (user_id, day, searches, extra)
  values (p_user, current_date, 0, 1)
  on conflict (user_id, day) do update set extra = public.search_usage.extra + 1;
  return jsonb_build_object('ok', true,
           'points', (select points from public.profiles where user_id = p_user));
end $$;

-- ======================================================================
-- API: who searched for my number (free for Pro, otherwise costs points)
-- ======================================================================
create or replace function public.api_who_searched(p_user uuid, p_own_hash text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_id   bigint;
  v_cost int := private.setting_int('points_who_searched');
  v_days int := private.setting_int('who_searched_days');
begin
  select id into v_id from public.phone_numbers where number_hash = p_own_hash and owner_user_id = p_user;
  if v_id is null then return jsonb_build_object('error', 'not_found'); end if;

  if not private.has_feature(p_user, 'who_searched')
     and not private.spend_points(p_user, v_cost, 'who_searched') then
    return jsonb_build_object('error', 'not_enough_points', 'cost', v_cost,
             'points', (select points from public.profiles where user_id = p_user));
  end if;

  return jsonb_build_object(
    'ok', true,
    'days', v_days,
    'points', (select points from public.profiles where user_id = p_user),
    'searches', coalesce((
      select jsonb_agg(jsonb_build_object(
               'name', case when s.is_private then null else p.display_name end,
               'private', s.is_private,
               'pro', not s.is_private and private.has_feature(s.searcher, 'pro_badge'),
               'at', s.created_at) order by s.created_at desc)
        from (select distinct on (searcher) * from public.search_log
               where number_id = v_id and created_at > now() - make_interval(days => v_days)
               order by searcher, created_at desc) s
        left join public.profiles p on p.user_id = s.searcher), '[]'::jsonb));
end $$;

create or replace function public.api_set_private_search(p_user uuid, p_on boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if p_on and not private.has_feature(p_user, 'private_search') then
    return jsonb_build_object('error', 'pro_only');
  end if;
  update public.profiles set private_search = p_on where user_id = p_user;
  return jsonb_build_object('ok', true, 'private_search', p_on);
end $$;

-- ======================================================================
-- API: blocking
-- ======================================================================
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

  -- Blocking with a reason also counts as a spam report.
  insert into public.spam_reports (number_id, reporter_id, reason)
  values (v_id, p_user, p_reason)
  on conflict (number_id, reporter_id) do update set reason = excluded.reason, created_at = now();
  perform private.recalc_spam(v_id);

  return jsonb_build_object('ok', true);
end $$;

create or replace function public.api_unblock(p_user uuid, p_hash text)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  delete from public.blocks b using public.phone_numbers pn
   where b.user_id = p_user and b.number_id = pn.id and pn.number_hash = p_hash;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.api_blocks(p_user uuid)
returns jsonb language sql security definer set search_path = '' as $$
  select jsonb_build_object('blocks', coalesce(jsonb_agg(jsonb_build_object(
           'number_enc', number_enc, 'reason', reason, 'at', created_at) order by created_at desc), '[]'::jsonb))
    from public.blocks where user_id = p_user
$$;

-- ======================================================================
-- API: profile photo
-- ======================================================================
create or replace function public.api_set_photo(p_user uuid, p_path text)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  update public.profiles
     set photo_path = p_path,
         photo_status = case when p_path is null then 'none' else 'visible' end,
         photo_updated_at = now()
   where user_id = p_user;
  -- A new photo starts with no reports.
  delete from public.photo_reports where owner_user_id = p_user;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.api_report_photo(p_user uuid, p_hash text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_owner uuid;
begin
  select owner_user_id into v_owner from public.phone_numbers where number_hash = p_hash;
  if v_owner is null then return jsonb_build_object('error', 'not_found'); end if;
  if v_owner = p_user then return jsonb_build_object('error', 'own_number'); end if;

  insert into public.photo_reports (owner_user_id, reporter_id) values (v_owner, p_user)
  on conflict do nothing;
  if (select count(*) from public.photo_reports where owner_user_id = v_owner)
     >= private.setting_int('photo_hide_reports') then
    update public.profiles set photo_status = 'hidden' where user_id = v_owner and photo_status = 'visible';
  end if;
  return jsonb_build_object('ok', true);
end $$;

-- ======================================================================
-- API: enter a friend's invite code after sign-up
-- ======================================================================
create or replace function public.api_apply_referral(p_user uuid, p_code text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_me      public.profiles;
  v_inviter uuid;
  v_count   int;
begin
  select * into v_me from public.profiles where user_id = p_user;
  if not found then return jsonb_build_object('error', 'not_found'); end if;
  if v_me.referred_by is not null then return jsonb_build_object('error', 'code_already_used'); end if;
  if v_me.created_at <= now() - make_interval(days => private.setting_int('referral_late_days')) then
    return jsonb_build_object('error', 'code_too_late');
  end if;

  select user_id into v_inviter from public.profiles where referral_code = upper(btrim(coalesce(p_code, '')));
  if v_inviter is null or v_inviter = p_user then
    return jsonb_build_object('error', 'bad_referral_code');
  end if;

  update public.profiles set referred_by = v_inviter, referred_at = now() where user_id = p_user;
  update public.profiles set referrals = referrals + 1 where user_id = v_inviter
  returning referrals into v_count;
  perform private.grant_rewards(v_inviter, 'referral', v_count);
  return jsonb_build_object('ok', true);
end $$;

-- ---------- Only the Edge Function (service_role) may call these ----------
revoke execute on function public.api_buy_search(uuid)                              from public, anon, authenticated;
revoke execute on function public.api_who_searched(uuid, text)                      from public, anon, authenticated;
revoke execute on function public.api_set_private_search(uuid, boolean)             from public, anon, authenticated;
revoke execute on function public.api_block(uuid, text, text, text, text)           from public, anon, authenticated;
revoke execute on function public.api_unblock(uuid, text)                           from public, anon, authenticated;
revoke execute on function public.api_blocks(uuid)                                  from public, anon, authenticated;
revoke execute on function public.api_set_photo(uuid, text)                         from public, anon, authenticated;
revoke execute on function public.api_report_photo(uuid, text)                      from public, anon, authenticated;
revoke execute on function public.api_apply_referral(uuid, text)                    from public, anon, authenticated;
grant  execute on function public.api_buy_search(uuid)                              to service_role;
grant  execute on function public.api_who_searched(uuid, text)                      to service_role;
grant  execute on function public.api_set_private_search(uuid, boolean)             to service_role;
grant  execute on function public.api_block(uuid, text, text, text, text)           to service_role;
grant  execute on function public.api_unblock(uuid, text)                           to service_role;
grant  execute on function public.api_blocks(uuid)                                  to service_role;
grant  execute on function public.api_set_photo(uuid, text)                         to service_role;
grant  execute on function public.api_report_photo(uuid, text)                      to service_role;
grant  execute on function public.api_apply_referral(uuid, text)                    to service_role;

-- Private storage bucket for profile photos (served through short-lived signed links).
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('photos', 'photos', false, 524288, array['image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do nothing;
