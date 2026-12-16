-- 017: note 39 (average calls), note 41 (offline spam list), app theme setting.

insert into public.app_settings (key, value, description) values
  ('app_theme', 'dark', 'App look: dark, light or system (follow the phone)'),
  ('offline_list_max', '50000', 'Most numbers in the offline spam list kept on each phone'),
  ('offline_list_refresh_hours', '24', 'How often the phone downloads the offline spam list'),
  ('offline_min_score', '25', 'Lowest spam score for a number to be in the offline list'),
  ('call_stats_keep_days', '30', 'Days of per-number call counts kept (average calls)')
on conflict (key) do nothing;

-- Offline list: a short hash of the number that the phone can compute too
-- (sha256 of "cr-offline-v1:+E164", first 16 hex). Set only for numbers someone
-- reported as spam, never for ordinary numbers.
alter table public.phone_numbers add column if not exists offline_hash text;
create index if not exists phone_numbers_offline on public.phone_numbers (spam_score desc)
  where offline_hash is not null;

create or replace function public.api_set_offline_hash(p_hash text, p_offline text)
returns void language sql security definer set search_path = '' as $$
  update public.phone_numbers set offline_hash = p_offline
   where number_hash = p_hash and offline_hash is distinct from p_offline
     and p_offline ~ '^[0-9a-f]{16}$'
$$;

create or replace function public.api_offline_list()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'refresh_hours', private.setting_int('offline_list_refresh_hours'),
    'items', coalesce(jsonb_agg(jsonb_build_array(x.offline_hash, x.spam_score, x.reports, x.spam_reason)), '[]'::jsonb))
  from (
    select pn.offline_hash, pn.spam_score, coalesce(pn.spam_reason, '') as spam_reason,
           (select count(*) from public.spam_reports r
             where r.number_id = pn.id and r.reason <> 'safe'
               and r.created_at > now() - make_interval(days => private.setting_int('spam_report_days'))) as reports
      from public.phone_numbers pn
     where pn.offline_hash is not null
       and pn.spam_score >= private.setting_int('offline_min_score')
     order by pn.spam_score desc
     limit private.setting_int('offline_list_max')
  ) x
$$;

-- Note 39: average calls a day = calls in the last 30 days / days since first seen (max 30).
create or replace function private.avg_calls(p_id bigint)
returns numeric language sql stable set search_path = '' as $$
  select round(coalesce(sum(d.lookups), 0)::numeric
               / greatest(1, least(private.setting_int('call_stats_keep_days'),
                                   current_date - min(d.day) + 1)), 1)
    from public.daily_stats d
   where d.number_id = p_id
     and d.day > current_date - private.setting_int('call_stats_keep_days')
$$;

-- Old call counts are deleted (a few rows at a time, during lookups).
create or replace function private.trim_daily_stats()
returns void language sql set search_path = '' as $$
  delete from public.daily_stats where ctid in (
    select ctid from public.daily_stats
     where day <= current_date - private.setting_int('call_stats_keep_days')
     limit 200)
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
                      where r.number_id = pn.id and r.reason <> 'safe'
                        and r.created_at > now() - make_interval(days => private.setting_int('spam_report_days'))),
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

-- cid_lookup: same as before, plus trimming old call counts now and then.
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

  insert into public.call_seen (user_id, number_id)
  select v_user, pn.id from public.phone_numbers pn where pn.number_hash = p_hash
  on conflict (user_id, number_id) do update
    set last_at = now(), calls = public.call_seen.calls + 1;

  if random() < 0.02 then perform private.trim_daily_stats(); end if;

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

-- Values the app shows: theme, ads a day, points for a confirmed name.
create or replace function public.api_app_info()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'app_theme', coalesce(private.setting_text('app_theme'), 'dark'),
    'ads_daily_limit', private.setting_int('ads_daily_limit'),
    'points_per_confirm', (select coalesce(sum(amount), 0) from public.reward_rules
                            where event = 'name_confirmed' and active and every_n = 1))
$$;

revoke execute on function public.api_set_offline_hash(text, text) from public, anon, authenticated;
revoke execute on function public.api_offline_list()               from public, anon, authenticated;
revoke execute on function public.api_app_info()                   from public, anon, authenticated;
grant  execute on function public.api_set_offline_hash(text, text) to service_role;
grant  execute on function public.api_offline_list()               to service_role;
grant  execute on function public.api_app_info()                   to service_role;
