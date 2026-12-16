-- 018: subscription prices shown in the app (empty = "soon"), in Egyptian pounds.
insert into public.app_settings (key, value, description) values
  ('price_pro_monthly', '', 'Pro price per month (EGP); empty shows "soon"'),
  ('price_pro_yearly', '', 'Pro price per year (EGP); empty shows "soon"'),
  ('price_family_monthly', '', 'Pro Family price per month (EGP); empty shows "soon"'),
  ('price_family_yearly', '', 'Pro Family price per year (EGP); empty shows "soon"')
on conflict (key) do nothing;

create or replace function public.api_app_info()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'app_theme', coalesce(private.setting_text('app_theme'), 'dark'),
    'ads_daily_limit', private.setting_int('ads_daily_limit'),
    'points_per_confirm', (select coalesce(sum(amount), 0) from public.reward_rules
                            where event = 'name_confirmed' and active and every_n = 1),
    'prices', jsonb_build_object(
      'pro_monthly', coalesce(private.setting_text('price_pro_monthly'), ''),
      'pro_yearly', coalesce(private.setting_text('price_pro_yearly'), ''),
      'family_monthly', coalesce(private.setting_text('price_family_monthly'), ''),
      'family_yearly', coalesce(private.setting_text('price_family_yearly'), '')))
$$;
