-- 013: Pro Family. Two tiers (pro, family), each monthly or yearly.
-- A family owner shares a code; up to family_max_members people (owner included) get Pro.

insert into public.app_settings (key, value, description) values
  ('family_max_members', '4', 'People in one Pro Family, including the owner')
on conflict (key) do nothing;

alter table public.subscriptions add column if not exists tier text not null default 'pro';
alter table public.subscriptions drop constraint if exists subscriptions_tier_check;
alter table public.subscriptions add constraint subscriptions_tier_check check (tier in ('pro', 'family'));

create table if not exists public.family_members (
  owner_id   uuid not null references auth.users(id) on delete cascade,
  member_id  uuid not null unique references auth.users(id) on delete cascade,
  joined_at  timestamptz not null default now(),
  primary key (owner_id, member_id),
  check (owner_id <> member_id)
);
alter table public.family_members enable row level security;
revoke all on public.family_members from anon, authenticated;
grant all on public.family_members to service_role;

alter table public.profiles add column if not exists family_code text unique;

-- The active subscription a user pays for (own).
create or replace function private.own_subscription(p_user uuid)
returns public.subscriptions language sql stable set search_path = '' as $$
  select * from public.subscriptions
   where user_id = p_user and status = 'active'
     and (expires_at is null or expires_at > now())
   order by case tier when 'family' then 0 else 1 end, case plan when 'yearly' then 0 else 1 end
   limit 1
$$;

-- Pro if I pay, or if I'm in the family of someone with an active family plan.
create or replace function private.pro_plan(p_user uuid)
returns text language sql stable set search_path = '' as $$
  select coalesce(
    (select s.plan from private.own_subscription(p_user) s where s.id is not null),
    (select s.plan from public.family_members f
       cross join lateral private.own_subscription(f.owner_id) s
      where f.member_id = p_user and s.tier = 'family'
      limit 1))
$$;

create or replace function public.api_family_status(p_user uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_sub  public.subscriptions;
  v_code text;
  v_owner uuid;
begin
  select * into v_sub from private.own_subscription(p_user);
  if v_sub.id is not null and v_sub.tier = 'family' then
    select family_code into v_code from public.profiles where user_id = p_user;
    if v_code is null then
      loop
        v_code := 'F' || private.new_referral_code();
        exit when not exists (select 1 from public.profiles where family_code = v_code);
      end loop;
      update public.profiles set family_code = v_code where user_id = p_user;
    end if;
    return jsonb_build_object(
      'role', 'owner', 'code', v_code, 'plan', v_sub.plan,
      'max', private.setting_int('family_max_members'),
      'members', coalesce((select jsonb_agg(jsonb_build_object(
                    'user_id', f.member_id, 'name', p.display_name, 'joined_at', f.joined_at)
                    order by f.joined_at)
                  from public.family_members f left join public.profiles p on p.user_id = f.member_id
                  where f.owner_id = p_user), '[]'::jsonb));
  end if;

  select owner_id into v_owner from public.family_members where member_id = p_user;
  if v_owner is not null then
    return jsonb_build_object(
      'role', 'member',
      'owner_name', (select display_name from public.profiles where user_id = v_owner),
      'active', (select tier = 'family' from private.own_subscription(v_owner)));
  end if;
  return jsonb_build_object('role', 'none', 'max', private.setting_int('family_max_members'));
end $$;

create or replace function public.api_family_join(p_user uuid, p_code text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_owner uuid;
  v_sub   public.subscriptions;
begin
  select user_id into v_owner from public.profiles where family_code = upper(btrim(coalesce(p_code, '')));
  if v_owner is null then return jsonb_build_object('error', 'bad_family_code'); end if;
  if v_owner = p_user then return jsonb_build_object('error', 'bad_family_code'); end if;
  select * into v_sub from private.own_subscription(v_owner);
  if v_sub.id is null or v_sub.tier <> 'family' then return jsonb_build_object('error', 'family_inactive'); end if;
  if exists (select 1 from public.family_members where member_id = p_user) then
    return jsonb_build_object('error', 'already_in_family');
  end if;
  -- owner counts as one of the members
  if (select count(*) from public.family_members where owner_id = v_owner) + 1
     >= private.setting_int('family_max_members') then
    return jsonb_build_object('error', 'family_full');
  end if;
  insert into public.family_members (owner_id, member_id) values (v_owner, p_user);
  return jsonb_build_object('ok', true,
           'owner_name', (select display_name from public.profiles where user_id = v_owner));
end $$;

create or replace function public.api_family_leave(p_user uuid)
returns jsonb language sql security definer set search_path = '' as $$
  delete from public.family_members where member_id = p_user;
  select jsonb_build_object('ok', true);
$$;

create or replace function public.api_family_remove(p_owner uuid, p_member uuid)
returns jsonb language sql security definer set search_path = '' as $$
  delete from public.family_members where owner_id = p_owner and member_id = p_member;
  select jsonb_build_object('ok', true);
$$;

revoke execute on function private.own_subscription(uuid)           from public, anon, authenticated;
revoke execute on function public.api_family_status(uuid)           from public, anon, authenticated;
revoke execute on function public.api_family_join(uuid, text)       from public, anon, authenticated;
revoke execute on function public.api_family_leave(uuid)            from public, anon, authenticated;
revoke execute on function public.api_family_remove(uuid, uuid)     from public, anon, authenticated;
grant  execute on function public.api_family_status(uuid)           to service_role;
grant  execute on function public.api_family_join(uuid, text)       to service_role;
grant  execute on function public.api_family_leave(uuid)            to service_role;
grant  execute on function public.api_family_remove(uuid, uuid)     to service_role;

-- Open a number from the caller card ("add the name"): show it without counting a search or a call.
create or replace function public.api_view(p_user uuid, p_hash text, p_country text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_id bigint := private.ensure_number(p_hash, p_country);
begin
  return private.number_summary(v_id, p_user);
end $$;
revoke execute on function public.api_view(uuid, text, text) from public, anon, authenticated;
grant  execute on function public.api_view(uuid, text, text) to service_role;
