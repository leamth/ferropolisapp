-- =====================================================================
--  FERROPOLIS · mise à jour 6 : sauvegarde sûre entre plusieurs appareils / onglets
--  Empêche un onglet resté ouvert avec une vieille partie d'écraser la partie à jour.
--  À coller dans Supabase > SQL Editor > New query, puis Run. Peut être relancé sans risque.
-- =====================================================================
alter table public.saves add column if not exists rev bigint not null default 0;

-- Enregistre la partie seulement si personne ne l'a modifiée depuis la version p_base.
-- Renvoie le nouveau numéro de version, ou -1 si un autre appareil a sauvegardé entre-temps.
create or replace function public.save_state(p_state jsonb, p_base bigint)
returns bigint language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); r bigint;
begin
  if uid is null then raise exception 'auth'; end if;
  update saves set state = p_state, rev = rev + 1, updated_at = now()
   where user_id = uid and rev = p_base returning rev into r;
  if found then return r; end if;
  if not exists (select 1 from saves where user_id = uid) then
    insert into saves (user_id, state, rev, updated_at) values (uid, p_state, 1, now());
    return 1;
  end if;
  return -1;
end $$;
revoke all on function public.save_state(jsonb, bigint) from public, anon;
grant execute on function public.save_state(jsonb, bigint) to authenticated;
