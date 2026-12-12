-- Invite screen gets reward rules as data (every_n, type, amount) instead of the
-- English description, so the app can show them in Arabic whatever the admin sets.
create or replace function private.referral_status(p_user uuid)
returns jsonb language sql stable set search_path = '' as $$
  select jsonb_build_object(
    'code',      p.referral_code,
    'joined',    p.referrals,
    'points',    p.points,
    'link',      private.setting_text('invite_link'),
    'next_reward_in', (select min(r.every_n - p.referrals % r.every_n)
                         from public.reward_rules r
                        where r.event = 'referral' and r.active and r.every_n > 1),
    'rewards',   (select coalesce(jsonb_agg(jsonb_build_object(
                           'every_n', r.every_n, 'type', r.reward_type, 'amount', r.amount)
                         order by r.every_n, r.id), '[]'::jsonb)
                    from public.reward_rules r where r.event = 'referral' and r.active),
    'referred_by_set', p.referred_by is not null)
  from public.profiles p where p.user_id = p_user
$$;
