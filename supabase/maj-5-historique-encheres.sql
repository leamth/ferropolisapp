-- =====================================================================
--  FERROPOLIS · mise à jour 5 : historique des enchères (qui a enchéri, combien, quand)
--  À coller dans Supabase > SQL Editor > New query, puis Run. Peut être relancé sans risque.
-- =====================================================================

create table if not exists public.bids (
  id         bigint generated always as identity primary key,
  auction_id uuid not null references public.auctions on delete cascade,
  bidder     uuid references auth.users on delete set null,
  amount     int  not null,
  created_at timestamptz not null default now()
);
create index if not exists bids_auction on public.bids (auction_id, created_at desc);

-- Lecture pour tous les joueurs connectés ; écriture uniquement par place_bid ci-dessous.
alter table public.bids enable row level security;
drop policy if exists "historique lisible" on public.bids;
create policy "historique lisible" on public.bids for select to authenticated using (true);

-- place_bid enregistre désormais chaque offre dans l'historique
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
  insert into bids (auction_id, bidder, amount) values (p_id, uid, p_amount);
  return query
  update auctions set bid = p_amount, bidder = uid, bids = bids + 1,
         ends_at = case when ends_at - now() < interval '60 seconds' then now() + interval '60 seconds' else ends_at end
   where id = p_id returning *;
end $$;
revoke all on function public.place_bid(uuid,int) from public, anon;
grant execute on function public.place_bid(uuid,int) to authenticated;
