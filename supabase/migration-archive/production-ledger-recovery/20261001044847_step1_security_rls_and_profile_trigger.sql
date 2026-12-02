-- 1) is_admin(): SECURITY INVOKER (lit uniquement la ligne de l'appelant grâce à profiles_select_own), exécutable seulement par les utilisateurs connectés
alter function public.is_admin() security invoker;
revoke execute on function public.is_admin() from public, anon;
grant execute on function public.is_admin() to authenticated;

-- 2) Fonctions de trigger : aucune exécution directe via l'API
revoke execute on function public.prevent_role_change() from public, anon, authenticated;
revoke execute on function public.rls_auto_enable() from public, anon, authenticated;

-- 3) Création automatique du profil (rôle toujours 'student', jamais lu depuis les métadonnées)
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.profiles (id, email, first_name, last_name, role)
  values (
    new.id,
    new.email,
    nullif(btrim(new.raw_user_meta_data->>'first_name'), ''),
    nullif(btrim(new.raw_user_meta_data->>'last_name'), ''),
    'student'
  )
  on conflict do nothing;
  return new;
end;
$$;
revoke execute on function public.handle_new_user() from public, anon, authenticated;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- 4) RLS courses : lecture publique du catalogue, écriture réservée aux administrateurs
create policy courses_select_public on public.courses for select to anon, authenticated using (true);
create policy courses_admin_insert on public.courses for insert to authenticated with check ((select public.is_admin()));
create policy courses_admin_update on public.courses for update to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));
create policy courses_admin_delete on public.courses for delete to authenticated using ((select public.is_admin()));

-- 5) RLS lessons : lecture réservée aux utilisateurs connectés, écriture réservée aux administrateurs
create policy lessons_select_authenticated on public.lessons for select to authenticated using (true);
create policy lessons_admin_insert on public.lessons for insert to authenticated with check ((select public.is_admin()));
create policy lessons_admin_update on public.lessons for update to authenticated using ((select public.is_admin())) with check ((select public.is_admin()));
create policy lessons_admin_delete on public.lessons for delete to authenticated using ((select public.is_admin()));

-- 6) RLS quiz_submissions : chaque étudiant voit/crée uniquement ses résultats ; les admins lisent tout
create policy quiz_select_own on public.quiz_submissions for select to authenticated using (user_id = (select auth.uid())::text);
create policy quiz_admin_select_all on public.quiz_submissions for select to authenticated using ((select public.is_admin()));
create policy quiz_insert_own on public.quiz_submissions for insert to authenticated with check (user_id = (select auth.uid())::text);