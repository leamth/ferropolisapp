-- =====================================================================
--  FERROPOLIS · mise à jour 4 : profil, amis et échanges entre amis
--  À coller dans Supabase > SQL Editor > New query, puis Run.
--  Peut être relancé sans risque : il ne supprime aucune donnée.
-- =====================================================================

-- ---------- Profil : photo, gare et ligne favorites -------------------
alter table public.profiles add column if not exists avatar   text check (avatar is null or char_length(avatar) <= 300);
alter table public.profiles add column if not exists fav_gare text references public.cards on delete set null;
alter table public.profiles add column if not exists fav_line text references public.cards on delete set null;

-- ---------- Photos de profil (Supabase Storage) -----------------------
-- Dossier public « avatars » : chaque joueur ne peut déposer que SA photo (<son id>.webp, 512 Ko max).
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('avatars', 'avatars', true, 524288, array['image/webp'])
on conflict (id) do update set public = true, file_size_limit = 524288, allowed_mime_types = array['image/webp'];

drop policy if exists "avatars : je dépose la mienne" on storage.objects;
create policy "avatars : je dépose la mienne" on storage.objects for insert to authenticated
  with check (bucket_id = 'avatars' and name = auth.uid()::text || '.webp');
drop policy if exists "avatars : je remplace la mienne" on storage.objects;
create policy "avatars : je remplace la mienne" on storage.objects for update to authenticated
  using (bucket_id = 'avatars' and name = auth.uid()::text || '.webp')
  with check (bucket_id = 'avatars' and name = auth.uid()::text || '.webp');
drop policy if exists "avatars : je vois la mienne" on storage.objects;
create policy "avatars : je vois la mienne" on storage.objects for select to authenticated
  using (bucket_id = 'avatars' and name = auth.uid()::text || '.webp');

-- ---------- Amis ------------------------------------------------------
create table if not exists public.friends (
  id         uuid primary key default gen_random_uuid(),
  from_id    uuid not null references auth.users on delete cascade,
  to_id      uuid not null references auth.users on delete cascade,
  status     text not null default 'pending' check (status in ('pending','accepted')),
  created_at timestamptz not null default now(),
  check (from_id <> to_id)
);
create unique index if not exists friends_pair on public.friends (least(from_id, to_id), greatest(from_id, to_id));

-- ---------- Échanges entre amis ---------------------------------------
create table if not exists public.trades (
  id         uuid primary key default gen_random_uuid(),
  from_id    uuid not null references auth.users on delete cascade,
  to_id      uuid not null references auth.users on delete cascade,
  give_card  text not null references public.cards,
  want_card  text not null references public.cards,
  status     text not null default 'pending' check (status in ('pending','accepted','declined','cancelled')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists trades_from on public.trades (from_id);
create index if not exists trades_to   on public.trades (to_id);

-- Lecture : chacun ne voit que ce qui le concerne. Écriture : uniquement par les fonctions ci-dessous.
alter table public.friends enable row level security;
alter table public.trades  enable row level security;
drop policy if exists "mes amitiés" on public.friends;
create policy "mes amitiés" on public.friends for select to authenticated using (auth.uid() in (from_id, to_id));
drop policy if exists "mes échanges" on public.trades;
create policy "mes échanges" on public.trades for select to authenticated using (auth.uid() in (from_id, to_id));

-- Nombre d'exemplaires d'une carte dans la sauvegarde d'un joueur
create or replace function public.owned(p_user uuid, p_card text)
returns int language sql stable security definer set search_path = public as $$
  select coalesce((select case when (s.state -> 'col' ->> p_card) ~ '^[0-9]+$'
                               then (s.state -> 'col' ->> p_card)::int else 0 end
                     from saves s where s.user_id = p_user), 0);
$$;

create or replace function public.are_friends(a uuid, b uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from friends
                  where status = 'accepted'
                    and least(from_id, to_id) = least(a, b)
                    and greatest(from_id, to_id) = greatest(a, b));
$$;

-- Demande d'ami par pseudo (si l'autre t'avait déjà demandé, vous devenez amis directement)
create or replace function public.friend_request(p_pseudo text)
returns text language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); t uuid; r friends;
begin
  if me is null then return 'connexion'; end if;
  select id into t from profiles where lower(pseudo) = lower(trim(p_pseudo));
  if t is null then return 'introuvable'; end if;
  if t = me then return 'toi'; end if;
  select * into r from friends
   where least(from_id, to_id) = least(me, t) and greatest(from_id, to_id) = greatest(me, t);
  if found then
    if r.status = 'accepted' then return 'deja'; end if;
    if r.from_id = me then return 'envoyee'; end if;
    update friends set status = 'accepted' where id = r.id;
    return 'acceptee';
  end if;
  if (select count(*) from friends where me in (from_id, to_id)) >= 200 then return 'trop'; end if;
  insert into friends (from_id, to_id) values (me, t);
  return 'envoyee';
end $$;

create or replace function public.friend_respond(p_id uuid, p_accept boolean)
returns text language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if p_accept then
    update friends set status = 'accepted' where id = p_id and to_id = me and status = 'pending';
  else
    delete from friends where id = p_id and to_id = me and status = 'pending';
  end if;
  return case when found then 'ok' else 'introuvable' end;
end $$;

-- Retirer un ami (ou annuler une demande envoyée) : les échanges en attente entre vous sont annulés
create or replace function public.friend_remove(p_other uuid)
returns text language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  delete from friends
   where least(from_id, to_id) = least(me, p_other) and greatest(from_id, to_id) = greatest(me, p_other);
  update trades set status = 'cancelled', updated_at = now()
   where status = 'pending' and ((from_id = me and to_id = p_other) or (from_id = p_other and to_id = me));
  return 'ok';
end $$;

-- Proposer un échange : une carte contre une carte de même rareté, entre amis
create or replace function public.trade_propose(p_to uuid, p_give text, p_want text)
returns text language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); rg text; rw text;
begin
  if me is null then return 'connexion'; end if;
  if not are_friends(me, p_to) then return 'pas_ami'; end if;
  select rar into rg from cards where id = p_give;
  select rar into rw from cards where id = p_want;
  if rg is null or rw is null or p_give = p_want then return 'carte'; end if;
  if rg <> rw then return 'rarete'; end if;
  if owned(me, p_give) < 1 then return 'pas_carte'; end if;
  if owned(p_to, p_want) < 1 then return 'ami_pas_carte'; end if;
  if (select count(*) from trades where from_id = me and status = 'pending') >= 10 then return 'trop'; end if;
  insert into trades (from_id, to_id, give_card, want_card) values (me, p_to, p_give, p_want);
  return 'ok';
end $$;

create or replace function public.trade_respond(p_id uuid, p_accept boolean)
returns text language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); t trades;
begin
  select * into t from trades where id = p_id and to_id = me and status = 'pending' for update;
  if not found then return 'introuvable'; end if;
  if p_accept then
    if owned(me, t.want_card) < 1 then return 'pas_carte'; end if;
    update trades set status = 'accepted', updated_at = now() where id = p_id;
  else
    update trades set status = 'declined', updated_at = now() where id = p_id;
  end if;
  return 'ok';
end $$;

create or replace function public.trade_cancel(p_id uuid)
returns text language plpgsql security definer set search_path = public as $$
begin
  update trades set status = 'cancelled', updated_at = now()
   where id = p_id and from_id = auth.uid() and status = 'pending';
  return case when found then 'ok' else 'introuvable' end;
end $$;

-- Celui qui a proposé récupère le résultat (une seule fois) : la ligne est alors effacée
create or replace function public.trade_claim(p_id uuid)
returns text language plpgsql security definer set search_path = public as $$
declare s text;
begin
  delete from trades where id = p_id and from_id = auth.uid() and status <> 'pending' returning status into s;
  return s;
end $$;

-- Tout ce qu'il faut pour la page Profil : amis (avec leur progression), demandes, échanges
create or replace function public.my_social()
returns jsonb language sql stable security definer set search_path = public as $$
  with fr as (
    select f.*, case when f.from_id = auth.uid() then f.to_id else f.from_id end as other
      from friends f where auth.uid() in (f.from_id, f.to_id))
  select jsonb_build_object(
    'friends', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', p.id, 'pseudo', p.pseudo, 'color', p.color, 'avatar', p.avatar,
               'fav_gare', p.fav_gare, 'fav_line', p.fav_line, 'since', p.created_at, 'seen', p.seen_at,
               'sil', case when jsonb_typeof(s.state -> 'sil') = 'number' then floor((s.state ->> 'sil')::numeric) else 0 end,
               'col', coalesce(s.state -> 'col', '{}'::jsonb)) order by lower(p.pseudo))
        from fr join profiles p on p.id = fr.other left join saves s on s.user_id = p.id
       where fr.status = 'accepted'), '[]'::jsonb),
    'incoming', coalesce((
      select jsonb_agg(jsonb_build_object('rid', fr.id, 'id', p.id, 'pseudo', p.pseudo, 'color', p.color, 'avatar', p.avatar))
        from fr join profiles p on p.id = fr.other
       where fr.status = 'pending' and fr.to_id = auth.uid()), '[]'::jsonb),
    'outgoing', coalesce((
      select jsonb_agg(jsonb_build_object('rid', fr.id, 'id', p.id, 'pseudo', p.pseudo, 'color', p.color, 'avatar', p.avatar))
        from fr join profiles p on p.id = fr.other
       where fr.status = 'pending' and fr.from_id = auth.uid()), '[]'::jsonb),
    'trades', coalesce((
      select jsonb_agg(to_jsonb(t) order by t.created_at desc)
        from trades t where auth.uid() in (t.from_id, t.to_id)), '[]'::jsonb));
$$;

revoke all on function public.owned(uuid, text)            from public, anon, authenticated;
revoke all on function public.are_friends(uuid, uuid)      from public, anon, authenticated;
revoke all on function public.friend_request(text)         from public, anon;
revoke all on function public.friend_respond(uuid, boolean) from public, anon;
revoke all on function public.friend_remove(uuid)          from public, anon;
revoke all on function public.trade_propose(uuid, text, text) from public, anon;
revoke all on function public.trade_respond(uuid, boolean) from public, anon;
revoke all on function public.trade_cancel(uuid)           from public, anon;
revoke all on function public.trade_claim(uuid)            from public, anon;
revoke all on function public.my_social()                  from public, anon;
grant execute on function public.friend_request(text)         to authenticated;
grant execute on function public.friend_respond(uuid, boolean) to authenticated;
grant execute on function public.friend_remove(uuid)          to authenticated;
grant execute on function public.trade_propose(uuid, text, text) to authenticated;
grant execute on function public.trade_respond(uuid, boolean) to authenticated;
grant execute on function public.trade_cancel(uuid)           to authenticated;
grant execute on function public.trade_claim(uuid)            to authenticated;
grant execute on function public.my_social()                  to authenticated;
