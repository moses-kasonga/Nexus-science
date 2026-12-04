-- Keep joined_at consistent when a private request is approved or membership is blocked.
create or replace function private.set_community_member_joined_at()
returns trigger language plpgsql set search_path = ''
as $function$
begin
  if tg_op = 'INSERT' then
    if new.status = 'active' then new.joined_at := now();
    else new.joined_at := null;
    end if;
  else
    if new.status = 'active' and old.status is distinct from 'active' then new.joined_at := now();
    elsif new.status <> 'active' then new.joined_at := null;
    end if;
  end if;
  return new;
end;
$function$;

drop trigger community_member_joined_at_server on public.community_members;
create trigger community_member_joined_at_server
before insert or update of status on public.community_members
for each row execute function private.set_community_member_joined_at();
