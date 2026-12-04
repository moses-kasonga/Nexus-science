-- Preserve finalized Community attachment metadata when an account is deleted.
alter table public.community_message_attachments alter column uploaded_by drop not null;
alter table public.community_message_attachments drop constraint community_message_attachments_uploaded_by_fkey;
alter table public.community_message_attachments add constraint community_message_attachments_uploaded_by_fkey
foreign key(uploaded_by) references public.profiles(id) on delete set null;

create or replace function private.preserve_community_attachment_on_account_deletion()
returns trigger language plpgsql set search_path=''
as $function$
begin
 if old.uploaded_by is not null and new.uploaded_by is null and old.status='pending' then
  new.status:='failed';
  update public.community_messages set publication_status='failed'
  where id=new.message_id and publication_status='pending';
 end if;
 return new;
end;
$function$;
revoke all on function private.preserve_community_attachment_on_account_deletion() from public,anon,authenticated;

create trigger preserve_community_attachment_on_account_deletion
before update of uploaded_by on public.community_message_attachments
for each row execute function private.preserve_community_attachment_on_account_deletion();
