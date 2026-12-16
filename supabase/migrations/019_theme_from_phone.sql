-- 019: the app follows the phone's dark/light setting (the user can change it in the app),
-- so the server no longer sets the look.
delete from public.app_settings where key = 'app_theme';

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
      'family_yearly', coalesce(private.setting_text('price_family_yearly'), '')))
$$;
