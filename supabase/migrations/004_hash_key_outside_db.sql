-- Move the phone-number hashing key out of the database.
-- The 'api' Edge Function now computes HMAC-SHA256(NUMBER_HASH_KEY, +E164) and passes
-- only the hash. A copy of the database alone can no longer be matched to numbers.
--
-- Old hashes can't be recomputed (the numbers themselves were never stored), so all
-- number data from testing is cleared. User accounts and profiles stay; each user's
-- own number is re-registered automatically the next time the app opens (api_me).

drop function if exists public.api_me(uuid);
drop function if exists public.api_set_profile(uuid, text, text);
drop function if exists public.api_lookup(uuid, text, boolean);
drop function if exists public.api_report(uuid, text, text, text);
drop function if exists public.api_suggest_label(uuid, text, text);
drop function if exists private.ensure_number(text);
drop function if exists private.hash_number(text);
drop table if exists private.app_secret;

delete from public.phone_numbers;  -- cascades to names, spam_reports, daily_stats, disputes

-- ---------- Helpers ----------
create or replace function private.ensure_number(p_hash text, p_country text)
returns bigint language plpgsql set search_path = '' as $$
declare
  v_id bigint;
begin
  if p_hash !~ '^[0-9a-f]{64}$' then
    raise exception 'invalid number hash';
  end if;
  insert into public.phone_numbers (number_hash, country_code)
  values (p_hash, coalesce(p_country, 'XX'))
  on conflict (number_hash) do nothing;
  select id into v_id from public.phone_numbers where number_hash = p_hash;
  return v_id;
end $$;

-- Put a user's chosen name on their own number; returns the confidence level.
create or replace function private.claim_number(p_user uuid, p_id bigint, p_name text)
returns text language plpgsql set search_path = '' as $$
declare
  v_conf text;
begin
  -- "Owner, confirmed" when at least 2 other users already call the number the same.
  v_conf := case when (select count(*) from public.names
                        where number_id = p_id and source = 'user_label'
                          and status <> 'hidden'
                          and name_norm = private.norm_name(p_name)) >= 2
                 then 'owner_confirmed' else 'owner' end;

  update public.phone_numbers
     set owner_type = 'person', owner_user_id = p_user,
         best_name = p_name, confidence = v_conf
   where id = p_id and owner_type <> 'business';

  insert into public.names (number_id, name, name_norm, source, submitted_by, status)
  values (p_id, p_name, private.norm_name(p_name), 'owner', p_user, 'approved')
  on conflict (number_id, submitted_by) do update
    set name = excluded.name, name_norm = excluded.name_norm,
        source = 'owner', status = 'approved';

  return v_conf;
end $$;

-- ---------- API: who am I (also re-registers my own number if missing) ----------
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
    'display_name', v_profile.display_name,
    'searches_left', 10 + coalesce(v_profile.bonus_searches, 0) - coalesce(v_used, 0));
end $$;

-- ---------- API: set my name and claim my own number ----------
create or replace function public.api_set_profile(p_user uuid, p_own_hash text, p_country text, p_name text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_name  text := btrim(regexp_replace(coalesce(p_name, ''), '\s+', ' ', 'g'));
  v_err   text := private.check_name(p_name);
  v_old   public.profiles;
  v_conf  text;
begin
  if v_err is not null then return jsonb_build_object('error', v_err); end if;

  select * into v_old from public.profiles where user_id = p_user;
  if found and v_old.display_name <> v_name
     and v_old.name_changed_at > now() - interval '30 days' then
    return jsonb_build_object('error', 'change_limit',
                              'next_change', v_old.name_changed_at + interval '30 days');
  end if;

  insert into public.profiles (user_id, display_name)
  values (p_user, v_name)
  on conflict (user_id) do update
    set display_name    = excluded.display_name,
        name_changed_at = case when public.profiles.display_name <> excluded.display_name
                               then now() else public.profiles.name_changed_at end;

  v_conf := private.claim_number(p_user, private.ensure_number(p_own_hash, p_country), v_name);

  return jsonb_build_object('ok', true, 'display_name', v_name, 'confidence', v_conf);
end $$;

-- ---------- API: look up a number ----------
-- p_manual = true for searches typed by the user (limited); false for incoming-call lookups.
create or replace function public.api_lookup(p_user uuid, p_hash text, p_country text, p_manual boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_id    bigint;
  v_row   public.phone_numbers;
  v_limit int;
  v_used  int;
begin
  if p_manual then
    select 10 + coalesce((select bonus_searches from public.profiles where user_id = p_user), 0)
      into v_limit;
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

  select * into v_row from public.phone_numbers where id = v_id;
  if v_row.removed then
    return jsonb_build_object('removed', true);
  end if;

  return jsonb_build_object(
    'best_name',   v_row.best_name,
    'confidence',  v_row.confidence,
    'spam_score',  v_row.spam_score,
    'spam_reason', v_row.spam_reason,
    'is_mine',     v_row.owner_user_id = p_user,
    'other_names', coalesce((
        select jsonb_agg(x.name) from (
          select name from public.names
           where number_id = v_id and status = 'approved'
             and name is distinct from v_row.best_name
           order by created_at desc limit 5) x), '[]'::jsonb),
    'spam_reports', (select count(*) from public.spam_reports
                      where number_id = v_id and reason <> 'safe'),
    'avg_calls_per_day', (select round(coalesce(sum(lookups), 0) / 30.0, 1)
                            from public.daily_stats
                           where number_id = v_id and day > current_date - 30),
    'searches_left', case when p_manual then v_limit - v_used end);
end $$;

-- ---------- API: report spam (or mark a call as useful with reason 'safe') ----------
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

  insert into public.spam_reports (number_id, reporter_id, reason, note)
  values (v_id, p_user, p_reason, left(p_note, 200))
  on conflict (number_id, reporter_id) do update
    set reason = excluded.reason, note = excluded.note, created_at = now();

  perform private.recalc_spam(v_id);

  return jsonb_build_object('ok', true,
    'spam_score', (select spam_score from public.phone_numbers where id = v_id));
end $$;

-- ---------- API: suggest a name for someone else's number ----------
-- Hidden until 3 different users agree; then approved, and each of them gets +5 daily searches (max 50).
create or replace function public.api_suggest_label(p_user uuid, p_hash text, p_country text, p_label text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_label text := btrim(regexp_replace(coalesce(p_label, ''), '\s+', ' ', 'g'));
  v_norm  text := private.norm_name(p_label);
  v_err   text := private.check_name(p_label);
  v_id    bigint;
  v_row   public.phone_numbers;
  v_agree int;
begin
  if v_err is not null then return jsonb_build_object('error', v_err); end if;

  v_id := private.ensure_number(p_hash, p_country);
  select * into v_row from public.phone_numbers where id = v_id;
  if v_row.owner_user_id = p_user then
    return jsonb_build_object('error', 'own_number');
  end if;

  insert into public.names (number_id, name, name_norm, source, submitted_by, status)
  values (v_id, v_label, v_norm, 'user_label', p_user, 'pending')
  on conflict (number_id, submitted_by) do update
    set name = excluded.name, name_norm = excluded.name_norm,
        status = 'pending', created_at = now();

  select count(distinct submitted_by) into v_agree
    from public.names
   where number_id = v_id and source = 'user_label'
     and status <> 'hidden' and name_norm = v_norm;

  if v_agree >= 3 then
    update public.profiles p
       set bonus_searches = least(50, p.bonus_searches + 5)
     where p.user_id in (select submitted_by from public.names
                          where number_id = v_id and source = 'user_label'
                            and status = 'pending' and name_norm = v_norm);

    update public.names set status = 'approved'
     where number_id = v_id and source = 'user_label'
       and status = 'pending' and name_norm = v_norm;

    if v_row.owner_type = 'unknown' then
      update public.phone_numbers
         set best_name = v_label, confidence = 'likely'
       where id = v_id and confidence in ('unconfirmed', 'likely');
    elsif v_row.owner_type = 'person'
          and private.norm_name(v_row.best_name) = v_norm then
      update public.phone_numbers set confidence = 'owner_confirmed'
       where id = v_id and confidence = 'owner';
    end if;
  end if;

  return jsonb_build_object('ok', true, 'agreeing_users', v_agree, 'approved', v_agree >= 3);
end $$;

-- ---------- Only the Edge Function (service_role) may call these ----------
revoke execute on function public.api_me(uuid, text, text)                        from public, anon, authenticated;
revoke execute on function public.api_set_profile(uuid, text, text, text)         from public, anon, authenticated;
revoke execute on function public.api_lookup(uuid, text, text, boolean)           from public, anon, authenticated;
revoke execute on function public.api_report(uuid, text, text, text, text)        from public, anon, authenticated;
revoke execute on function public.api_suggest_label(uuid, text, text, text)       from public, anon, authenticated;
grant  execute on function public.api_me(uuid, text, text)                        to service_role;
grant  execute on function public.api_set_profile(uuid, text, text, text)         to service_role;
grant  execute on function public.api_lookup(uuid, text, text, boolean)           to service_role;
grant  execute on function public.api_report(uuid, text, text, text, text)        to service_role;
grant  execute on function public.api_suggest_label(uuid, text, text, text)       to service_role;
