-- Ferropolis · mise à jour 13 : Patrimoine ferroviaire (chantiers collectifs de rénovation)
-- Chaque ligne fermée est un chantier commun : les propriétaires y versent des jetons,
-- la cagnotte commune fait monter le niveau de rénovation (5 niveaux).
-- À coller dans Supabase > SQL Editor > New query, puis Run. Sans danger à relancer.

create table if not exists public.heritage (
  site text primary key,
  fund bigint not null default 0,
  updated_at timestamptz not null default now()
);
create table if not exists public.heritage_owners (
  site text not null,
  user_id uuid not null references public.profiles(id) on delete cascade,
  given bigint not null default 0,
  since timestamptz not null default now(),
  primary key (site, user_id)
);
alter table public.heritage enable row level security;
alter table public.heritage_owners enable row level security;
drop policy if exists "patrimoine visible" on public.heritage;
create policy "patrimoine visible" on public.heritage for select to authenticated using (true);
drop policy if exists "proprietaires visibles" on public.heritage_owners;
create policy "proprietaires visibles" on public.heritage_owners for select to authenticated using (true);

do $$ begin alter publication supabase_realtime add table public.heritage;
exception when duplicate_object then null; end $$;

-- Acheter la ligne « en ruine » (le prix en jetons est retiré côté jeu)
create or replace function public.heritage_buy(p_site text)
returns void language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid();
begin
  if uid is null then raise exception 'auth'; end if;
  if p_site !~ '^h:[0-9]{6}$' then raise exception 'site'; end if;
  insert into heritage_owners (site, user_id) values (p_site, uid) on conflict do nothing;
  insert into heritage (site) values (p_site) on conflict do nothing;
end $$;

-- Verser des jetons au chantier (réservé aux propriétaires)
create or replace function public.heritage_give(p_site text, p_amount int)
returns bigint language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); f bigint;
begin
  if uid is null then raise exception 'auth'; end if;
  if p_amount is null or p_amount < 100 or p_amount > 10000000 then raise exception 'montant'; end if;
  update heritage_owners set given = given + p_amount where site = p_site and user_id = uid;
  if not found then raise exception 'proprio'; end if;
  insert into heritage (site, fund) values (p_site, p_amount)
  on conflict (site) do update set fund = heritage.fund + p_amount, updated_at = now()
  returning fund into f;
  return f;
end $$;
revoke all on function public.heritage_buy(text) from public, anon;
revoke all on function public.heritage_give(text, int) from public, anon;
grant execute on function public.heritage_buy(text) to authenticated;
grant execute on function public.heritage_give(text, int) to authenticated;

-- Tableau des départs : nouvelle annonce « rénovation » avec un texte libre (nom de la ligne)
alter table public.events add column if not exists txt text;
alter table public.events drop constraint if exists events_kind_check;
alter table public.events add constraint events_kind_check check (kind in ('tirage', 'titre', 'adjuge', 'quiz', 'renov'));

drop function if exists public.post_event(text, text, int);
create or replace function public.post_event(p_kind text, p_card text, p_n int, p_txt text default null)
returns void language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); ps text;
begin
  if uid is null then raise exception 'auth'; end if;
  if p_kind not in ('tirage', 'titre', 'adjuge', 'quiz', 'renov') then raise exception 'kind'; end if;
  if p_card is not null and not exists (select 1 from cards where id = p_card) then raise exception 'carte'; end if;
  if (select count(*) from events where user_id = uid and at > now() - interval '10 minutes') >= 15 then return; end if;
  select pseudo into ps from profiles where id = uid;
  if ps is null then return; end if;
  insert into events (user_id, pseudo, kind, card, n, txt)
  values (uid, ps, p_kind, p_card, least(greatest(coalesce(p_n, 0), 0), 10000000), left(p_txt, 120));
  delete from events where at < now() - interval '3 days';
end $$;
revoke all on function public.post_event(text, text, int, text) from public, anon;
grant execute on function public.post_event(text, text, int, text) to authenticated;
