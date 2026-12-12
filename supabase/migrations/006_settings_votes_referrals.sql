-- Settings and reward rules (editable in Supabase), names list with voting,
-- and referral codes.
--
-- Change limits and rewards without touching code:
--   Supabase > Table Editor > app_settings   (limits and thresholds)
--   Supabase > Table Editor > reward_rules   (who gets what, every how many)
-- Changes apply on the next request.

-- ======================================================================
-- 1. Settings
-- ======================================================================
create table public.app_settings (
  key          text primary key,
  value        text not null,
  description  text not null
);

insert into public.app_settings (key, value, description) values
  ('daily_search_limit',        '10',  'Free manual searches per user per day'),
  ('bonus_searches_cap',        '100', 'Maximum extra daily searches a user can earn from rewards'),
  ('name_confirm_votes',        '3',   'Correct votes that make a community name confirmed (shown)'),
  ('name_hide_votes',           '3',   'Wrong votes that hide a community name (when wrong > correct)'),
  ('owner_confirm_votes',       '2',   'Correct votes from others that mark the owner name "owner, confirmed"'),
  ('owner_dispute_votes',       '3',   'Wrong votes that mark the owner name disputed and send it to the admin'),
  ('max_names_per_user',        '3',   'New names one user can add to the same number'),
  ('spam_points_per_report',    '12',  'Spam score added per net spam report (score is 0 to 100)'),
  ('spam_reason_min_reports',   '5',   'Reports needed before the most common reason is shown'),
  ('spam_report_days',          '90',  'Only reports from the last N days count toward the spam score'),
  ('invite_link',               'https://github.com/engmelsaidy-afk/CallerReveal/releases/latest/download/CallerReveal.apk',
                                       'Download link sent in invites (change to the Google Play link at launch)');

-- Reads a number setting. If the row is missing or not a whole number, the default below
-- is used, so a typo in the table can't break the app.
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
    end)
$$;

create or replace function private.setting_text(p_key text)
returns text language sql stable set search_path = '' as $$
  select value from public.app_settings where key = p_key
$$;

-- ======================================================================
-- 2. Reward rules
-- ======================================================================
create table public.reward_rules (
  id           bigint generated always as identity primary key,
  event        text not null check (event in ('referral', 'name_confirmed')),
  every_n      int  not null check (every_n >= 1),
  reward_type  text not null check (reward_type in ('daily_searches', 'points')),
  amount       int  not null check (amount > 0),
  active       boolean not null default true,
  description  text
);

insert into public.reward_rules (event, every_n, reward_type, amount, description) values
  ('referral',       1,  'points',         10, '10 points for each friend who joins'),
  ('referral',       10, 'daily_searches', 10, '+10 searches a day for every 10 friends who join'),
  ('referral',       10, 'points',         50, '50 bonus points for every 10 friends who join'),
  ('name_confirmed', 1,  'daily_searches', 5,  '+5 searches a day for each name you helped confirm');

alter table public.profiles add column if not exists points          integer not null default 0;
alter table public.profiles add column if not exists names_confirmed integer not null default 0;
alter table public.profiles add column if not exists referral_code   text unique;
alter table public.profiles add column if not exists referred_by     uuid references auth.users on delete set null;
alter table public.profiles add column if not exists referred_at     timestamptz;
alter table public.profiles add column if not exists referrals       integer not null default 0;

-- Apply every active rule for this event whose "every N" matches the new count.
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
    end if;
  end loop;
end $$;

create or replace function private.daily_limit(p_user uuid)
returns int language sql stable set search_path = '' as $$
  select private.setting_int('daily_search_limit')
       + coalesce((select bonus_searches from public.profiles where user_id = p_user), 0)
$$;

-- Referral codes: 6 characters, no look-alikes (0/O, 1/I/L).
create or replace function private.new_referral_code()
returns text language plpgsql set search_path = '' as $$
declare
  v_chars constant text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  v_code text;
begin
  loop
    select string_agg(substr(v_chars, 1 + floor(random() * length(v_chars))::int, 1), '')
      into v_code from generate_series(1, 6);
    exit when not exists (select 1 from public.profiles where referral_code = v_code);
  end loop;
  return v_code;
end $$;

update public.profiles set referral_code = private.new_referral_code() where referral_code is null;

-- ======================================================================
-- 3. Names: one row per spelling group, with votes
-- ======================================================================
drop trigger if exists names_confirm_owner on public.names;
drop function if exists private.after_label_confirm_owner();
drop function if exists private.confirm_owner_if_agreed(bigint);

alter table public.names drop constraint if exists names_number_id_submitted_by_key;
alter table public.names add constraint names_number_id_name_norm_key unique (number_id, name_norm);
alter table public.names add column if not exists rewarded boolean not null default false;

alter table public.phone_numbers drop constraint if exists phone_numbers_confidence_check;
alter table public.phone_numbers add constraint phone_numbers_confidence_check
  check (confidence in ('verified','owner_confirmed','owner','likely','unconfirmed','disputed'));

create table public.name_votes (
  name_id     bigint not null references public.names on delete cascade,
  user_id     uuid not null references auth.users on delete cascade,
  vote        smallint not null check (vote in (1, -1)),
  created_at  timestamptz not null default now(),
  primary key (name_id, user_id)
);
create index on public.name_votes (user_id);

create table public.best_choices (
  number_id   bigint not null references public.phone_numbers on delete cascade,
  user_id     uuid not null references auth.users on delete cascade,
  name_id     bigint not null references public.names on delete cascade,
  created_at  timestamptz not null default now(),
  primary key (number_id, user_id)
);
create index on public.best_choices (name_id);

-- Existing suggestions count as a "correct" vote by the person who made them.
insert into public.name_votes (name_id, user_id, vote)
select id, submitted_by, 1 from public.names
 where source = 'user_label' and submitted_by is not null
on conflict do nothing;

-- ---------- Lock the new tables ----------
alter table public.app_settings enable row level security;
alter table public.reward_rules enable row level security;
alter table public.name_votes   enable row level security;
alter table public.best_choices enable row level security;
revoke all on public.app_settings, public.reward_rules, public.name_votes, public.best_choices
  from anon, authenticated;
grant all on public.app_settings, public.reward_rules, public.name_votes, public.best_choices
  to service_role;

-- ---------- Spam score now reads its numbers from settings ----------
create or replace function private.recalc_spam(p_number_id bigint)
returns void language plpgsql set search_path = '' as $$
declare
  n_spam int; n_safe int; v_top text;
  v_days int := private.setting_int('spam_report_days');
begin
  select count(*) filter (where reason <> 'safe'),
         count(*) filter (where reason = 'safe')
    into n_spam, n_safe
    from public.spam_reports
   where number_id = p_number_id and created_at > now() - make_interval(days => v_days);

  select reason into v_top
    from public.spam_reports
   where number_id = p_number_id and reason <> 'safe'
     and created_at > now() - make_interval(days => v_days)
   group by reason order by count(*) desc limit 1;

  update public.phone_numbers
     set spam_score  = least(100, greatest(0, (n_spam - n_safe) * private.setting_int('spam_points_per_report'))),
         spam_reason = case when n_spam >= private.setting_int('spam_reason_min_reports') then v_top end
   where id = p_number_id;
end $$;

-- ---------- Recalculate a number's names, owner status and shown name ----------
create or replace function private.recalc_names(p_id bigint)
returns void language plpgsql set search_path = '' as $$
declare
  r          record;
  v          record;
  v_num      public.phone_numbers;
  v_owner    public.names;
  v_ok       int;
  v_bad      int;
  v_status   text;
  v_disputed boolean := false;
  v_best     public.names;
  v_count    int;
  c_confirm  int := private.setting_int('name_confirm_votes');
  c_hide     int := private.setting_int('name_hide_votes');
begin
  select * into v_num from public.phone_numbers where id = p_id;
  if not found or v_num.owner_type = 'business' then return; end if;

  -- Community names
  for r in
    select n.id, n.status, n.rewarded,
           count(nv.user_id) filter (where nv.vote = 1)  as ok,
           count(nv.user_id) filter (where nv.vote = -1) as bad
      from public.names n
      left join public.name_votes nv on nv.name_id = n.id
     where n.number_id = p_id and n.source = 'user_label'
     group by n.id, n.status, n.rewarded
  loop
    v_status := case when r.bad >= c_hide and r.bad > r.ok then 'hidden'
                     when r.ok >= c_confirm then 'approved'
                     else 'pending' end;
    if v_status <> r.status then
      update public.names set status = v_status where id = r.id;
    end if;
    -- Reward everyone who confirmed it, once per name.
    if v_status = 'approved' and not r.rewarded then
      update public.names set rewarded = true where id = r.id;
      for v in select user_id from public.name_votes where name_id = r.id and vote = 1 loop
        update public.profiles set names_confirmed = names_confirmed + 1
         where user_id = v.user_id
        returning names_confirmed into v_count;
        if found then
          perform private.grant_rewards(v.user_id, 'name_confirmed', v_count);
        end if;
      end loop;
    end if;
  end loop;

  -- Owner name
  if v_num.owner_type = 'person' then
    select * into v_owner from public.names
     where number_id = p_id and source = 'owner' order by created_at desc limit 1;
    if found then
      select count(*) filter (where vote = 1 and user_id <> v_owner.submitted_by),
             count(*) filter (where vote = -1)
        into v_ok, v_bad
        from public.name_votes where name_id = v_owner.id;

      if v_bad >= private.setting_int('owner_dispute_votes') and v_bad > v_ok then
        v_disputed := true;
        update public.phone_numbers set confidence = 'disputed' where id = p_id;
        insert into public.disputes (number_id, type, details)
        select p_id, 'wrong_name', 'Auto: ' || v_bad || ' users marked the owner name as wrong'
         where not exists (select 1 from public.disputes
                            where number_id = p_id and type = 'wrong_name' and status = 'open');
      else
        update public.phone_numbers
           set best_name = v_owner.name,
               confidence = case when v_ok >= private.setting_int('owner_confirm_votes')
                                 then 'owner_confirmed' else 'owner' end
         where id = p_id;
      end if;
    end if;
  end if;

  -- Shown name when there is no trusted owner name
  if v_num.owner_type = 'unknown' or v_disputed then
    select n.* into v_best
      from public.names n
     where n.number_id = p_id and n.source = 'user_label' and n.status = 'approved'
     order by (select count(*) from public.best_choices b where b.name_id = n.id) desc,
              (select count(*) from public.name_votes x where x.name_id = n.id and x.vote = 1) desc,
              n.created_at
     limit 1;
    if found then
      update public.phone_numbers
         set best_name = v_best.name,
             confidence = case when v_disputed then 'disputed' else 'likely' end
       where id = p_id;
    elsif not v_disputed then
      update public.phone_numbers set best_name = null, confidence = 'unconfirmed' where id = p_id;
    end if;
  end if;
end $$;

-- All visible names for a number, with counts and the caller's own votes.
create or replace function private.names_list(p_id bigint, p_user uuid)
returns jsonb language sql stable set search_path = '' as $$
  select coalesce(jsonb_agg(to_jsonb(x) - 'sort_time'
                            order by x.is_owner desc, x.best desc, x.correct desc, x.sort_time), '[]'::jsonb)
    from (
      select n.id,
             n.name,
             n.status,
             n.source = 'owner' as is_owner,
             count(v.user_id) filter (where v.vote = 1)  as correct,
             count(v.user_id) filter (where v.vote = -1) as wrong,
             (select count(*) from public.best_choices b where b.name_id = n.id) as best,
             max(case when v.user_id = p_user then v.vote end) as my_vote,
             exists (select 1 from public.best_choices b
                      where b.name_id = n.id and b.user_id = p_user) as my_best,
             n.created_at as sort_time
        from public.names n
        left join public.name_votes v on v.name_id = n.id
       where n.number_id = p_id and n.status <> 'hidden'
       group by n.id
    ) x
$$;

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
                           where d.number_id = pn.id and d.day > current_date - 30))
  from public.phone_numbers pn where pn.id = p_id
$$;

-- What the invite screen shows.
create or replace function private.referral_status(p_user uuid)
returns jsonb language sql stable set search_path = '' as $$
  select jsonb_build_object(
    'code',      p.referral_code,
    'joined',    p.referrals,
    'points',    p.points,
    'link',      private.setting_text('invite_link'),
    'next_reward_in', (select min(r.every_n - p.referrals % r.every_n)
                         from public.reward_rules r
                        where r.event = 'referral' and r.active and r.every_n > 1),
    'rewards',   (select coalesce(jsonb_agg(r.description order by r.every_n, r.id), '[]'::jsonb)
                    from public.reward_rules r where r.event = 'referral' and r.active),
    'referred_by_set', p.referred_by is not null)
  from public.profiles p where p.user_id = p_user
$$;

-- ---------- Owner name on own number ----------
create or replace function private.claim_number(p_user uuid, p_id bigint, p_name text)
returns text language plpgsql set search_path = '' as $$
declare
  v_norm text := private.norm_name(p_name);
begin
  update public.phone_numbers
     set owner_type = 'person', owner_user_id = p_user
   where id = p_id and owner_type <> 'business';

  -- Only one owner name per number: drop the old one (a new owner, or a renamed one).
  delete from public.names
   where number_id = p_id and source = 'owner'
     and (name_norm <> v_norm or submitted_by <> p_user);

  -- If the community already uses this name, it becomes the owner name and keeps its votes.
  insert into public.names (number_id, name, name_norm, source, submitted_by, status)
  values (p_id, p_name, v_norm, 'owner', p_user, 'approved')
  on conflict (number_id, name_norm) do update
    set name = excluded.name, source = 'owner',
        submitted_by = excluded.submitted_by, status = 'approved';

  -- The owner's own votes on their number never count.
  delete from public.name_votes
   where user_id = p_user
     and name_id in (select id from public.names where number_id = p_id);
  delete from public.best_choices where number_id = p_id and user_id = p_user;

  perform private.recalc_names(p_id);
  return (select confidence from public.phone_numbers where id = p_id);
end $$;

-- ======================================================================
-- 4. API functions
-- ======================================================================
drop function if exists public.api_me(uuid, text, text);
create or replace function public.api_me(p_user uuid, p_own_hash text, p_country text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_profile public.profiles;
  v_used int;
  v_id bigint;
begin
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
  return jsonb_build_object(
    'display_name',  v_profile.display_name,
    'searches_left', private.daily_limit(p_user) - coalesce(v_used, 0),
    'referral',      private.referral_status(p_user));
end $$;

-- Set my name. On first sign-up, an optional referral code credits the friend who invited me.
drop function if exists public.api_set_profile(uuid, text, text, text);
create or replace function public.api_set_profile(p_user uuid, p_own_hash text, p_country text,
                                                  p_name text, p_ref_code text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_name    text := btrim(regexp_replace(coalesce(p_name, ''), '\s+', ' ', 'g'));
  v_err     text := private.check_name(p_name);
  v_code    text := upper(btrim(coalesce(p_ref_code, '')));
  v_old     public.profiles;
  v_new     boolean;
  v_conf    text;
  v_inviter uuid;
  v_count   int;
begin
  if v_err is not null then return jsonb_build_object('error', v_err); end if;

  select * into v_old from public.profiles where user_id = p_user;
  v_new := not found;

  -- Check the code before saving anything, so a typo can be corrected.
  if v_new and v_code <> '' then
    select user_id into v_inviter from public.profiles where referral_code = v_code;
    if not found then return jsonb_build_object('error', 'bad_referral_code'); end if;
  end if;

  if not v_new and v_old.display_name <> v_name
     and v_old.name_changed_at > now() - interval '30 days' then
    return jsonb_build_object('error', 'change_limit',
                              'next_change', v_old.name_changed_at + interval '30 days');
  end if;

  insert into public.profiles (user_id, display_name, referral_code)
  values (p_user, v_name, private.new_referral_code())
  on conflict (user_id) do update
    set display_name    = excluded.display_name,
        name_changed_at = case when public.profiles.display_name <> excluded.display_name
                               then now() else public.profiles.name_changed_at end;

  v_conf := private.claim_number(p_user, private.ensure_number(p_own_hash, p_country), v_name);

  if v_new and v_inviter is not null and v_inviter <> p_user then
    update public.profiles set referred_by = v_inviter, referred_at = now() where user_id = p_user;
    update public.profiles set referrals = referrals + 1 where user_id = v_inviter
    returning referrals into v_count;
    perform private.grant_rewards(v_inviter, 'referral', v_count);
  end if;

  return jsonb_build_object('ok', true, 'display_name', v_name, 'confidence', v_conf);
end $$;

drop function if exists public.api_lookup(uuid, text, text, boolean);
create or replace function public.api_lookup(p_user uuid, p_hash text, p_country text, p_manual boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_id    bigint;
  v_limit int;
  v_used  int;
begin
  if p_manual then
    v_limit := private.daily_limit(p_user);
    insert into public.search_usage (user_id, day, searches)
    values (p_user, current_date, 1)
    on conflict (user_id, day) do update set searches = public.search_usage.searches + 1
    returning searches into v_used;
    if v_used > v_limit then
      return jsonb_build_object('error', 'limit_reached', 'limit', v_limit);
    end if;
  end if;

  v_id := private.ensure_number(p_hash, p_country);

  if not p_manual then
    insert into public.daily_stats (number_id, day, lookups)
    values (v_id, current_date, 1)
    on conflict (number_id, day) do update set lookups = public.daily_stats.lookups + 1;
  end if;

  if (select removed from public.phone_numbers where id = v_id) then
    return jsonb_build_object('removed', true);
  end if;

  return private.number_summary(v_id, p_user)
         || jsonb_build_object('searches_left', case when p_manual then v_limit - v_used end);
end $$;

-- Suggest a name (also counts as a "correct" vote for it).
drop function if exists public.api_suggest_label(uuid, text, text, text);
create or replace function public.api_suggest_label(p_user uuid, p_hash text, p_country text, p_label text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_label  text := btrim(regexp_replace(coalesce(p_label, ''), '\s+', ' ', 'g'));
  v_norm   text := private.norm_name(p_label);
  v_err    text := private.check_name(p_label);
  v_id     bigint;
  v_name   public.names;
begin
  if v_err is not null then return jsonb_build_object('error', v_err); end if;

  v_id := private.ensure_number(p_hash, p_country);
  if (select owner_user_id from public.phone_numbers where id = v_id) = p_user then
    return jsonb_build_object('error', 'own_number');
  end if;

  if not exists (select 1 from public.names where number_id = v_id and name_norm = v_norm)
     and (select count(*) from public.names
           where number_id = v_id and submitted_by = p_user and source = 'user_label')
         >= private.setting_int('max_names_per_user') then
    return jsonb_build_object('error', 'too_many_names');
  end if;

  insert into public.names (number_id, name, name_norm, source, submitted_by, status)
  values (v_id, v_label, v_norm, 'user_label', p_user, 'pending')
  on conflict (number_id, name_norm) do nothing;

  select * into v_name from public.names where number_id = v_id and name_norm = v_norm;

  insert into public.name_votes (name_id, user_id, vote)
  values (v_name.id, p_user, 1)
  on conflict (name_id, user_id) do update set vote = 1, created_at = now();

  perform private.recalc_names(v_id);

  return jsonb_build_object('ok', true,
           'approved', (select status from public.names where id = v_name.id) = 'approved')
         || private.number_summary(v_id, p_user);
end $$;

-- Vote a name correct / wrong, or clear my vote.
create or replace function public.api_vote_name(p_user uuid, p_name_id bigint, p_vote text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_number bigint;
begin
  if p_vote not in ('correct', 'wrong', 'none') then
    return jsonb_build_object('error', 'bad_request');
  end if;

  select n.number_id into v_number from public.names n where n.id = p_name_id;
  if not found then return jsonb_build_object('error', 'not_found'); end if;
  if (select owner_user_id from public.phone_numbers where id = v_number) = p_user then
    return jsonb_build_object('error', 'own_number');
  end if;

  if p_vote = 'none' then
    delete from public.name_votes where name_id = p_name_id and user_id = p_user;
    delete from public.best_choices where name_id = p_name_id and user_id = p_user;
  else
    insert into public.name_votes (name_id, user_id, vote)
    values (p_name_id, p_user, case when p_vote = 'correct' then 1 else -1 end)
    on conflict (name_id, user_id) do update set vote = excluded.vote, created_at = now();
    if p_vote = 'wrong' then
      delete from public.best_choices where name_id = p_name_id and user_id = p_user;
    end if;
  end if;

  perform private.recalc_names(v_number);
  return jsonb_build_object('ok', true) || private.number_summary(v_number, p_user);
end $$;

-- Pick the best name for a number (also votes it correct).
create or replace function public.api_choose_best(p_user uuid, p_hash text, p_country text, p_name_id bigint)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_id bigint;
begin
  v_id := private.ensure_number(p_hash, p_country);
  if not exists (select 1 from public.names
                  where id = p_name_id and number_id = v_id and status <> 'hidden') then
    return jsonb_build_object('error', 'not_found');
  end if;
  if (select owner_user_id from public.phone_numbers where id = v_id) = p_user then
    return jsonb_build_object('error', 'own_number');
  end if;

  insert into public.best_choices (number_id, user_id, name_id)
  values (v_id, p_user, p_name_id)
  on conflict (number_id, user_id) do update set name_id = excluded.name_id, created_at = now();

  insert into public.name_votes (name_id, user_id, vote)
  values (p_name_id, p_user, 1)
  on conflict (name_id, user_id) do update set vote = 1, created_at = now();

  perform private.recalc_names(v_id);
  return jsonb_build_object('ok', true) || private.number_summary(v_id, p_user);
end $$;

-- ---------- Only the Edge Function (service_role) may call these ----------
revoke execute on function public.api_me(uuid, text, text)                          from public, anon, authenticated;
revoke execute on function public.api_set_profile(uuid, text, text, text, text)     from public, anon, authenticated;
revoke execute on function public.api_lookup(uuid, text, text, boolean)             from public, anon, authenticated;
revoke execute on function public.api_suggest_label(uuid, text, text, text)         from public, anon, authenticated;
revoke execute on function public.api_vote_name(uuid, bigint, text)                 from public, anon, authenticated;
revoke execute on function public.api_choose_best(uuid, text, text, bigint)         from public, anon, authenticated;
grant  execute on function public.api_me(uuid, text, text)                          to service_role;
grant  execute on function public.api_set_profile(uuid, text, text, text, text)     to service_role;
grant  execute on function public.api_lookup(uuid, text, text, boolean)             to service_role;
grant  execute on function public.api_suggest_label(uuid, text, text, text)         to service_role;
grant  execute on function public.api_vote_name(uuid, bigint, text)                 to service_role;
grant  execute on function public.api_choose_best(uuid, text, text, bigint)         to service_role;

-- Recalculate existing numbers under the new rules.
select private.recalc_names(id) from public.phone_numbers;
