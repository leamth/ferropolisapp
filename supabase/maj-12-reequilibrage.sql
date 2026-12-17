-- Ferropolis · mise à jour 12 : rééquilibrage des prix
-- Ventes officielles : mise de départ = 90 % de la cote ; Guichet express : 70 % de la cote.
-- Nouvelles cotes : Éco 300, Premium 700, Affaires 2 000, Première 6 000, Grand Luxe 20 000.
-- À coller dans Supabase > SQL Editor > New query, puis Run. Sans danger à relancer.

create or replace function public.run_express()
returns void language plpgsql security definer set search_path = public as $$
declare x float; r text; cid text; q int; st int; dur int;
begin
  perform pg_advisory_xact_lock(424242);
  -- ménage : ventes express terminées sans acheteur, ou déjà réclamées
  delete from auctions where express and ends_at < now() - interval '10 minutes' and (bidder is null or buyer_done);
  -- personne n'a joué depuis 10 min : on ne remplit pas le guichet pour rien
  if not exists (select 1 from saves where updated_at > now() - interval '10 minutes') then return; end if;
  if (select count(*) from auctions where express and ends_at > now()) >= 6 then return; end if;
  x := random() * 100;
  r := case when x < 58 then 'C' when x < 88 then 'N' when x < 98.5 then 'R' else 'E' end;
  select id into cid from cards
   where rar = r and reg = any(coalesce((select open_regions from game_config where id = 1), '{NAQ}'))
   order by random() limit 1;
  if cid is null then return; end if;
  q := case when r in ('C', 'N') and random() < 0.15 then 2 + floor(random() * 2)::int else 1 end;
  st := greatest(10, (round((case r when 'C' then 300 when 'N' then 700 when 'R' then 2000 else 6000 end) * 0.7 * q / 10.0) * 10)::int);
  dur := 180 + floor(random() * 181)::int;   -- 3 à 6 minutes
  insert into auctions (card, seller, house, start_price, ends_at, seller_done, qty, express)
  values (cid, null, true, st, now() + make_interval(secs => dur), true, q, true);
end $$;
revoke all on function public.run_express() from public, anon, authenticated;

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
    st := greatest(10, (round((case r when 'C' then 300 when 'N' then 700 when 'R' then 2000 when 'E' then 6000 else 20000 end)
                          * 0.9 * q * (case when q > 1 then 0.9 else 1 end) / 10.0) * 10)::int);
    dur := 360 + floor(random() * 1080)::int;
    insert into auctions (card, seller, house, start_price, ends_at, seller_done, qty)
    values (cid, null, true, st, to_timestamp(s * 21600) + make_interval(mins => dur), true, q);
  end loop;
  insert into house_state (id, slot, n, players) values (1, s, n, p)
  on conflict (id) do update set slot = excluded.slot, n = excluded.n, players = excluded.players, ran_at = now();
end $$;
revoke all on function public.run_house() from public, anon, authenticated;
