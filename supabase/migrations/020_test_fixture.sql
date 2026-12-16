-- 020: data for the full emulator test (run only when asked).
-- Only the test account (setting test_phone) may call these, and only for the
-- fake numbers +2019000000xx (019 is not a real Egyptian mobile prefix).

insert into public.app_settings (key, value, description) values
  ('test_phone', '201000000099', 'Phone of the test account used by the automatic emulator test')
on conflict (key) do nothing;

create or replace function private.is_test_user(p_user uuid)
returns boolean language sql stable set search_path = '' as $$
  select exists (select 1 from auth.users
                  where id = p_user and phone = private.setting_text('test_phone'))
$$;

-- p_numbers: [{"hash": "...", "offline": "...", "role": "spam|suspicious|business|unconfirmed|unknown"}]
create or replace function public.api_test_fixture(p_user uuid, p_numbers jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  n    jsonb;
  v_id bigint;
begin
  if not private.is_test_user(p_user) then return jsonb_build_object('error', 'forbidden'); end if;
  for n in select * from jsonb_array_elements(p_numbers) loop
    v_id := private.ensure_number(n->>'hash', 'EG');
    case n->>'role'
      when 'spam' then
        update public.phone_numbers set spam_score = 85, spam_reason = 'sales', owner_type = 'unknown',
               best_name = null, confidence = 'unconfirmed', offline_hash = n->>'offline' where id = v_id;
      when 'suspicious' then
        update public.phone_numbers set spam_score = 40, spam_reason = 'harassment', owner_type = 'unknown',
               best_name = null, confidence = 'unconfirmed', offline_hash = n->>'offline' where id = v_id;
      when 'business' then
        update public.phone_numbers set spam_score = 0, spam_reason = null, owner_type = 'business',
               best_name = 'مطعم الاختبار', confidence = 'verified' where id = v_id;
      when 'unconfirmed' then
        update public.phone_numbers set spam_score = 0, spam_reason = null, owner_type = 'unknown',
               best_name = null, confidence = 'unconfirmed' where id = v_id;
        insert into public.names (number_id, name, name_norm, source, submitted_by, status)
        values (v_id, 'اسم مقترح للاختبار', private.norm_name('اسم مقترح للاختبار'), 'user_label', null, 'pending')
        on conflict (number_id, name_norm) do nothing;
      else
        update public.phone_numbers set spam_score = 0, spam_reason = null, owner_type = 'unknown',
               best_name = null, confidence = 'unconfirmed' where id = v_id;
        delete from public.names where number_id = v_id;
    end case;
  end loop;
  return jsonb_build_object('ok', true);
end $$;

-- Undo what the test account did (votes, names, reports, blocks, searches today).
create or replace function public.api_test_cleanup(p_user uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if not private.is_test_user(p_user) then return jsonb_build_object('error', 'forbidden'); end if;
  delete from public.name_votes where user_id = p_user;
  delete from public.best_choices where user_id = p_user;
  delete from public.names where submitted_by = p_user;
  delete from public.spam_reports where reporter_id = p_user;
  delete from public.blocks where user_id = p_user;
  delete from public.search_usage where user_id = p_user;
  delete from public.search_log where searcher = p_user;
  return jsonb_build_object('ok', true);
end $$;

revoke execute on function public.api_test_fixture(uuid, jsonb) from public, anon, authenticated;
revoke execute on function public.api_test_cleanup(uuid)        from public, anon, authenticated;
grant  execute on function public.api_test_fixture(uuid, jsonb) to service_role;
grant  execute on function public.api_test_cleanup(uuid)        to service_role;
