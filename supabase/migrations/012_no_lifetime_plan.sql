-- 012: Pro is monthly or yearly only (no lifetime plan).
alter table public.subscriptions drop constraint if exists subscriptions_plan_check;
alter table public.subscriptions add constraint subscriptions_plan_check check (plan in ('monthly', 'yearly'));

create or replace function private.pro_plan(p_user uuid)
returns text language sql stable set search_path = '' as $$
  select plan from public.subscriptions
   where user_id = p_user and status = 'active'
     and (expires_at is null or expires_at > now())
   order by case plan when 'yearly' then 0 else 1 end
   limit 1
$$;
