-- 021: keep less data on the server (notes 47–53).
--  47  points history lives on the phone; the server keeps only the balance
--  48  today's searches and ads are counters on the profile, not one row a day
--  49a "who called you" is kept one day; a vote's weight is saved in the vote itself
--  49b the spam score is a running total (+/- per report, slow monthly decay);
--      reports are deleted after spam_report_days
--  50  each name keeps its own score; votes are deleted once the name is confirmed
--      (voters get their reward first) or after vote_keep_days
--  51  "who searched for you" only for numbers whose owner uses the app, one row a person
--  52  unused indexes and ids removed; diagnostic logs go to Storage
--  53  numbers with nothing on them are deleted after empty_number_keep_days without calls
-- Every period and amount is a setting in app_settings.

-- ---------- Settings ----------
insert into public.app_settings (key, value, description) values
  ('spam_points_per_safe',   '12', 'Spam score removed by each "this number is safe" report'),
  ('spam_decay_per_month',   '10', 'Spam score removed for every 30 days with no new report (0 = never)'),
  ('call_seen_keep_hours',   '24', 'Hours the server remembers that a number called a user (a vote after the call counts call_vote_weight)'),
  ('vote_keep_days',         '30', 'Days a vote is kept; votes on a name are deleted at once when it is confirmed'),
  ('name_score_max',         '20', 'Highest score a name can reach (and lowest, as a negative number)'),
  ('empty_number_keep_days', '30', 'A number with no name, report, owner or block is deleted after this many days without calls')
on conflict (key) do nothing;

update public.app_settings set value = '7' where key = 'who_searched_days';
update public.app_settings
   set description = 'Spam reports are deleted after this many days (the score stays on the number)'
 where key = 'spam_report_days';

create or replace function private.setting_int(p_key text)
returns integer language sql stable set search_path = '' as $$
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
      when 'spam_points_per_safe'    then 12
      when 'spam_decay_per_month'    then 10
      when 'spam_reason_min_reports' then 5
      when 'spam_report_days'        then 90
      when 'points_per_extra_search' then 1
      when 'points_who_searched'     then 1
      when 'who_searched_days'       then 7
      when 'photo_hide_reports'      then 3
      when 'referral_late_days'      then 7
      when 'call_vote_weight'        then 2
      when 'call_seen_keep_hours'    then 24
      when 'vote_keep_days'          then 30
      when 'name_score_max'          then 20
      when 'empty_number_keep_days'  then 30
      when 'call_stats_keep_days'    then 30
      when 'logs_keep_days'          then 30
    end)
$$;

-- ---------- 48: today's searches and ads on the profile ----------
alter table public.profiles
  add column if not exists usage_day      date,
  add column if not exists searches_today int not null default 0,
  add column if not exists extra_today    int not null default 0,
  add column if not exists ads_today      int not null default 0,
  add column if not exists ads_total      int not null default 0;

update public.profiles p
   set usage_day      = current_date,
       searches_today = coalesce((select s.searches from public.search_usage s
                                   where s.user_id = p.user_id and s.day = current_date), 0),
       extra_today    = coalesce((select s.extra from public.search_usage s
                                   where s.user_id = p.user_id and s.day = current_date), 0),
       ads_today      = coalesce((select a.views from public.ad_views a
                                   where a.user_id = p.user_id and a.day = current_date), 0),
       ads_total      = coalesce((select sum(a.views) from public.ad_views a
                                   where a.user_id = p.user_id), 0);

-- Start a new day's counters when the day has changed.
create or replace function private.touch_usage(p_user uuid)
returns void language sql set search_path = '' as $$
  update public.profiles
     set usage_day = current_date, searches_today = 0, extra_today = 0, ads_today = 0
   where user_id = p_user and usage_day is distinct from current_date;
$$;

create or replace function private.daily_limit(p_user uuid)
returns integer language sql stable set search_path = '' as $$
  select case when private.has_feature(p_user, 'unlimited_search') then 1000000
         else private.setting_int('daily_search_limit')
            + coalesce((select extra_today from public.profiles
                         where user_id = p_user and usage_day = current_date), 0)
         end
$$;

create or replace function public.api_buy_search(p_user uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_cost int := private.feature_cost('extra_search');
begin
  if not private.spend_points(p_user, v_cost, 'extra_search') then
    return jsonb_build_object('error', 'not_enough_points', 'cost', v_cost,
             'points', (select points from public.profiles where user_id = p_user));
  end if;
  perform private.touch_usage(p_user);
  update public.profiles set extra_today = extra_today + 1 where user_id = p_user;
  return jsonb_build_object('ok', true, 'spent', v_cost,
           'points', (select points from public.profiles where user_id = p_user));
end $$;

create or replace function public.api_ad_reward(p_user uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_views int;
  v_total int;
  v_limit int := private.setting_int('ads_daily_limit');
  v_pts   int;
begin
  perform private.touch_usage(p_user);
  update public.profiles set ads_today = ads_today + 1, ads_total = ads_total + 1
   where user_id = p_user
  returning ads_today, ads_total into v_views, v_total;
  if v_views is null then return jsonb_build_object('error', 'not_found'); end if;
  if v_views > v_limit then
    update public.profiles set ads_today = ads_today - 1, ads_total = ads_total - 1 where user_id = p_user;
    return jsonb_build_object('error', 'ads_limit', 'limit', v_limit);
  end if;
  v_pts := private.grant_rewards(p_user, 'ad', v_total);
  return jsonb_build_object('ok', true, 'earned', v_pts,
           'points', (select points from public.profiles where user_id = p_user),
           'ads_left', v_limit - v_views);
end $$;

create or replace function public.api_ads_left(p_user uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'ads_left', greatest(0, private.setting_int('ads_daily_limit')
                     - coalesce((select ads_today from public.profiles
                                  where user_id = p_user and usage_day = current_date), 0)),
    'points_per_ad', (select coalesce(sum(amount), 0) from public.reward_rules
                       where event = 'ad' and active and every_n = 1))
$$;

drop table if exists public.search_usage;
drop table if exists public.ad_views;

-- ---------- 47: no points history on the server ----------
create or replace function private.grant_rewards(p_user uuid, p_event text, p_count integer)
returns integer language plpgsql set search_path = '' as $$
declare
  v_total int;
begin
  select coalesce(sum(amount), 0) into v_total
    from public.reward_rules
   where event = p_event and active and reward_type = 'points'
     and p_count > 0 and p_count % every_n = 0;
  if v_total > 0 then
    update public.profiles set points = points + v_total where user_id = p_user;
  end if;
  return v_total;
end $$;

create or replace function private.spend_points(p_user uuid, p_amount integer, p_reason text)
returns boolean language plpgsql set search_path = '' as $$
begin
  if p_amount <= 0 then return true; end if;
  update public.profiles set points = points - p_amount
   where user_id = p_user and points >= p_amount;
  return found;
end $$;

drop table if exists public.points_ledger;

-- ---------- 49a: "who called you" kept one day; vote weight saved in the vote ----------
alter table public.call_seen drop column if exists calls;
alter table public.name_votes add column if not exists weight smallint not null default 1;

update public.name_votes nv
   set weight = private.setting_int('call_vote_weight')
  from public.names n
 where n.id = nv.name_id
   and exists (select 1 from public.call_seen cs
                where cs.user_id = nv.user_id and cs.number_id = n.number_id);

-- ---------- 50: a score on each name ----------
alter table public.names
  add column if not exists score int not null default 0,
  add column if not exists best  int not null default 0;

update public.names n
   set score = greatest(-private.setting_int('name_score_max'),
                 least(private.setting_int('name_score_max'),
                   coalesce((select sum(v.vote * v.weight) from public.name_votes v where v.name_id = n.id), 0))),
       best  = (select count(*) from public.best_choices b where b.name_id = n.id);

drop index if exists public.name_votes_user_id_idx;

-- Set, change or remove (p_vote 0) a user's vote on a name and move the name's score.
-- The same vote again changes nothing, so one person counts once while the vote is kept.
create or replace function private.cast_vote(p_user uuid, p_name_id bigint, p_vote int)
returns void language plpgsql set search_path = '' as $$
declare
  v_old   public.name_votes;
  v_num   bigint;
  v_w     smallint := 1;
  v_max   int := private.setting_int('name_score_max');
  v_delta int;
begin
  select number_id into v_num from public.names where id = p_name_id;
  if not found then return; end if;
  select * into v_old from public.name_votes where name_id = p_name_id and user_id = p_user;
  if found and v_old.vote = p_vote then return; end if;
  if not found and p_vote = 0 then return; end if;

  if p_vote <> 0 and exists (
       select 1 from public.call_seen cs
        where cs.user_id = p_user and cs.number_id = v_num
          and cs.last_at > now() - make_interval(hours => private.setting_int('call_seen_keep_hours'))) then
    v_w := private.setting_int('call_vote_weight');
  end if;

  v_delta := p_vote * v_w - coalesce(v_old.vote * v_old.weight, 0);
  update public.names set score = greatest(-v_max, least(v_max, score + v_delta)) where id = p_name_id;

  if p_vote = 0 then
    delete from public.name_votes where name_id = p_name_id and user_id = p_user;
  else
    insert into public.name_votes (name_id, user_id, vote, weight)
    values (p_name_id, p_user, p_vote, v_w)
    on conflict (name_id, user_id) do update
      set vote = excluded.vote, weight = excluded.weight, created_at = now();
  end if;
end $$;

-- The user's "most accurate" pick for a number (null removes it), kept as a count on the name.
create or replace function private.set_best(p_user uuid, p_number bigint, p_name_id bigint)
returns void language plpgsql set search_path = '' as $$
declare
  v_old bigint;
begin
  select name_id into v_old from public.best_choices where number_id = p_number and user_id = p_user;
  if v_old is not distinct from p_name_id then return; end if;
  if v_old is not null then
    update public.names set best = greatest(0, best - 1) where id = v_old;
  end if;
  if p_name_id is null then
    delete from public.best_choices where number_id = p_number and user_id = p_user;
  else
    insert into public.best_choices (number_id, user_id, name_id)
    values (p_number, p_user, p_name_id)
    on conflict (number_id, user_id) do update set name_id = excluded.name_id, created_at = now();
    update public.names set best = best + 1 where id = p_name_id;
  end if;
end $$;

create or replace function private.recalc_names(p_id bigint)
returns void language plpgsql set search_path = '' as $$
declare
  r          record;
  v          record;
  v_num      public.phone_numbers;
  v_owner    public.names;
  v_status   text;
  v_disputed boolean := false;
  v_best     public.names;
  v_count    int;
  c_confirm  int := private.setting_int('name_confirm_votes');
  c_hide     int := private.setting_int('name_hide_votes');
begin
  select * into v_num from public.phone_numbers where id = p_id;
  if not found or v_num.owner_type = 'business' then return; end if;

  for r in
    select n.id, n.status, n.rewarded, n.score
      from public.names n
     where n.number_id = p_id and n.source = 'user_label'
  loop
    v_status := case when r.score <= -c_hide then 'hidden'
                     when r.score >= c_confirm then 'approved'
                     else 'pending' end;
    if v_status <> r.status then
      update public.names set status = v_status where id = r.id;
    end if;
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
      -- The name is confirmed and the voters are paid: its votes are no longer needed.
      delete from public.name_votes where name_id = r.id;
    end if;
  end loop;

  if v_num.owner_type = 'person' then
    select * into v_owner from public.names
     where number_id = p_id and source = 'owner' order by created_at desc limit 1;
    if found then
      if v_owner.score <= -private.setting_int('owner_dispute_votes') then
        v_disputed := true;
        update public.phone_numbers set confidence = 'disputed' where id = p_id;
        insert into public.disputes (number_id, type, details)
        select p_id, 'wrong_name', 'Auto: the owner name has score ' || v_owner.score
         where not exists (select 1 from public.disputes
                            where number_id = p_id and type = 'wrong_name' and status = 'open');
      else
        update public.phone_numbers
           set best_name = v_owner.name,
               confidence = case when v_owner.score >= private.setting_int('owner_confirm_votes')
                                 then 'owner_confirmed' else 'owner' end
         where id = p_id;
      end if;
    end if;
  end if;

  if v_num.owner_type = 'unknown' or v_disputed then
    select n.* into v_best
      from public.names n
     where n.number_id = p_id and n.source = 'user_label' and n.status = 'approved'
     order by n.best desc, n.score desc, n.created_at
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

create or replace function private.names_list(p_id bigint, p_user uuid)
returns jsonb language sql stable set search_path = '' as $$
  select coalesce(jsonb_agg(to_jsonb(x) - 'sort_time'
                            order by x.is_owner desc, x.best desc, x.score desc, x.sort_time), '[]'::jsonb)
    from (
      select n.id,
             n.name,
             n.status,
             n.source = 'owner' as is_owner,
             n.score,
             greatest(n.score, 0)  as correct,
             greatest(-n.score, 0) as wrong,
             n.best,
             (select v.vote from public.name_votes v
               where v.name_id = n.id and v.user_id = p_user) as my_vote,
             exists (select 1 from public.best_choices b
                      where b.number_id = p_id and b.user_id = p_user and b.name_id = n.id) as my_best,
             n.created_at as sort_time
        from public.names n
       where n.number_id = p_id and n.status <> 'hidden'
    ) x
$$;

create or replace function public.api_vote_name(p_user uuid, p_name_id bigint, p_vote text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_number bigint;
  v_max int := private.setting_int('max_correct_votes');
begin
  if p_vote not in ('correct', 'wrong', 'none') then
    return jsonb_build_object('error', 'bad_request');
  end if;

  select n.number_id into v_number from public.names n where n.id = p_name_id;
  if not found then return jsonb_build_object('error', 'not_found'); end if;
  if (select owner_user_id from public.phone_numbers where id = v_number) = p_user then
    return jsonb_build_object('error', 'own_number');
  end if;

  if p_vote = 'correct' and (
       select count(*) from public.names n
        join public.name_votes v on v.name_id = n.id and v.user_id = p_user and v.vote = 1
        where n.number_id = v_number and n.id <> p_name_id
     ) >= v_max then
    return jsonb_build_object('error', 'too_many_correct', 'max', v_max);
  end if;

  perform private.cast_vote(p_user, p_name_id,
            case p_vote when 'correct' then 1 when 'wrong' then -1 else 0 end);
  if p_vote <> 'correct' and exists (select 1 from public.best_choices
                                      where number_id = v_number and user_id = p_user and name_id = p_name_id) then
    perform private.set_best(p_user, v_number, null);
  end if;

  perform private.recalc_names(v_number);
  return jsonb_build_object('ok', true) || private.number_summary(v_number, p_user);
end $$;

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
  perform private.set_best(p_user, v_id, p_name_id);
  perform private.cast_vote(p_user, p_name_id, 1);
  perform private.recalc_names(v_id);
  return jsonb_build_object('ok', true) || private.number_summary(v_id, p_user);
end $$;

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
  perform private.cast_vote(p_user, v_name.id, 1);
  perform private.recalc_names(v_id);

  return jsonb_build_object('ok', true,
           'approved', (select status from public.names where id = v_name.id) = 'approved')
         || private.number_summary(v_id, p_user);
end $$;

create or replace function private.claim_number(p_user uuid, p_id bigint, p_name text)
returns text language plpgsql set search_path = '' as $$
declare
  v_norm text := private.norm_name(p_name);
  r record;
begin
  update public.phone_numbers
     set owner_type = 'person', owner_user_id = p_user
   where id = p_id and owner_type <> 'business';

  delete from public.names
   where number_id = p_id and source = 'owner'
     and (name_norm <> v_norm or submitted_by <> p_user);

  insert into public.names (number_id, name, name_norm, source, submitted_by, status)
  values (p_id, p_name, v_norm, 'owner', p_user, 'approved')
  on conflict (number_id, name_norm) do update
    set name = excluded.name, source = 'owner',
        submitted_by = excluded.submitted_by, status = 'approved';

  -- The owner's own earlier votes on their number no longer count.
  for r in select v.name_id from public.name_votes v
             join public.names n on n.id = v.name_id
            where v.user_id = p_user and n.number_id = p_id loop
    perform private.cast_vote(p_user, r.name_id, 0);
  end loop;
  perform private.set_best(p_user, p_id, null);

  perform private.recalc_names(p_id);
  return (select confidence from public.phone_numbers where id = p_id);
end $$;

-- ---------- 49b: running spam score ----------
alter table public.phone_numbers add column if not exists spam_at timestamptz;
update public.phone_numbers set spam_at = now() where spam_score > 0 and spam_at is null;

-- The score as it stands now: spam_decay_per_month points less for every 30 days since spam_at.
create or replace function private.spam_now(p_score int, p_at timestamptz)
returns int language sql stable set search_path = '' as $$
  select case when p_score is null or p_score <= 0 then 0
              when p_at is null then p_score
              else greatest(0, p_score - private.setting_int('spam_decay_per_month')
                                         * floor(extract(epoch from (now() - p_at)) / 2592000)::int)
         end
$$;

-- Add one report (once per person and number). Returns false if this person had already reported it.
create or replace function private.add_spam_report(p_user uuid, p_id bigint, p_reason text, p_note text)
returns boolean language plpgsql set search_path = '' as $$
declare
  v_top text;
begin
  insert into public.spam_reports (number_id, reporter_id, reason, note)
  values (p_id, p_user, p_reason, left(p_note, 200))
  on conflict (number_id, reporter_id) do nothing;
  if not found then return false; end if;

  select reason into v_top
    from public.spam_reports
   where number_id = p_id and reason <> 'safe'
   group by reason
  having count(*) >= private.setting_int('spam_reason_min_reports')
   order by count(*) desc limit 1;

  update public.phone_numbers
     set spam_score = least(100, greatest(0,
                        private.spam_now(spam_score, spam_at)
                        + case when p_reason = 'safe' then -private.setting_int('spam_points_per_safe')
                               else private.setting_int('spam_points_per_report') end)),
         spam_at = now(),
         spam_reason = v_top
   where id = p_id;
  return true;
end $$;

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
  if not private.add_spam_report(p_user, v_id, p_reason, p_note) then
    return jsonb_build_object('error', 'already_reported');
  end if;
  return jsonb_build_object('ok', true) || private.number_summary(v_id, p_user);
end $$;

create or replace function public.api_block(p_user uuid, p_hash text, p_country text, p_number_enc text, p_reason text)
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
  perform private.add_spam_report(p_user, v_id, p_reason, null);
  return jsonb_build_object('ok', true) || private.number_summary(v_id, p_user);
end $$;

drop function if exists private.recalc_spam(bigint);

create or replace function public.api_offline_list()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'refresh_hours', private.setting_int('offline_list_refresh_hours'),
    'items', coalesce(jsonb_agg(jsonb_build_array(x.offline_hash, x.score, x.reports, x.spam_reason)), '[]'::jsonb))
  from (
    select pn.offline_hash, private.spam_now(pn.spam_score, pn.spam_at) as score,
           coalesce(pn.spam_reason, '') as spam_reason,
           (select count(*) from public.spam_reports r
             where r.number_id = pn.id and r.reason <> 'safe') as reports
      from public.phone_numbers pn
     where pn.offline_hash is not null
       and private.spam_now(pn.spam_score, pn.spam_at) >= private.setting_int('offline_min_score')
     order by 2 desc
     limit private.setting_int('offline_list_max')
  ) x
$$;

-- 52b: reports need no id and no date index (the score no longer recounts them).
alter table public.spam_reports drop constraint if exists spam_reports_pkey;
drop index if exists public.spam_reports_number_id_created_at_idx;
alter table public.spam_reports drop column if exists id;

-- ---------- 51: who searched for you ----------
alter table public.search_log rename to search_log_old;
alter index public.search_log_pkey rename to search_log_old_pkey;
create table public.search_log (
  number_id  bigint not null references public.phone_numbers(id) on delete cascade,
  searcher   uuid not null references auth.users(id) on delete cascade,
  is_private boolean not null default false,
  created_at timestamptz not null default now(),
  primary key (number_id, searcher)
);
insert into public.search_log (number_id, searcher, is_private, created_at)
select distinct on (s.number_id, s.searcher) s.number_id, s.searcher, s.is_private, s.created_at
  from public.search_log_old s
  join public.phone_numbers pn on pn.id = s.number_id
 where pn.owner_user_id is not null and pn.owner_user_id <> s.searcher
 order by s.number_id, s.searcher, s.created_at desc;
drop table public.search_log_old;
alter table public.search_log enable row level security;
revoke all on public.search_log from anon, authenticated;
grant all on public.search_log to service_role;

create or replace function public.api_lookup(p_user uuid, p_hash text, p_country text, p_manual boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_id     bigint;
  v_limit  int;
  v_used   int;
  v_found  boolean;
  v_owner  uuid;
  v_kind   text := case when p_manual then 'search' else 'call' end;
begin
  if p_manual then
    perform private.touch_usage(p_user);
    v_limit := private.daily_limit(p_user);
    update public.profiles set searches_today = searches_today + 1
     where user_id = p_user
    returning searches_today into v_used;
    v_used := coalesce(v_used, 0);
    if v_used > v_limit then
      update public.profiles set searches_today = searches_today - 1 where user_id = p_user;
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

  if p_manual then
    select owner_user_id into v_owner from public.phone_numbers where id = v_id;
    if v_owner is not null and v_owner <> p_user then
      insert into public.search_log (number_id, searcher, is_private)
      values (v_id, p_user,
              private.has_feature(p_user, 'private_search')
              and coalesce((select private_search from public.profiles where user_id = p_user), false))
      on conflict (number_id, searcher) do update
        set is_private = excluded.is_private, created_at = now();
    end if;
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

create or replace function public.api_who_searched(p_user uuid, p_own_hash text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_id   bigint;
  v_cost int := private.feature_cost('who_searched');
  v_days int := private.setting_int('who_searched_days');
  v_paid boolean := false;
begin
  select id into v_id from public.phone_numbers where number_hash = p_own_hash and owner_user_id = p_user;
  if v_id is null then return jsonb_build_object('error', 'not_found'); end if;

  if not private.has_feature(p_user, 'who_searched') then
    if not private.spend_points(p_user, v_cost, 'who_searched') then
      return jsonb_build_object('error', 'not_enough_points', 'cost', v_cost,
               'points', (select points from public.profiles where user_id = p_user));
    end if;
    v_paid := true;
  end if;

  return jsonb_build_object(
    'ok', true,
    'days', v_days,
    'spent', case when v_paid then v_cost else 0 end,
    'points', (select points from public.profiles where user_id = p_user),
    'searches', coalesce((
      select jsonb_agg(jsonb_build_object(
               'name', case when s.is_private then null else p.display_name end,
               'private', s.is_private,
               'pro', not s.is_private and private.has_feature(s.searcher, 'pro_badge'),
               'at', s.created_at) order by s.created_at desc)
        from public.search_log s
        left join public.profiles p on p.user_id = s.searcher
       where s.number_id = v_id and s.created_at > now() - make_interval(days => v_days)), '[]'::jsonb));
end $$;

-- ---------- Summaries read the stored scores ----------
create or replace function private.number_summary(p_id bigint, p_user uuid)
returns jsonb language sql stable set search_path = '' as $$
  select jsonb_build_object(
    'best_name',   pn.best_name,
    'confidence',  pn.confidence,
    'spam_score',  private.spam_now(pn.spam_score, pn.spam_at),
    'spam_reason', pn.spam_reason,
    'is_mine',     pn.owner_user_id = p_user,
    'names',       private.names_list(pn.id, p_user),
    'spam_reports', (select count(*) from public.spam_reports r
                      where r.number_id = pn.id and r.reason <> 'safe'),
    'my_report',   (select r.reason from public.spam_reports r
                     where r.number_id = pn.id and r.reporter_id = p_user),
    'avg_calls_per_day', private.avg_calls(pn.id),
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

create or replace function public.api_me(p_user uuid, p_own_hash text, p_country text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_profile public.profiles;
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

  v_plan := private.pro_plan(p_user);

  return jsonb_build_object(
    'display_name',  v_profile.display_name,
    'searches_left', private.daily_limit(p_user)
                     - case when v_profile.usage_day = current_date then v_profile.searches_today else 0 end,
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
    'costs',         (select coalesce(jsonb_object_agg(feature, points), '{}'::jsonb)
                          from public.feature_costs),
    'referral',      private.referral_status(p_user));
end $$;

-- ---------- Caller ID: remember the call one day; tell the phone which name was shown ----------
create or replace function public.api_cid_lookup(p_token_hash text, p_hash text, p_country text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid;
  v_res  jsonb;
  v_num  bigint;
  v_top  public.names;
  v_shown text;
  v_name_id bigint;
begin
  update public.device_tokens set last_used = now()
   where token_hash = p_token_hash returning user_id into v_user;
  if v_user is null then return jsonb_build_object('error', 'not_signed_in'); end if;
  v_res := public.api_lookup(v_user, p_hash, p_country, false);

  select id into v_num from public.phone_numbers where number_hash = p_hash;
  insert into public.call_seen (user_id, number_id) values (v_user, v_num)
  on conflict (user_id, number_id) do update set last_at = now();

  if v_res->>'best_name' is null then
    select n.* into v_top
      from public.names n
     where n.number_id = v_num and n.status <> 'hidden'
     order by n.score desc, n.created_at
     limit 1;
  end if;

  v_shown := coalesce(v_res->>'best_name', v_top.name);
  if v_shown is not null then
    select n.id into v_name_id from public.names n
     where n.number_id = v_num and n.name = v_shown and n.status <> 'hidden'
     order by (n.source = 'owner') desc limit 1;
  end if;

  return jsonb_build_object(
    'best_name',   v_res->>'best_name',
    'top_name',    v_top.name,
    'name_id',     v_name_id,
    'is_mine',     coalesce((v_res->>'is_mine')::boolean, false),
    'confidence',  v_res->>'confidence',
    'spam_score',  coalesce((v_res->>'spam_score')::int, 0),
    'spam_reason', v_res->>'spam_reason',
    'spam_reports', coalesce((v_res->>'spam_reports')::int, 0),
    'blocked',     coalesce((v_res->>'blocked')::boolean, false),
    'removed',     coalesce((v_res->>'removed')::boolean, false));
end $$;

-- 👍 / 👎 from the card after a call (device token, no login session).
create or replace function public.api_cid_vote(p_token_hash text, p_hash text, p_name_id bigint, p_vote text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid;
begin
  if p_vote not in ('correct', 'wrong') then return jsonb_build_object('error', 'bad_request'); end if;
  select user_id into v_user from public.device_tokens where token_hash = p_token_hash;
  if v_user is null then return jsonb_build_object('error', 'not_signed_in'); end if;
  if not exists (select 1 from public.names n
                   join public.phone_numbers pn on pn.id = n.number_id
                  where n.id = p_name_id and pn.number_hash = p_hash) then
    return jsonb_build_object('error', 'not_found');
  end if;
  return public.api_vote_name(v_user, p_name_id, p_vote) - 'names';
end $$;

revoke execute on function public.api_cid_vote(text, text, bigint, text) from public, anon, authenticated;
grant  execute on function public.api_cid_vote(text, text, bigint, text) to service_role;

-- ---------- 52c: diagnostic logs as files in Storage ----------
insert into storage.buckets (id, name, public) values ('app-logs', 'app-logs', false)
on conflict (id) do nothing;

alter table public.app_logs
  add column if not exists log_path text,
  add column if not exists log_url  text;
alter table public.app_logs alter column log drop not null;

drop function if exists public.api_send_log(uuid, text, jsonb, text, text);
create or replace function public.api_send_log(p_user uuid, p_app text, p_device jsonb, p_note text,
                                               p_log_path text, p_log_url text)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  insert into public.app_logs (user_id, app, device, note, log_path, log_url)
  values (p_user, left(p_app, 60), p_device, left(p_note, 300), p_log_path, p_log_url);
  return jsonb_build_object('ok', true);
end $$;

-- The edge function asks first, before it uploads anything.
create or replace function public.api_can_send_log(p_user uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select (select count(*) from public.app_logs
           where user_id = p_user and created_at > now() - interval '24 hours')
         < private.setting_int('logs_per_day')
$$;

revoke execute on function public.api_send_log(uuid, text, jsonb, text, text, text) from public, anon, authenticated;
revoke execute on function public.api_can_send_log(uuid) from public, anon, authenticated;
grant  execute on function public.api_send_log(uuid, text, jsonb, text, text, text) to service_role;
grant  execute on function public.api_can_send_log(uuid) to service_role;

-- ---------- Test account: also clear today's counters; fixture names start at score 0 ----------
create or replace function public.api_test_cleanup(p_user uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if not private.is_test_user(p_user) then return jsonb_build_object('error', 'forbidden'); end if;
  delete from public.name_votes where user_id = p_user;
  delete from public.best_choices where user_id = p_user;
  delete from public.names where submitted_by = p_user;
  delete from public.spam_reports where reporter_id = p_user;
  delete from public.blocks where user_id = p_user;
  delete from public.search_log where searcher = p_user;
  delete from public.call_seen where user_id = p_user;
  update public.profiles set usage_day = null, searches_today = 0, extra_today = 0, ads_today = 0
   where user_id = p_user;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.api_test_fixture(p_user uuid, p_numbers jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  n    jsonb;
  v_id bigint;
begin
  if not private.is_test_user(p_user) then return jsonb_build_object('error', 'forbidden'); end if;
  for n in select * from jsonb_array_elements(p_numbers) loop
    v_id := private.ensure_number(n->>'hash', 'EG');
    case n->>'role'
      when 'spam' then
        update public.phone_numbers set spam_score = 85, spam_at = null, spam_reason = 'sales', owner_type = 'unknown',
               best_name = null, confidence = 'unconfirmed', offline_hash = n->>'offline' where id = v_id;
      when 'suspicious' then
        update public.phone_numbers set spam_score = 40, spam_at = null, spam_reason = 'harassment', owner_type = 'unknown',
               best_name = null, confidence = 'unconfirmed', offline_hash = n->>'offline' where id = v_id;
      when 'business' then
        update public.phone_numbers set spam_score = 0, spam_at = null, spam_reason = null, owner_type = 'business',
               best_name = 'مطعم الاختبار', confidence = 'verified' where id = v_id;
      when 'unconfirmed' then
        update public.phone_numbers set spam_score = 0, spam_at = null, spam_reason = null, owner_type = 'unknown',
               best_name = null, confidence = 'unconfirmed' where id = v_id;
        insert into public.names (number_id, name, name_norm, source, submitted_by, status)
        values (v_id, 'اسم مقترح للاختبار', private.norm_name('اسم مقترح للاختبار'), 'user_label', null, 'pending')
        on conflict (number_id, name_norm) do update set status = 'pending', score = 0, best = 0, rewarded = false;
      else
        update public.phone_numbers set spam_score = 0, spam_at = null, spam_reason = null, owner_type = 'unknown',
               best_name = null, confidence = 'unconfirmed' where id = v_id;
        delete from public.names where number_id = v_id;
    end case;
  end loop;
  return jsonb_build_object('ok', true);
end $$;

-- Names already on the server take their status from the new scores.
select private.recalc_names(id) from public.phone_numbers;

-- ---------- Daily clean-up (pg_cron, 03:00 Cairo) ----------
create or replace function private.daily_cleanup()
returns jsonb language plpgsql set search_path = '' as $$
declare
  v_seen int; v_votes int; v_best int; v_reports int; v_searches int; v_stats int; v_numbers int;
  v_keep int := private.setting_int('empty_number_keep_days');
begin
  delete from public.call_seen
   where last_at < now() - make_interval(hours => private.setting_int('call_seen_keep_hours'));
  get diagnostics v_seen = row_count;

  delete from public.name_votes
   where created_at < now() - make_interval(days => private.setting_int('vote_keep_days'));
  get diagnostics v_votes = row_count;

  delete from public.best_choices
   where created_at < now() - make_interval(days => private.setting_int('vote_keep_days'));
  get diagnostics v_best = row_count;

  delete from public.spam_reports
   where created_at < now() - make_interval(days => private.setting_int('spam_report_days'));
  get diagnostics v_reports = row_count;

  delete from public.search_log
   where created_at < now() - make_interval(days => private.setting_int('who_searched_days'));
  get diagnostics v_searches = row_count;

  delete from public.daily_stats
   where day <= current_date - private.setting_int('call_stats_keep_days');
  get diagnostics v_stats = row_count;

  -- 53: numbers with nothing on them and no calls for v_keep days.
  delete from public.phone_numbers pn
   where pn.owner_user_id is null and pn.business_id is null and pn.owner_type = 'unknown'
     and pn.best_name is null and not pn.removed
     and private.spam_now(pn.spam_score, pn.spam_at) = 0
     and pn.created_at < now() - make_interval(days => v_keep)
     and not exists (select 1 from public.names n where n.number_id = pn.id)
     and not exists (select 1 from public.spam_reports r where r.number_id = pn.id)
     and not exists (select 1 from public.blocks b where b.number_id = pn.id)
     and not exists (select 1 from public.disputes d where d.number_id = pn.id)
     and not exists (select 1 from public.daily_stats s
                      where s.number_id = pn.id and s.day > current_date - v_keep);
  get diagnostics v_numbers = row_count;

  perform private.purge_logs();

  return jsonb_build_object('call_seen', v_seen, 'votes', v_votes, 'best', v_best,
           'reports', v_reports, 'search_log', v_searches, 'daily_stats', v_stats,
           'empty_numbers', v_numbers);
end $$;

revoke execute on function private.daily_cleanup() from public, anon, authenticated;

create extension if not exists pg_cron with schema pg_catalog;
select cron.unschedule(jobid) from cron.job where jobname = 'callerreveal-daily-cleanup';
select cron.schedule('callerreveal-daily-cleanup', '0 1 * * *', 'select private.daily_cleanup()');
