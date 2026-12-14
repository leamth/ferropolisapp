-- Mise à jour 3 : régions ouvertes par le maître du jeu (à exécuter une fois dans SQL Editor)

-- Régions ouvertes : c'est le maître du jeu qui décide, pour tous les joueurs.
-- Pour ouvrir une région : Table Editor > game_config > colonne open_regions, ex. {NAQ,OCC}
create table if not exists public.game_config (
  id int primary key default 1 check (id = 1),
  open_regions text[] not null default '{NAQ}'
);
insert into public.game_config (id, open_regions) values (1, '{NAQ}') on conflict (id) do nothing;
alter table public.game_config enable row level security;
drop policy if exists "config lisible" on public.game_config;
create policy "config lisible" on public.game_config for select to anon, authenticated using (true);
-- aucune politique d'écriture : seuls toi (tableau de bord Supabase) et le serveur peuvent la modifier.

-- Les ventes officielles ne proposent que des cartes des régions ouvertes
create or replace function public.run_house()
returns void language plpgsql security definer set search_path = public as $$
declare s bigint := floor(extract(epoch from now()) / 21600); p int; n int; i int;
        r text; x float; ce int := 0; cl int := 0; cap_e int; cap_l int; cid text; st int; dur int;
begin
  delete from auctions where house and ends_at < now() - interval '1 hour' and (bidder is null or buyer_done);
  if exists (select 1 from house_state where slot >= s) then return; end if;
  select count(*) into p from profiles;
  if p = 0 then return; end if;
  n := least(30, 3 + ceil(p / 2.0)::int);
  cap_e := n / 8; cap_l := case when n >= 15 then 1 else 0 end;
  for i in 1..n loop
    x := random() * 100;
    r := case when x < 55 then 'C' when x < 83 then 'N' when x < 96 then 'R' when x < 99.5 then 'E' else 'L' end;
    if r = 'L' and cl >= cap_l then r := 'E'; end if;
    if r = 'E' and ce >= cap_e then r := 'R'; end if;
    if r = 'L' then cl := cl + 1; elsif r = 'E' then ce := ce + 1; end if;
    select id into cid from cards where rar = r and reg = any(coalesce((select open_regions from game_config where id = 1), '{NAQ}')) order by random() limit 1;
    if cid is null then continue; end if;
    st := greatest(10, (round((case r when 'C' then 100 when 'N' then 250 when 'R' then 800 when 'E' then 3000 else 12000 end) * 0.6 / 10.0) * 10)::int);
    dur := 360 + floor(random() * 1080)::int;
    insert into auctions (card, seller, house, start_price, ends_at, seller_done)
    values (cid, null, true, st, to_timestamp(s * 21600) + make_interval(mins => dur), true);
  end loop;
  insert into house_state (id, slot, n, players) values (1, s, n, p)
  on conflict (id) do update set slot = excluded.slot, n = excluded.n, players = excluded.players, ran_at = now();
end $$;
revoke all on function public.run_house() from public, anon, authenticated;
