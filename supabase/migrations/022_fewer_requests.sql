-- 022: notes 55, 57, 58.
--  55  "calls a day" is a running score on the number (two fields), not a row a day
--  57  fewer requests: the phone answers recent callers itself and sends what happened
--      (calls, 👍 / 👎) in one batch every few hours; replies carry the points balance
--  58  the daily file on the phone has spam numbers and business names, sent as changes
-- Every period is a setting in app_settings.

-- ---------- Settings ----------
insert into public.app_settings (key, value, description) values
  ('cache_caller_hours',     '24', 'A number that called within this many hours is shown from the phone, without the server'),
  ('me_refresh_hours',       '6',  'The app refreshes the account (points, limits) at most every this many hours, unless pulled'),
  ('batch_send_hours',       '6',  'The phone sends calls and 👍 / 👎 it collected every this many hours (or when the app opens)'),
  ('batch_calls_daily_max',  '50', 'Most calls a phone may report in a day (against cheating on vote weight)'),
  ('offline_list_full_days', '7',  'The phone downloads the whole spam / business file every this many days; changes only in between')
on conflict (key) do nothing;

update public.app_settings set value = '48' where key = 'call_seen_keep_hours';
update public.app_settings set value = '100000' where key = 'offline_list_max';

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
      when 'call_seen_keep_hours'    then 48
      when 'vote_keep_days'          then 30
      when 'name_score_max'          then 20
      when 'empty_number_keep_days'  then 30
      when 'logs_keep_days'          then 30
      when 'cache_caller_hours'      then 24
      when 'me_refresh_hours'        then 6
      when 'batch_send_hours'        then 6
      when 'batch_calls_daily_max'   then 50
      when 'offline_list_full_days'  then 7
      when 'offline_list_refresh_hours' then 24
      when 'offline_list_max'        then 100000
      when 'offline_min_score'       then 25
    end)
$$;

-- ---------- 55: calls score on the number ----------
-- calls_score: every call adds 1, and it shrinks by 1/30 for every day that passes.
-- A number that calls r times a day settles near 30 r, so the average is about score / 30.
alter table public.phone_numbers
  add column if not exists calls_score real,
  add column if not exists calls_day   date;

update public.phone_numbers pn
   set calls_score = s.score, calls_day = current_date
  from (select number_id, sum(lookups * power(29.0 / 30, current_date - day))::real as score
          from public.daily_stats group by number_id) s
 where s.number_id = pn.id;

-- Count one call (p_day may be an earlier day, from a batch the phone sent late).
create or replace function private.count_call(p_id bigint, p_day date)
returns void language sql set search_path = '' as $$
  update public.phone_numbers
     set calls_score = case
           when calls_day is null or p_day >= calls_day
             then coalesce(calls_score, 0) * power(29.0 / 30, coalesce(p_day - calls_day, 0)) + 1
           else calls_score + power(29.0 / 30, calls_day - p_day)
         end,
         calls_day = greatest(coalesce(calls_day, p_day), p_day)
   where id = p_id;
$$;

-- Calls a day: today's score divided by what one call a day would have built up since the
-- number was first seen (30 after a long time, less for a new number).
create or replace function private.avg_calls(p_id bigint)
returns numeric language sql stable set search_path = '' as $$
  select case when pn.calls_score is null or pn.calls_day is null then 0
         else round((pn.calls_score * power(29.0 / 30, current_date - pn.calls_day)
                     / greatest(1.0, 30 * (1 - power(29.0 / 30, current_date - pn.created_at::date + 1))))::numeric, 1)
         end
    from public.phone_numbers pn where pn.id = p_id
$$;

-- ---------- 57: the phone reports calls and 👍 / 👎 in a batch ----------
alter table public.profiles add column if not exists sync_calls_today int not null default 0;

create or replace function private.touch_usage(p_user uuid)
returns void language sql set search_path = '' as $$
  update public.profiles
     set usage_day = current_date, searches_today = 0, extra_today = 0, ads_today = 0, sync_calls_today = 0
   where user_id = p_user and usage_day is distinct from current_date;
$$;

-- p_events: [{"kind": "call", "hash": "...", "at": "2026-12-17T20:15:00Z"},
--            {"kind": "vote", "hash": "...", "name_id": 12, "vote": "correct", "at": "..."}]
create or replace function public.api_cid_sync(p_token_hash text, p_events jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_user  uuid;
  e       jsonb;
  v_id    bigint;
  v_at    timestamptz;
  v_calls int := 0;
  v_votes int := 0;
  v_max   int := private.setting_int('batch_calls_daily_max');
  v_keep  int := private.setting_int('call_seen_keep_hours');
begin
  update public.device_tokens set last_used = now()
   where token_hash = p_token_hash returning user_id into v_user;
  if v_user is null then return jsonb_build_object('error', 'not_signed_in'); end if;
  if jsonb_typeof(p_events) <> 'array' then return jsonb_build_object('error', 'bad_request'); end if;
  perform private.touch_usage(v_user);

  -- Calls first, so a 👍 / 👎 after the call gets the weight of a real call.
  for e in select * from jsonb_array_elements(p_events) where value->>'kind' = 'call' limit 200 loop
    begin
      v_at := least(now(), coalesce((e->>'at')::timestamptz, now()));
    exception when others then
      v_at := now();
    end;
    continue when v_at < now() - make_interval(hours => v_keep);
    exit when (select sync_calls_today from public.profiles where user_id = v_user) >= v_max;
    continue when coalesce(e->>'hash', '') !~ '^[0-9a-f]{64}$';
    v_id := private.ensure_number(e->>'hash', 'EG');
    perform private.count_call(v_id, (v_at at time zone 'UTC')::date);
    insert into public.call_seen (user_id, number_id, last_at) values (v_user, v_id, v_at)
    on conflict (user_id, number_id) do update set last_at = greatest(public.call_seen.last_at, excluded.last_at);
    update public.profiles set sync_calls_today = sync_calls_today + 1 where user_id = v_user;
    v_calls := v_calls + 1;
  end loop;

  for e in select * from jsonb_array_elements(p_events) where value->>'kind' = 'vote' limit 100 loop
    continue when coalesce(e->>'vote', '') not in ('correct', 'wrong');
    continue when not exists (select 1 from public.names n
                                join public.phone_numbers pn on pn.id = n.number_id
                               where n.id = (e->>'name_id')::bigint and pn.number_hash = e->>'hash');
    perform public.api_vote_name(v_user, (e->>'name_id')::bigint, e->>'vote');
    v_votes := v_votes + 1;
  end loop;

  return jsonb_build_object('ok', true, 'calls', v_calls, 'votes', v_votes,
           'points', (select points from public.profiles where user_id = v_user));
end $$;

revoke execute on function public.api_cid_sync(text, jsonb) from public, anon, authenticated;
grant  execute on function public.api_cid_sync(text, jsonb) to service_role;

-- ---------- Lookups count the call on the number; replies carry the points balance ----------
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
    perform private.count_call(v_id, current_date);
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
    'points',      (select p.points from public.profiles p where p.user_id = p_user),
    'has_data',    pn.best_name is not null
                   or coalesce(pn.calls_score, 0) > 0
                   or exists (select 1 from public.names n where n.number_id = pn.id and n.status <> 'hidden')
                   or exists (select 1 from public.spam_reports r where r.number_id = pn.id))
  from public.phone_numbers pn where pn.id = p_id
$$;

-- The app keeps these on the phone (with the account, refreshed every me_refresh_hours).
create or replace function public.api_app_info()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'ads_daily_limit', private.setting_int('ads_daily_limit'),
    'points_per_confirm', (select coalesce(sum(amount), 0) from public.reward_rules
                            where event = 'name_confirmed' and active and every_n = 1),
    'prices', jsonb_build_object(
      'pro_monthly', coalesce(private.setting_text('price_pro_monthly'), ''),
      'pro_yearly', coalesce(private.setting_text('price_pro_yearly'), ''),
      'family_monthly', coalesce(private.setting_text('price_family_monthly'), ''),
      'family_yearly', coalesce(private.setting_text('price_family_yearly'), '')),
    'timing', jsonb_build_object(
      'cache_caller_hours', private.setting_int('cache_caller_hours'),
      'me_refresh_hours', private.setting_int('me_refresh_hours'),
      'batch_send_hours', private.setting_int('batch_send_hours'),
      'offline_list_refresh_hours', private.setting_int('offline_list_refresh_hours')))
$$;

-- ---------- 58: the file on the phone: spam numbers and business names, as changes ----------
drop function if exists public.api_offline_list();
create or replace function public.api_offline_list(p_since timestamptz default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_full boolean := p_since is null
                    or p_since < now() - make_interval(days => private.setting_int('offline_list_full_days'));
  v_min  int := private.setting_int('offline_min_score');
begin
  return jsonb_build_object(
    'refresh_hours', private.setting_int('offline_list_refresh_hours'),
    'full', v_full,
    'now', now(),
    -- [short hash, spam score, reports, reason, business name]
    'items', coalesce((
      select jsonb_agg(jsonb_build_array(x.offline_hash, x.score, x.reports, x.spam_reason, x.name))
        from (
          select pn.offline_hash, private.spam_now(pn.spam_score, pn.spam_at) as score,
                 coalesce(pn.spam_reason, '') as spam_reason,
                 (select count(*) from public.spam_reports r
                   where r.number_id = pn.id and r.reason <> 'safe') as reports,
                 case when pn.owner_type = 'business' then pn.best_name end as name
            from public.phone_numbers pn
           where pn.offline_hash is not null and not pn.removed
             and (private.spam_now(pn.spam_score, pn.spam_at) >= v_min
                  or (pn.owner_type = 'business' and pn.best_name is not null))
             and (v_full or pn.updated_at > p_since)
           order by (pn.owner_type = 'business') desc, 2 desc
           limit private.setting_int('offline_list_max')
        ) x), '[]'::jsonb),
    -- Numbers that left the file since p_since (only when sending changes).
    'removed', case when v_full then '[]'::jsonb else coalesce((
      select jsonb_agg(pn.offline_hash)
        from public.phone_numbers pn
       where pn.offline_hash is not null and pn.updated_at > p_since
         and (pn.removed or not (private.spam_now(pn.spam_score, pn.spam_at) >= v_min
                                 or (pn.owner_type = 'business' and pn.best_name is not null)))), '[]'::jsonb) end);
end $$;

revoke execute on function public.api_offline_list(timestamptz) from public, anon, authenticated;
grant  execute on function public.api_offline_list(timestamptz) to service_role;

-- ---------- Daily clean-up without the per-day table ----------
create or replace function private.daily_cleanup()
returns jsonb language plpgsql set search_path = '' as $$
declare
  v_seen int; v_votes int; v_best int; v_reports int; v_searches int; v_numbers int;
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

  -- 53: numbers with nothing on them and no calls for v_keep days.
  delete from public.phone_numbers pn
   where pn.owner_user_id is null and pn.business_id is null and pn.owner_type = 'unknown'
     and pn.best_name is null and not pn.removed
     and private.spam_now(pn.spam_score, pn.spam_at) = 0
     and pn.created_at < now() - make_interval(days => v_keep)
     and (pn.calls_day is null or pn.calls_day <= current_date - v_keep)
     and not exists (select 1 from public.names n where n.number_id = pn.id)
     and not exists (select 1 from public.spam_reports r where r.number_id = pn.id)
     and not exists (select 1 from public.blocks b where b.number_id = pn.id)
     and not exists (select 1 from public.disputes d where d.number_id = pn.id);
  get diagnostics v_numbers = row_count;

  perform private.purge_logs();

  return jsonb_build_object('call_seen', v_seen, 'votes', v_votes, 'best', v_best,
           'reports', v_reports, 'search_log', v_searches, 'empty_numbers', v_numbers);
end $$;

revoke execute on function private.daily_cleanup() from public, anon, authenticated;

drop function if exists private.trim_daily_stats();
drop table if exists public.daily_stats;
