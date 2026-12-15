-- Ferropolis · mise à jour 7 : lots de cartes identiques aux enchères
-- À coller dans Supabase > SQL Editor > New query, puis Run.
-- Sans danger à relancer plusieurs fois.

-- 1. Nombre d'exemplaires d'une vente (1 = carte à l'unité, 2 à 10 = lot)
alter table public.auctions add column if not exists qty int not null default 1;
do $$ begin
  alter table public.auctions add constraint auctions_qty_check check (qty between 1 and 10);
exception when duplicate_object then null; end $$;

-- 2. Mise en vente d'une carte ou d'un lot de cartes identiques
drop function if exists public.create_listing(text, int, int);
create or replace function public.create_listing(p_card text, p_start int, p_minutes int, p_qty int default 1)
returns uuid language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); new_id uuid;
begin
  if uid is null then raise exception 'auth'; end if;
  if p_minutes not in (60, 360, 1440, 4320) then raise exception 'duree'; end if;
  if p_qty is null or p_qty < 1 or p_qty > 10 then raise exception 'qty'; end if;
  if p_start < 10 or p_start > 10000000 then raise exception 'prix'; end if;
  if not exists (select 1 from cards where id = p_card) then raise exception 'carte'; end if;
  if (select count(*) from auctions where seller = uid and not seller_done) >= 5 then raise exception 'max'; end if;
  insert into auctions (card, seller, start_price, ends_at, qty)
  values (p_card, uid, p_start, now() + make_interval(mins => p_minutes), p_qty)
  returning id into new_id;
  return new_id;
end $$;
revoke all on function public.create_listing(text, int, int, int) from public, anon;
grant execute on function public.create_listing(text, int, int, int) to authenticated;

-- 3. Ventes officielles : environ 1 carte Éco, Premium ou Affaires sur 5
--    est mise en vente en lot de 2 à 4 exemplaires identiques, au hasard.
create or replace function public.run_house()
returns void language plpgsql security definer set search_path = public as $$
declare s bigint := floor(extract(epoch from now()) / 21600); p int; n int; i int;
        r text; x float; ce int := 0; cl int := 0; cap_e int; cap_l int; cid text; st int; dur int; q int;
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
    cid := null;
    select id into cid from cards where rar = r and reg = any(coalesce((select open_regions from game_config where id = 1), '{NAQ}')) order by random() limit 1;
    if cid is null then continue; end if;
    q := case when r in ('C', 'N', 'R') and random() < 0.2 then 2 + floor(random() * 3)::int else 1 end;
    st := greatest(10, (round((case r when 'C' then 100 when 'N' then 250 when 'R' then 800 when 'E' then 3000 else 12000 end)
                          * 0.6 * q * (case when q > 1 then 0.9 else 1 end) / 10.0) * 10)::int);
    dur := 360 + floor(random() * 1080)::int;
    insert into auctions (card, seller, house, start_price, ends_at, seller_done, qty)
    values (cid, null, true, st, to_timestamp(s * 21600) + make_interval(mins => dur), true, q);
  end loop;
  insert into house_state (id, slot, n, players) values (1, s, n, p)
  on conflict (id) do update set slot = excluded.slot, n = excluded.n, players = excluded.players, ran_at = now();
end $$;
revoke all on function public.run_house() from public, anon, authenticated;
