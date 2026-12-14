-- =====================================================================
--  FERROPOLIS · mise à jour 2 : classement et collection des joueurs
--  À coller dans Supabase > SQL Editor > New query, puis Run.
--  Peut être relancé sans risque.
-- =====================================================================

-- Classement : nombre de cartes différentes et de Légendaires de chaque joueur.
create or replace function public.leaderboard()
returns table (id uuid, pseudo text, color text, cards int, legends int)
language sql stable security definer set search_path = public as $$
  select p.id, p.pseudo, p.color,
         coalesce(x.cards, 0)::int, coalesce(x.legends, 0)::int
    from profiles p
    left join lateral (
      select count(*) as cards,
             count(*) filter (where c.rar = 'L') as legends
        from saves s
        cross join lateral jsonb_each_text(coalesce(s.state -> 'col', '{}'::jsonb)) e
        join cards c on c.id = e.key
       where s.user_id = p.id
         and e.value ~ '^[0-9]+$' and e.value::int > 0
    ) x on true
   order by 4 desc, 5 desc, p.created_at asc
   limit 200;
$$;

-- Collection d'un joueur (pseudo, couleur, cartes possédées) pour l'afficher aux autres.
create or replace function public.player_collection(p_id uuid)
returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
           'pseudo', p.pseudo,
           'color',  p.color,
           'since',  p.created_at,
           'col',    coalesce((select s.state -> 'col' from saves s where s.user_id = p.id), '{}'::jsonb))
    from profiles p
   where p.id = p_id;
$$;

revoke all on function public.leaderboard() from public, anon;
revoke all on function public.player_collection(uuid) from public, anon;
grant execute on function public.leaderboard() to authenticated;
grant execute on function public.player_collection(uuid) to authenticated;
