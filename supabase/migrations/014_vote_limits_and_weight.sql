-- 014: at most N "correct" marks per person per number; votes from people who really
-- got a call from the number count more.

insert into public.app_settings (key, value, description) values
  ('max_correct_votes', '5', 'Names one person can mark correct (✓) on one number'),
  ('call_vote_weight',  '2', 'A vote counts this many times if the voter got a call from that number')
on conflict (key) do nothing;

-- Who got a call from which number (recorded by the caller ID lookup).
create table if not exists public.call_seen (
  user_id   uuid   not null references auth.users(id) on delete cascade,
  number_id bigint not null references public.phone_numbers(id) on delete cascade,
  last_at   timestamptz not null default now(),
  calls     int not null default 1,
  primary key (user_id, number_id)
);
alter table public.call_seen enable row level security;
revoke all on public.call_seen from anon, authenticated;
grant all on public.call_seen to service_role;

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
       select count(*) from public.name_votes v join public.names n on n.id = v.name_id
        where v.user_id = p_user and v.vote = 1 and n.number_id = v_number and v.name_id <> p_name_id
     ) >= v_max then
    return jsonb_build_object('error', 'too_many_correct', 'max', v_max);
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

-- recalc_names: weighted votes (a voter who got a call from the number counts call_vote_weight times).
do $m$
declare
  v_def text;
  v_old text := $o$           count(nv.user_id) filter (where nv.vote = 1)  as ok,
           count(nv.user_id) filter (where nv.vote = -1) as bad$o$;
  v_new text := $n$           coalesce(sum(case when nv.vote = 1 then
             case when exists (select 1 from public.call_seen cs
                                where cs.user_id = nv.user_id and cs.number_id = p_id)
                  then private.setting_int('call_vote_weight') else 1 end end), 0) as ok,
           coalesce(sum(case when nv.vote = -1 then
             case when exists (select 1 from public.call_seen cs
                                where cs.user_id = nv.user_id and cs.number_id = p_id)
                  then private.setting_int('call_vote_weight') else 1 end end), 0) as bad$n$;
begin
  select pg_get_functiondef('private.recalc_names(bigint)'::regprocedure) into v_def;
  if position(v_old in v_def) = 0 then
    raise exception 'recalc_names: vote count block not found';
  end if;
  execute replace(v_def, v_old, v_new);
end $m$;
