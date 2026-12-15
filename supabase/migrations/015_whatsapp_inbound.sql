-- 015: messages users send to the app's WhatsApp number (for "verify by WhatsApp").
-- The sender's number is stored only as a fingerprint + last 3 digits. Kept 7 days.
create table if not exists public.wa_inbound (
  id          bigint generated always as identity primary key,
  received_at timestamptz not null default now(),
  from_hash   text not null,
  from_last3  text,
  msg_type    text,
  body        text
);
create index if not exists wa_inbound_time on public.wa_inbound(received_at);
alter table public.wa_inbound enable row level security;
revoke all on public.wa_inbound from anon, authenticated;
grant all on public.wa_inbound to service_role;

create or replace function public.api_wa_inbound(p_hash text, p_last3 text, p_type text, p_body text)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  delete from public.wa_inbound where id in
    (select id from public.wa_inbound where received_at < now() - interval '7 days' limit 500);
  insert into public.wa_inbound (from_hash, from_last3, msg_type, body)
  values (p_hash, left(p_last3, 3), left(p_type, 20), left(p_body, 300));
  return jsonb_build_object('ok', true);
end $$;
revoke execute on function public.api_wa_inbound(text, text, text, text) from public, anon, authenticated;
grant  execute on function public.api_wa_inbound(text, text, text, text) to service_role;
