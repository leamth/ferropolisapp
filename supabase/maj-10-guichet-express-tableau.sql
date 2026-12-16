-- Ferropolis · mise à jour 10 : Guichet express + Tableau des départs
-- À coller dans Supabase > SQL Editor > New query, puis Run. Sans danger à relancer.

-- 1. GUICHET EXPRESS ---------------------------------------------------------
-- Ventes officielles courtes (3 à 6 min), une nouvelle par minute tant que des joueurs sont connectés.
alter table public.auctions add column if not exists express boolean not null default false;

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
  st := greatest(10, (round((case r when 'C' then 100 when 'N' then 250 when 'R' then 800 else 3000 end) * 0.4 * q / 10.0) * 10)::int);
  dur := 180 + floor(random() * 181)::int;   -- 3 à 6 minutes
  insert into auctions (card, seller, house, start_price, ends_at, seller_done, qty, express)
  values (cid, null, true, st, now() + make_interval(secs => dur), true, q, true);
end $$;
revoke all on function public.run_express() from public, anon, authenticated;

select cron.unschedule(jobid) from cron.job where jobname = 'ferropolis-guichet-express';
select cron.schedule('ferropolis-guichet-express', '* * * * *', $$select public.run_express()$$);

-- 2. TABLEAU DES DÉPARTS -----------------------------------------------------
create table if not exists public.events (
  id bigserial primary key,
  at timestamptz not null default now(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  pseudo text not null,
  kind text not null check (kind in ('tirage', 'titre', 'adjuge', 'quiz')),
  card text references public.cards(id) on delete cascade,
  n int
);
create index if not exists events_at on public.events (at desc);
alter table public.events enable row level security;
drop policy if exists "tableau visible" on public.events;
create policy "tableau visible" on public.events for select to authenticated using (true);

do $$ begin
  alter publication supabase_realtime add table public.events;
exception when duplicate_object then null; end $$;

create or replace function public.post_event(p_kind text, p_card text, p_n int)
returns void language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); ps text;
begin
  if uid is null then raise exception 'auth'; end if;
  if p_kind not in ('tirage', 'titre', 'adjuge', 'quiz') then raise exception 'kind'; end if;
  if p_card is not null and not exists (select 1 from cards where id = p_card) then raise exception 'carte'; end if;
  -- au plus 15 annonces par joueur et par tranche de 10 minutes
  if (select count(*) from events where user_id = uid and at > now() - interval '10 minutes') >= 15 then return; end if;
  select pseudo into ps from profiles where id = uid;
  if ps is null then return; end if;
  insert into events (user_id, pseudo, kind, card, n) values (uid, ps, p_kind, p_card, least(greatest(coalesce(p_n, 0), 0), 10000000));
  delete from events where at < now() - interval '3 days';
end $$;
revoke all on function public.post_event(text, text, int) from public, anon;
grant execute on function public.post_event(text, text, int) to authenticated;
