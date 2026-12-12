-- Same rule in both directions: an owner's name becomes "owner, confirmed" once
-- 2 other users suggest the same name, whether they do it before or after the owner.
create or replace function private.confirm_owner_if_agreed(p_id bigint)
returns void language plpgsql set search_path = '' as $$
begin
  update public.phone_numbers pn
     set confidence = 'owner_confirmed'
   where pn.id = p_id and pn.owner_type = 'person' and pn.confidence = 'owner'
     and (select count(distinct n.submitted_by) from public.names n
           where n.number_id = p_id and n.source = 'user_label' and n.status <> 'hidden'
             and n.name_norm = private.norm_name(pn.best_name)) >= 2;
end $$;

create or replace function private.after_label_confirm_owner()
returns trigger language plpgsql set search_path = '' as $$
begin
  if new.source = 'user_label' then
    perform private.confirm_owner_if_agreed(new.number_id);
  end if;
  return new;
end $$;

create trigger names_confirm_owner
after insert or update of name_norm, status on public.names
for each row execute function private.after_label_confirm_owner();
