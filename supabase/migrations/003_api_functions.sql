-- CallerReveal: server logic called by the 'api' Edge Function.
-- Every public.api_* function is callable by service_role only (the Edge Function),
-- never directly by the app. Helpers and the hashing secret live in a private schema.

create schema if not exists private;
revoke all on schema private from public, anon, authenticated;

-- ---------- Secret used to hash phone numbers (generated inside the database) ----------
create table private.app_secret (
  id        int primary key default 1 check (id = 1),
  hmac_key  bytea not null
);
insert into private.app_secret (hmac_key) values (extensions.gen_random_bytes(32));

-- ---------- Helpers ----------
-- Normalise a name so spelling variants group together (Arabic letter forms, case, spaces, diacritics).
create or replace function private.norm_name(p text)
returns text language sql immutable set search_path = '' as $$
  select regexp_replace(
           regexp_replace(
             translate(lower(btrim(p)), 'أإآةىـ', 'اااهي'),
             '[ً-ْ]', '', 'g'),
           '\s+', ' ', 'g')
$$;

-- HMAC-SHA256 of an E.164 number, so the database never stores plain phone numbers.
create or replace function private.hash_number(p_e164 text)
returns text language sql stable set search_path = '' as $$
  select encode(
           extensions.hmac(convert_to(p_e164, 'UTF8'),
                           (select hmac_key from private.app_secret where id = 1),
                           'sha256'),
           'hex')
$$;

-- Find or create the row for a number; returns its id.
create or replace function private.ensure_number(p_e164 text)
returns bigint language plpgsql set search_path = '' as $$
declare
  v_hash text := private.hash_number(p_e164);
  v_id   bigint;
begin
  insert into public.phone_numbers (number_hash, country_code)
  values (v_hash, case when p_e164 like '+20%' then 'EG' else 'XX' end)
  on conflict (number_hash) do nothing;
  select id into v_id from public.phone_numbers where number_hash = v_hash;
  return v_id;
end $$;

-- Name rules: 2-40 characters, not only digits, no blocked words.
create or replace function private.check_name(p_name text)
returns text language plpgsql stable set search_path = '' as $$
declare
  v text := btrim(regexp_replace(coalesce(p_name, ''), '\s+', ' ', 'g'));
begin
  if char_length(v) < 2 or char_length(v) > 40 then return 'invalid_name'; end if;
  if v ~ '^[0-9٠-٩\s+()-]+$' then return 'invalid_name'; end if;
  if exists (select 1 from public.blocked_names b
             where position(b.term in private.norm_name(v)) > 0) then
    return 'blocked_name';
  end if;
  return null;
end $$;

-- Spam score: last 90 days, 12 points per net spam report, reason shown after 5 reports.
create or replace function private.recalc_spam(p_number_id bigint)
returns void language plpgsql set search_path = '' as $$
declare
  n_spam int; n_safe int; v_top text;
begin
  select count(*) filter (where reason <> 'safe'),
         count(*) filter (where reason = 'safe')
    into n_spam, n_safe
    from public.spam_reports
   where number_id = p_number_id and created_at > now() - interval '90 days';

  select reason into v_top
    from public.spam_reports
   where number_id = p_number_id and reason <> 'safe'
     and created_at > now() - interval '90 days'
   group by reason order by count(*) desc limit 1;

  update public.phone_numbers
     set spam_score  = least(100, greatest(0, (n_spam - n_safe) * 12)),
         spam_reason = case when n_spam >= 5 then v_top end
   where id = p_number_id;
end $$;

-- ---------- API: who am I ----------
create or replace function public.api_me(p_user uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_profile public.profiles;
  v_used int;
begin
  select * into v_profile from public.profiles where user_id = p_user;
  select searches into v_used from public.search_usage
   where user_id = p_user and day = current_date;
  return jsonb_build_object(
    'display_name', v_profile.display_name,
    'searches_left', 10 + coalesce(v_profile.bonus_searches, 0) - coalesce(v_used, 0));
end $$;

-- ---------- API: set my name and claim my own number ----------
create or replace function public.api_set_profile(p_user uuid, p_e164 text, p_name text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_name  text := btrim(regexp_replace(coalesce(p_name, ''), '\s+', ' ', 'g'));
  v_err   text := private.check_name(p_name);
  v_old   public.profiles;
  v_id    bigint;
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

  v_id := private.ensure_number(p_e164);

  -- "Owner, confirmed" when at least 2 other users already call the number the same.
  v_conf := case when (select count(*) from public.names
                        where number_id = v_id and source = 'user_label'
                          and status <> 'hidden'
                          and name_norm = private.norm_name(v_name)) >= 2
                 then 'owner_confirmed' else 'owner' end;

  update public.phone_numbers
     set owner_type = 'person', owner_user_id = p_user,
         best_name = v_name, confidence = v_conf
   where id = v_id and owner_type <> 'business';

  insert into public.names (number_id, name, name_norm, source, submitted_by, status)
  values (v_id, v_name, private.norm_name(v_name), 'owner', p_user, 'approved')
  on conflict (number_id, submitted_by) do update
    set name = excluded.name, name_norm = excluded.name_norm,
        source = 'owner', status = 'approved';

  return jsonb_build_object('ok', true, 'display_name', v_name, 'confidence', v_conf);
end $$;

-- ---------- API: look up a number ----------
-- p_manual = true for searches typed by the user (limited); false for incoming-call lookups.
create or replace function public.api_lookup(p_user uuid, p_e164 text, p_manual boolean)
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

  v_id := private.ensure_number(p_e164);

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
create or replace function public.api_report(p_user uuid, p_e164 text, p_reason text, p_note text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_id bigint;
begin
  if p_reason not in ('sales','fraud','harassment','robocall','other','safe') then
    return jsonb_build_object('error', 'invalid_reason');
  end if;

  v_id := private.ensure_number(p_e164);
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
create or replace function public.api_suggest_label(p_user uuid, p_e164 text, p_label text)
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

  v_id := private.ensure_number(p_e164);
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
    -- reward the users whose label is being confirmed now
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
revoke execute on function public.api_me(uuid)                              from public, anon, authenticated;
revoke execute on function public.api_set_profile(uuid, text, text)         from public, anon, authenticated;
revoke execute on function public.api_lookup(uuid, text, boolean)           from public, anon, authenticated;
revoke execute on function public.api_report(uuid, text, text, text)        from public, anon, authenticated;
revoke execute on function public.api_suggest_label(uuid, text, text)       from public, anon, authenticated;
grant  execute on function public.api_me(uuid)                              to service_role;
grant  execute on function public.api_set_profile(uuid, text, text)         to service_role;
grant  execute on function public.api_lookup(uuid, text, boolean)           to service_role;
grant  execute on function public.api_report(uuid, text, text, text)        to service_role;
grant  execute on function public.api_suggest_label(uuid, text, text)       to service_role;
