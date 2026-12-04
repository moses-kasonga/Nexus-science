-- Validation d'une invitation (lecture seule, SECURITY DEFINER car teacher_invitations
-- n'est lisible que par l'admin : le candidat ne peut pas la lire lui-même)
create or replace function public.validate_teacher_invitation(p_invitation_id uuid)
returns boolean
language sql
security definer
set search_path = ''
stable
as $$
  select exists (
    select 1
    from public.teacher_invitations ti
    where ti.id = p_invitation_id
      and ti.expires_at > now()
      and ti.used_at is null
      and ti.revoked_at is null
      and lower(ti.email) = lower(coalesce(auth.jwt() ->> 'email', ''))
  );
$$;
revoke all on function public.validate_teacher_invitation(uuid) from public, anon;
grant execute on function public.validate_teacher_invitation(uuid) to authenticated;

-- La candidature ne peut être créée qu'en 'pending', avec une invitation valide et qui appartient au candidat
alter policy teacher_applications_insert_own
on public.teacher_applications
with check (
  user_id = auth.uid()
  and status = 'pending'
  and public.validate_teacher_invitation(invitation_id)
);

-- Marque l'invitation comme utilisée dès que la candidature est créée (trigger = une seule exécution)
create or replace function public.mark_invitation_used()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.teacher_invitations
  set used_at = now()
  where id = new.invitation_id and used_at is null;
  return new;
end;
$$;
revoke all on function public.mark_invitation_used() from public, anon, authenticated;

drop trigger if exists on_teacher_application_created on public.teacher_applications;
create trigger on_teacher_application_created
  after insert on public.teacher_applications
  for each row execute function public.mark_invitation_used();