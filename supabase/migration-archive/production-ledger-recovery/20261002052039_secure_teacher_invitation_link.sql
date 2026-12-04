create or replace function public.create_teacher_invitation(p_email text)
returns table(invitation_id uuid, raw_token text, email text, expires_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_email text := lower(btrim(p_email));
  v_token text;
  v_id uuid;
  v_expires timestamptz := now() + interval '12 hours';
begin
  if not exists (select 1 from public.profiles where id = auth.uid() and role = 'admin') then
    raise exception 'Réservé aux administrateurs';
  end if;
  if v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then
    raise exception 'Adresse e-mail invalide';
  end if;

  update public.teacher_invitations
  set revoked_at = now()
  where teacher_invitations.email = v_email
    and used_at is null and revoked_at is null and expires_at > now();

  v_token := translate(encode(extensions.gen_random_bytes(32), 'base64'), '+/=', '-_');

  insert into public.teacher_invitations (email, token_hash, expires_at, created_by)
  values (v_email, encode(extensions.digest(v_token, 'sha256'), 'hex'), v_expires, auth.uid())
  returning id into v_id;

  return query select v_id, v_token, v_email, v_expires;
end;
$$;
revoke all on function public.create_teacher_invitation(text) from public, anon;
grant execute on function public.create_teacher_invitation(text) to authenticated;

create or replace function public.redeem_teacher_invitation(p_token text)
returns table(email text, expires_at timestamptz)
language sql
security definer
set search_path = ''
stable
as $$
  select ti.email, ti.expires_at
  from public.teacher_invitations ti
  where p_token is not null and length(p_token) > 0
    and ti.token_hash = encode(extensions.digest(p_token, 'sha256'), 'hex')
    and ti.expires_at > now()
    and ti.used_at is null
    and ti.revoked_at is null
  limit 1;
$$;
revoke all on function public.redeem_teacher_invitation(text) from public;
grant execute on function public.redeem_teacher_invitation(text) to anon, authenticated;