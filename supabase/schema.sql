-- =====================================================================
--  FERROPOLIS · base de données Supabase
--  À coller en entier dans Supabase > SQL Editor > New query, puis Run.
--  Le script peut être relancé sans risque : il ne supprime aucune donnée.
-- =====================================================================

create extension if not exists pg_cron;

-- ---------- Tables ----------------------------------------------------
create table if not exists public.cards (
  id   text primary key,
  rar  text not null check (rar in ('C','N','R','E','L')),
  reg  text not null
);

create table if not exists public.profiles (
  id         uuid primary key references auth.users on delete cascade,
  pseudo     text not null check (char_length(pseudo) between 3 and 20),
  color      text not null default '#ffb000',
  created_at timestamptz not null default now(),
  seen_at    timestamptz not null default now()
);
create unique index if not exists profiles_pseudo_unique on public.profiles (lower(pseudo));

create table if not exists public.saves (
  user_id    uuid primary key references auth.users on delete cascade,
  state      jsonb not null,
  updated_at timestamptz not null default now()
);

create table if not exists public.auctions (
  id          uuid primary key default gen_random_uuid(),
  card        text not null references public.cards,
  seller      uuid references auth.users on delete set null,
  house       boolean not null default false,
  start_price int not null check (start_price >= 10),
  bid         int not null default 0,
  bidder      uuid references auth.users on delete set null,
  bids        int not null default 0,
  ends_at     timestamptz not null,
  created_at  timestamptz not null default now(),
  seller_done boolean not null default false,
  buyer_done  boolean not null default false
);
create index if not exists auctions_ends on public.auctions (ends_at);

create table if not exists public.house_state (
  id      int primary key default 1 check (id = 1),
  slot    bigint not null,
  n       int not null,
  players int not null,
  ran_at  timestamptz not null default now()
);

-- ---------- Sécurité : chaque joueur ne modifie que ce qui est à lui ---
alter table public.cards       enable row level security;
alter table public.profiles    enable row level security;
alter table public.saves       enable row level security;
alter table public.auctions    enable row level security;
alter table public.house_state enable row level security;

drop policy if exists "cartes lisibles" on public.cards;
create policy "cartes lisibles" on public.cards for select to authenticated using (true);

drop policy if exists "profils lisibles" on public.profiles;
create policy "profils lisibles" on public.profiles for select to authenticated using (true);
drop policy if exists "je crée mon profil" on public.profiles;
create policy "je crée mon profil" on public.profiles for insert to authenticated with check (id = auth.uid());
drop policy if exists "je modifie mon profil" on public.profiles;
create policy "je modifie mon profil" on public.profiles for update to authenticated using (id = auth.uid()) with check (id = auth.uid());

drop policy if exists "je lis ma sauvegarde" on public.saves;
create policy "je lis ma sauvegarde" on public.saves for select to authenticated using (user_id = auth.uid());
drop policy if exists "je crée ma sauvegarde" on public.saves;
create policy "je crée ma sauvegarde" on public.saves for insert to authenticated with check (user_id = auth.uid());
drop policy if exists "je modifie ma sauvegarde" on public.saves;
create policy "je modifie ma sauvegarde" on public.saves for update to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());

-- Les enchères se lisent librement, mais ne s'écrivent QUE par les fonctions ci-dessous.
drop policy if exists "enchères lisibles" on public.auctions;
create policy "enchères lisibles" on public.auctions for select to authenticated using (true);
drop policy if exists "état lisible" on public.house_state;
create policy "état lisible" on public.house_state for select to authenticated using (true);

-- ---------- Fonctions de jeu (vérifiées côté serveur) ------------------
create or replace function public.create_listing(p_card text, p_start int, p_minutes int)
returns uuid language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); new_id uuid;
begin
  if uid is null then raise exception 'auth'; end if;
  if p_minutes not in (60, 360, 1440, 4320) then raise exception 'duree'; end if;
  if p_start < 10 or p_start > 10000000 then raise exception 'prix'; end if;
  if not exists (select 1 from cards where id = p_card) then raise exception 'carte'; end if;
  if (select count(*) from auctions where seller = uid and not seller_done) >= 5 then raise exception 'max'; end if;
  insert into auctions (card, seller, start_price, ends_at)
  values (p_card, uid, p_start, now() + make_interval(mins => p_minutes))
  returning id into new_id;
  return new_id;
end $$;

create or replace function public.place_bid(p_id uuid, p_amount int)
returns setof public.auctions language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); a auctions; mini int;
begin
  if uid is null then raise exception 'auth'; end if;
  select * into a from auctions where id = p_id for update;
  if not found then raise exception 'introuvable'; end if;
  if a.seller = uid then raise exception 'own'; end if;
  if a.ends_at <= now() then raise exception 'ended'; end if;
  mini := case when a.bidder is null then a.start_price
               else a.bid + greatest(10, ceil(a.bid * 0.05 / 10.0)::int * 10) end;
  if p_amount < mini then raise exception 'min:%', mini; end if;
  return query
  update auctions set bid = p_amount, bidder = uid, bids = bids + 1,
         ends_at = case when ends_at - now() < interval '60 seconds' then now() + interval '60 seconds' else ends_at end
   where id = p_id returning *;
end $$;

create or replace function public.cancel_listing(p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  delete from auctions where id = p_id and seller = auth.uid() and bidder is null and ends_at > now();
  if not found then raise exception 'impossible'; end if;
end $$;

create or replace function public.finish_auction(p_id uuid, p_role text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if p_role = 'seller' then
    update auctions set seller_done = true where id = p_id and seller = auth.uid() and ends_at <= now();
  elsif p_role = 'buyer' then
    update auctions set buyer_done = true where id = p_id and bidder = auth.uid() and ends_at <= now();
  end if;
  delete from auctions where id = p_id and seller_done and (buyer_done or bidder is null);
end $$;

-- Ventes officielles : toutes les 6 h, 3 cartes + 1 pour 2 joueurs inscrits (30 max).
-- Raretés tirées à 55 / 28 / 13 / 3,5 / 0,5 %, au plus 1 Épique par tranche de 8 cartes,
-- une Légendaire seulement à partir de 15 cartes.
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
revoke all on function public.create_listing(text,int,int) from public, anon;
revoke all on function public.place_bid(uuid,int) from public, anon;
revoke all on function public.cancel_listing(uuid) from public, anon;
revoke all on function public.finish_auction(uuid,text) from public, anon;
grant execute on function public.create_listing(text,int,int) to authenticated;
grant execute on function public.place_bid(uuid,int) to authenticated;
grant execute on function public.cancel_listing(uuid) to authenticated;
grant execute on function public.finish_auction(uuid,text) to authenticated;

-- Temps réel : les joueurs voient les offres arriver sans recharger la page.
do $$ begin
  alter publication supabase_realtime add table public.auctions;
exception when duplicate_object then null; end $$;

-- Tâche planifiée : ventes officielles à 0 h, 6 h, 12 h et 18 h (heure UTC).
select cron.unschedule(jobid) from cron.job where jobname = 'ferropolis-ventes-officielles';
select cron.schedule('ferropolis-ventes-officielles', '1 */6 * * *', $$select public.run_house()$$);

-- ---------- Les 332 cartes de Nouvelle-Aquitaine -----------------------

insert into public.cards (id, rar, reg) values
('g:87581009', 'L', 'NAQ'),
('g:87575001', 'L', 'NAQ'),
('g:87485003', 'L', 'NAQ'),
('g:87583005', 'L', 'NAQ'),
('g:87584052', 'L', 'NAQ'),
('g:87592006', 'L', 'NAQ'),
('g:87673004', 'E', 'NAQ'),
('g:87586008', 'E', 'NAQ'),
('g:87672006', 'E', 'NAQ'),
('g:87673202', 'E', 'NAQ'),
('g:87485300', 'E', 'NAQ'),
('g:87582478', 'E', 'NAQ'),
('g:87594002', 'E', 'NAQ'),
('g:87595009', 'E', 'NAQ'),
('g:87581751', 'E', 'NAQ'),
('g:87581595', 'E', 'NAQ'),
('g:87491001', 'E', 'NAQ'),
('g:87582775', 'E', 'NAQ'),
('g:87673400', 'E', 'NAQ'),
('g:87491241', 'E', 'NAQ'),
('g:87485144', 'E', 'NAQ'),
('g:87575142', 'E', 'NAQ'),
('g:87586545', 'E', 'NAQ'),
('g:87677120', 'E', 'NAQ'),
('g:87677005', 'R', 'NAQ'),
('g:87582445', 'R', 'NAQ'),
('g:87485227', 'R', 'NAQ'),
('g:87584516', 'R', 'NAQ'),
('g:87582403', 'R', 'NAQ'),
('g:87582742', 'R', 'NAQ'),
('g:87584268', 'R', 'NAQ'),
('g:87671016', 'R', 'NAQ'),
('g:87581793', 'R', 'NAQ'),
('g:87582700', 'R', 'NAQ'),
('g:87672253', 'R', 'NAQ'),
('g:87673103', 'R', 'NAQ'),
('g:87491803', 'R', 'NAQ'),
('g:87582866', 'R', 'NAQ'),
('g:87673277', 'R', 'NAQ'),
('g:87491209', 'R', 'NAQ'),
('g:87584755', 'R', 'NAQ'),
('g:87595298', 'R', 'NAQ'),
('g:87584193', 'R', 'NAQ'),
('g:87595249', 'R', 'NAQ'),
('g:87485490', 'R', 'NAQ'),
('g:87582536', 'R', 'NAQ'),
('g:87586651', 'R', 'NAQ'),
('g:87592378', 'R', 'NAQ'),
('g:87324095', 'R', 'NAQ'),
('g:87584136', 'R', 'NAQ'),
('g:87594499', 'R', 'NAQ'),
('g:87584730', 'R', 'NAQ'),
('g:87595322', 'R', 'NAQ'),
('g:87491449', 'R', 'NAQ'),
('g:87584722', 'R', 'NAQ'),
('g:87584615', 'R', 'NAQ'),
('g:87595124', 'R', 'NAQ'),
('g:87584102', 'R', 'NAQ'),
('g:87491142', 'R', 'NAQ'),
('g:87581728', 'R', 'NAQ'),
('g:87582718', 'R', 'NAQ'),
('g:87581314', 'R', 'NAQ'),
('g:87485110', 'R', 'NAQ'),
('g:87278259', 'R', 'NAQ'),
('g:87586693', 'R', 'NAQ'),
('g:87582551', 'N', 'NAQ'),
('g:87485250', 'N', 'NAQ'),
('g:87672725', 'N', 'NAQ'),
('g:87584714', 'N', 'NAQ'),
('g:87485193', 'N', 'NAQ'),
('g:87582734', 'N', 'NAQ'),
('g:87581256', 'N', 'NAQ'),
('g:87582692', 'N', 'NAQ'),
('g:87672212', 'N', 'NAQ'),
('g:87672279', 'N', 'NAQ'),
('g:87437798', 'N', 'NAQ'),
('g:87594200', 'N', 'NAQ'),
('g:87583849', 'N', 'NAQ'),
('g:87584607', 'N', 'NAQ'),
('g:87491217', 'N', 'NAQ'),
('g:87581181', 'N', 'NAQ'),
('g:87581199', 'N', 'NAQ'),
('g:87597609', 'N', 'NAQ'),
('g:87595827', 'N', 'NAQ'),
('g:87673293', 'N', 'NAQ'),
('g:87581371', 'N', 'NAQ'),
('g:87491225', 'N', 'NAQ'),
('g:87672139', 'N', 'NAQ'),
('g:87584177', 'N', 'NAQ'),
('g:87594093', 'N', 'NAQ'),
('g:87582684', 'N', 'NAQ'),
('g:87673723', 'N', 'NAQ'),
('g:87586107', 'N', 'NAQ'),
('g:87491811', 'N', 'NAQ'),
('g:87592543', 'N', 'NAQ'),
('g:87592725', 'N', 'NAQ'),
('g:87581215', 'N', 'NAQ'),
('g:87595751', 'N', 'NAQ'),
('g:87592311', 'N', 'NAQ'),
('g:87491183', 'N', 'NAQ'),
('g:87575290', 'N', 'NAQ'),
('g:87581850', 'N', 'NAQ'),
('g:87485540', 'N', 'NAQ'),
('g:87491282', 'N', 'NAQ'),
('g:87584235', 'N', 'NAQ'),
('g:87491233', 'N', 'NAQ'),
('g:87581538', 'N', 'NAQ'),
('g:87581801', 'N', 'NAQ'),
('g:87491100', 'N', 'NAQ'),
('g:87673285', 'N', 'NAQ'),
('g:87673459', 'N', 'NAQ'),
('g:87491506', 'N', 'NAQ'),
('g:87595272', 'N', 'NAQ'),
('g:87592121', 'N', 'NAQ'),
('g:87677104', 'N', 'NAQ'),
('g:87485136', 'N', 'NAQ'),
('g:87594408', 'N', 'NAQ'),
('g:87725473', 'N', 'NAQ'),
('g:87575365', 'N', 'NAQ'),
('g:87592345', 'N', 'NAQ'),
('g:87581710', 'N', 'NAQ'),
('g:87491472', 'N', 'NAQ'),
('g:87491357', 'N', 'NAQ'),
('g:87595223', 'N', 'NAQ'),
('g:87671495', 'N', 'NAQ'),
('g:87581231', 'N', 'NAQ'),
('g:87738096', 'N', 'NAQ'),
('g:87594234', 'N', 'NAQ'),
('g:87583690', 'N', 'NAQ'),
('g:87586453', 'N', 'NAQ'),
('g:87594168', 'N', 'NAQ'),
('g:87582726', 'N', 'NAQ'),
('g:87584441', 'N', 'NAQ'),
('g:87485474', 'N', 'NAQ'),
('g:87583823', 'N', 'NAQ'),
('g:87581736', 'N', 'NAQ'),
('g:87672337', 'N', 'NAQ'),
('g:87485185', 'N', 'NAQ'),
('g:87575175', 'N', 'NAQ'),
('g:87584540', 'N', 'NAQ'),
('g:87575480', 'N', 'NAQ'),
('g:87592071', 'N', 'NAQ'),
('g:87592485', 'N', 'NAQ'),
('g:87575191', 'N', 'NAQ'),
('g:87592709', 'N', 'NAQ'),
('g:87584508', 'N', 'NAQ'),
('g:87594382', 'N', 'NAQ'),
('g:87595512', 'N', 'NAQ'),
('g:87485151', 'N', 'NAQ'),
('g:87671487', 'N', 'NAQ'),
('g:87594630', 'N', 'NAQ'),
('g:87592824', 'N', 'NAQ'),
('g:87491035', 'N', 'NAQ'),
('g:87575217', 'N', 'NAQ'),
('g:87575183', 'C', 'NAQ'),
('g:87594275', 'C', 'NAQ'),
('g:87673319', 'C', 'NAQ'),
('g:87575225', 'C', 'NAQ'),
('g:87583674', 'C', 'NAQ'),
('g:87575126', 'C', 'NAQ'),
('g:87491266', 'C', 'NAQ'),
('g:87487009', 'C', 'NAQ'),
('g:87491274', 'C', 'NAQ'),
('g:87592253', 'C', 'NAQ'),
('g:87595579', 'C', 'NAQ'),
('g:87584532', 'C', 'NAQ'),
('g:87437806', 'C', 'NAQ'),
('g:87592741', 'C', 'NAQ'),
('g:87595769', 'C', 'NAQ'),
('g:87673269', 'C', 'NAQ'),
('g:87575274', 'C', 'NAQ'),
('g:87592501', 'C', 'NAQ'),
('g:87595264', 'C', 'NAQ'),
('g:87485342', 'C', 'NAQ'),
('g:87485326', 'C', 'NAQ'),
('g:87672774', 'C', 'NAQ'),
('g:87592444', 'C', 'NAQ'),
('g:87491019', 'C', 'NAQ'),
('g:87673095', 'C', 'NAQ'),
('g:87594416', 'C', 'NAQ'),
('g:87485532', 'C', 'NAQ'),
('g:87595736', 'C', 'NAQ'),
('g:87575845', 'C', 'NAQ'),
('g:87485102', 'C', 'NAQ'),
('g:87592055', 'C', 'NAQ'),
('g:87592022', 'C', 'NAQ'),
('g:87577403', 'C', 'NAQ'),
('g:87575332', 'C', 'NAQ'),
('g:87673251', 'C', 'NAQ'),
('g:87592279', 'C', 'NAQ'),
('g:87672634', 'C', 'NAQ'),
('g:87595777', 'C', 'NAQ'),
('g:87581389', 'C', 'NAQ'),
('g:87485524', 'C', 'NAQ'),
('g:87582825', 'C', 'NAQ'),
('g:87487249', 'C', 'NAQ'),
('g:87582759', 'C', 'NAQ'),
('g:87586438', 'C', 'NAQ'),
('g:87592287', 'C', 'NAQ'),
('g:87592667', 'C', 'NAQ'),
('g:87592337', 'C', 'NAQ'),
('g:87673657', 'C', 'NAQ'),
('g:87595744', 'C', 'NAQ'),
('g:87584151', 'C', 'NAQ'),
('g:87595157', 'C', 'NAQ'),
('g:87582833', 'C', 'NAQ'),
('g:87584243', 'C', 'NAQ'),
('g:87672600', 'C', 'NAQ'),
('g:87592048', 'C', 'NAQ'),
('g:87672709', 'C', 'NAQ'),
('g:87485334', 'C', 'NAQ'),
('g:87594465', 'C', 'NAQ'),
('g:87582841', 'C', 'NAQ'),
('g:87594218', 'C', 'NAQ'),
('g:87595132', 'C', 'NAQ'),
('g:87672386', 'C', 'NAQ'),
('g:87595165', 'C', 'NAQ'),
('g:87487280', 'C', 'NAQ'),
('g:87575167', 'C', 'NAQ'),
('g:87595520', 'C', 'NAQ'),
('g:87581835', 'C', 'NAQ'),
('g:87594820', 'C', 'NAQ'),
('g:87575134', 'C', 'NAQ'),
('g:87594481', 'C', 'NAQ'),
('g:87592162', 'C', 'NAQ'),
('g:87597625', 'C', 'NAQ'),
('g:87594606', 'C', 'NAQ'),
('g:87485508', 'C', 'NAQ'),
('g:87672618', 'C', 'NAQ'),
('g:87584474', 'C', 'NAQ'),
('g:87595207', 'C', 'NAQ'),
('g:87592097', 'C', 'NAQ'),
('g:87575704', 'C', 'NAQ'),
('g:87592634', 'C', 'NAQ'),
('g:87575118', 'C', 'NAQ'),
('g:87673707', 'C', 'NAQ'),
('g:87582767', 'C', 'NAQ'),
('g:87582858', 'C', 'NAQ'),
('g:87592295', 'C', 'NAQ'),
('g:87592352', 'C', 'NAQ'),
('g:87594119', 'C', 'NAQ'),
('g:87584201', 'C', 'NAQ'),
('g:87592105', 'C', 'NAQ'),
('g:87594622', 'C', 'NAQ'),
('g:87592683', 'C', 'NAQ'),
('g:87673624', 'C', 'NAQ'),
('g:87673640', 'C', 'NAQ'),
('g:87595702', 'C', 'NAQ'),
('g:87592717', 'C', 'NAQ'),
('g:87592493', 'C', 'NAQ'),
('g:87592691', 'C', 'NAQ'),
('g:87485359', 'C', 'NAQ'),
('g:87673699', 'C', 'NAQ'),
('g:87594614', 'C', 'NAQ'),
('g:87592410', 'C', 'NAQ'),
('g:87595876', 'C', 'NAQ'),
('g:87597633', 'C', 'NAQ'),
('g:87592246', 'C', 'NAQ'),
('g:87592808', 'C', 'NAQ'),
('g:87592428', 'C', 'NAQ'),
('g:87671479', 'C', 'NAQ'),
('g:87672162', 'C', 'NAQ'),
('g:87586479', 'C', 'NAQ'),
('g:87586412', 'C', 'NAQ'),
('g:87594135', 'C', 'NAQ'),
('g:87582882', 'C', 'NAQ'),
('g:87491324', 'C', 'NAQ'),
('g:87592147', 'C', 'NAQ'),
('g:87491290', 'C', 'NAQ'),
('g:87581397', 'C', 'NAQ'),
('g:87485268', 'C', 'NAQ'),
('g:87575498', 'C', 'NAQ'),
('g:87594085', 'C', 'NAQ'),
('g:87597674', 'C', 'NAQ'),
('g:87592360', 'C', 'NAQ'),
('g:87673665', 'C', 'NAQ'),
('g:87597849', 'C', 'NAQ'),
('g:87672766', 'C', 'NAQ'),
('g:87597823', 'C', 'NAQ'),
('g:87491258', 'C', 'NAQ'),
('g:87597708', 'C', 'NAQ'),
('g:87584466', 'C', 'NAQ'),
('g:87595892', 'C', 'NAQ'),
('g:87672741', 'C', 'NAQ'),
('g:87673616', 'C', 'NAQ'),
('g:87491191', 'C', 'NAQ'),
('g:87594556', 'C', 'NAQ'),
('g:87575357', 'C', 'NAQ'),
('g:87592733', 'C', 'NAQ'),
('g:87597740', 'C', 'NAQ'),
('g:87586495', 'C', 'NAQ'),
('g:87672113', 'C', 'NAQ'),
('g:87597724', 'C', 'NAQ'),
('g:87491076', 'C', 'NAQ'),
('g:87592063', 'C', 'NAQ'),
('g:87592170', 'C', 'NAQ'),
('l:570000', 'L', 'NAQ'),
('l:566000', 'L', 'NAQ'),
('l:530000', 'E', 'NAQ'),
('l:655000', 'E', 'NAQ'),
('l:640000', 'E', 'NAQ'),
('l:538000', 'R', 'NAQ'),
('l:500000', 'R', 'NAQ'),
('l:629000', 'R', 'NAQ'),
('l:621000', 'R', 'NAQ'),
('l:590000', 'R', 'NAQ'),
('l:650000', 'R', 'NAQ'),
('l:586000', 'N', 'NAQ'),
('l:579000', 'N', 'NAQ'),
('l:544000', 'N', 'NAQ'),
('l:604000', 'N', 'NAQ'),
('l:584000', 'N', 'NAQ'),
('l:631000', 'N', 'NAQ'),
('l:713000', 'N', 'NAQ'),
('l:611000', 'N', 'NAQ'),
('l:652000', 'N', 'NAQ'),
('l:664000', 'N', 'NAQ'),
('l:525000', 'C', 'NAQ'),
('l:610000', 'C', 'NAQ'),
('l:606000', 'C', 'NAQ'),
('l:613000', 'C', 'NAQ'),
('l:716000', 'C', 'NAQ'),
('l:628000', 'C', 'NAQ'),
('l:702000', 'C', 'NAQ'),
('l:712000', 'C', 'NAQ'),
('l:660000', 'C', 'NAQ'),
('l:tramA', 'E', 'NAQ'),
('l:tramB', 'E', 'NAQ'),
('l:tramC', 'E', 'NAQ'),
('l:tramD', 'E', 'NAQ'),
('l:tramE', 'E', 'NAQ'),
('l:tramF', 'E', 'NAQ')
on conflict (id) do update set rar = excluded.rar, reg = excluded.reg;
