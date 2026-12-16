-- Ferropolis · mise à jour 9 : titres uniques Chef de gare / Directeur de ligne
-- Un seul joueur par carte détient le titre : celui qui a posé le plus d'exemplaires (12 minimum).
-- En cas d'égalité, le premier arrivé garde son titre.
-- À coller dans Supabase > SQL Editor > New query, puis Run. Sans danger à relancer.

create table if not exists public.role_holders (
  card text primary key references public.cards(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  n int not null,
  since timestamptz not null default now()
);
alter table public.role_holders enable row level security;
drop policy if exists "titres visibles" on public.role_holders;
create policy "titres visibles" on public.role_holders for select to authenticated using (true);

-- Le joueur envoie ses cartes posées et son nombre d'exemplaires.
-- Renvoie le détenteur actuel de chaque carte envoyée (pseudo compris).
create or replace function public.sync_roles(p_cards text[], p_ns int[])
returns table (card text, user_id uuid, n int, pseudo text)
language plpgsql security definer set search_path = public as $$
#variable_conflict use_column
declare uid uuid := auth.uid(); i int;
begin
  if uid is null then raise exception 'auth'; end if;
  if coalesce(array_length(p_cards, 1), 0) > 40 or coalesce(array_length(p_cards, 1), 0) <> coalesce(array_length(p_ns, 1), 0) then raise exception 'args'; end if;
  -- titres perdus : carte retirée de mes emplacements ou passée sous 12
  delete from role_holders r where r.user_id = uid
    and not exists (select 1 from unnest(p_cards, p_ns) as x(c, k) where x.c = r.card and x.k >= 12);
  for i in 1 .. coalesce(array_length(p_cards, 1), 0) loop
    if p_ns[i] >= 12 and p_ns[i] <= 100000 and exists (select 1 from cards where id = p_cards[i]) then
      insert into role_holders as r (card, user_id, n) values (p_cards[i], uid, p_ns[i])
      on conflict on constraint role_holders_pkey do update
        set user_id = uid, n = excluded.n,
            since = case when r.user_id = uid then r.since else now() end
        where r.user_id = uid or r.n < excluded.n;
    end if;
  end loop;
  return query
    select r.card, r.user_id, r.n, p.pseudo
    from role_holders r join profiles p on p.id = r.user_id
    where r.card = any(p_cards) or r.user_id = uid;
end $$;
revoke all on function public.sync_roles(text[], int[]) from public, anon;
grant execute on function public.sync_roles(text[], int[]) to authenticated;
