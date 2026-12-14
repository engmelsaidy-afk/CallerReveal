-- 010: everything is points.
--   reward_rules  = every way to EARN points (ads, friends, confirmed names, ...)
--   feature_costs = every feature that COSTS points (extra search, who searched me, ...)
--   app_settings  = limits (free searches per day, ads per day, ...)

-- ---------- Earning: points only ----------
delete from public.reward_rules where reward_type <> 'points';
alter table public.reward_rules drop constraint if exists reward_rules_reward_type_check;
alter table public.reward_rules add constraint reward_rules_reward_type_check check (reward_type = 'points');
alter table public.reward_rules drop constraint if exists reward_rules_event_check;

update public.reward_rules set amount = 1,  description = '1 point for each friend who joins'
 where event = 'referral' and every_n = 1;
update public.reward_rules set amount = 10, description = '10 extra points for every 10 friends who join'
 where event = 'referral' and every_n = 10;

insert into public.reward_rules (event, every_n, reward_type, amount, active, description)
select 'name_confirmed', 1, 'points', 2, true, '2 points for each name you helped confirm'
 where not exists (select 1 from public.reward_rules where event = 'name_confirmed');
insert into public.reward_rules (event, every_n, reward_type, amount, active, description)
select 'ad', 1, 'points', 1, true, '1 point for each rewarded ad watched to the end'
 where not exists (select 1 from public.reward_rules where event = 'ad');

-- Gives the points for an event and returns how many were given.
drop function if exists private.grant_rewards(uuid, text, integer);
create function private.grant_rewards(p_user uuid, p_event text, p_count integer)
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
    insert into public.points_ledger (user_id, delta, reason) values (p_user, v_total, p_event);
  end if;
  return v_total;
end $$;
revoke execute on function private.grant_rewards(uuid, text, integer) from public, anon, authenticated;

-- ---------- Spending: one row per feature ----------
create table if not exists public.feature_costs (
  feature     text primary key,
  points      int  not null check (points >= 0),
  description text
);
alter table public.feature_costs enable row level security;
revoke all on public.feature_costs from anon, authenticated;
grant all on public.feature_costs to service_role;

insert into public.feature_costs (feature, points, description) values
  ('extra_search', 1, 'One search after the free daily searches are used'),
  ('who_searched', 5, 'See who looked up my number (free for Pro)')
on conflict (feature) do update set points = excluded.points, description = excluded.description;

create or replace function private.feature_cost(p_feature text)
returns int language sql stable set search_path = '' as $$
  select coalesce((select points from public.feature_costs where feature = p_feature),
                  case p_feature when 'extra_search' then 1 when 'who_searched' then 5 else 1 end)
$$;
revoke execute on function private.feature_cost(text) from public, anon, authenticated;

-- ---------- Limits ----------
update public.app_settings set value = '20' where key = 'ads_daily_limit';
-- Old keys now replaced by the two tables above.
delete from public.app_settings
 where key in ('points_per_extra_search', 'points_who_searched', 'points_per_ad', 'bonus_searches_cap');

-- Free searches per day (app_settings.daily_search_limit) + searches bought with points today.
create or replace function private.daily_limit(p_user uuid)
returns integer language sql stable set search_path = '' as $$
  select case when private.has_feature(p_user, 'unlimited_search') then 1000000
         else private.setting_int('daily_search_limit')
            + coalesce((select extra from public.search_usage
                         where user_id = p_user and day = current_date), 0)
         end
$$;
update public.profiles set bonus_searches = 0 where bonus_searches <> 0;
comment on column public.profiles.bonus_searches is 'Not used since 010 (all rewards are points).';

-- ---------- Functions that earn / spend ----------
create or replace function public.api_buy_search(p_user uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_cost int := private.feature_cost('extra_search');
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

create or replace function public.api_who_searched(p_user uuid, p_own_hash text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_id   bigint;
  v_cost int := private.feature_cost('who_searched');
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

create or replace function public.api_ad_reward(p_user uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_views int;
  v_limit int := private.setting_int('ads_daily_limit');
  v_pts   int;
begin
  insert into public.ad_views (user_id, day, views) values (p_user, current_date, 1)
  on conflict (user_id, day) do update set views = public.ad_views.views + 1
  returning views into v_views;
  if v_views > v_limit then
    update public.ad_views set views = views - 1 where user_id = p_user and day = current_date;
    return jsonb_build_object('error', 'ads_limit', 'limit', v_limit);
  end if;
  v_pts := private.grant_rewards(p_user, 'ad',
             (select coalesce(sum(views), 0)::int from public.ad_views where user_id = p_user));
  return jsonb_build_object('ok', true, 'earned', v_pts,
           'points', (select points from public.profiles where user_id = p_user),
           'ads_left', v_limit - v_views);
end $$;

create or replace function public.api_ads_left(p_user uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'ads_left', greatest(0, private.setting_int('ads_daily_limit')
                     - coalesce((select views from public.ad_views
                                  where user_id = p_user and day = current_date), 0)),
    'points_per_ad', (select coalesce(sum(amount), 0) from public.reward_rules
                       where event = 'ad' and active and every_n = 1))
$$;

-- api_me: costs come from feature_costs (every feature, so new ones show up automatically).
do $m$
declare
  v_def text;
begin
  select pg_get_functiondef('public.api_me(uuid,text,text)'::regprocedure) into v_def;
  v_def := replace(v_def,
    $old$'costs',         jsonb_build_object(
                       'extra_search', private.setting_int('points_per_extra_search'),
                       'who_searched', private.setting_int('points_who_searched')),$old$,
    $new$'costs',         (select coalesce(jsonb_object_agg(feature, points), '{}'::jsonb)
                          from public.feature_costs),$new$);
  if position('feature_costs' in v_def) = 0 then
    raise exception 'api_me: costs block not found';
  end if;
  execute v_def;
end $m$;

revoke execute on function private.feature_cost(text) from public, anon, authenticated;
