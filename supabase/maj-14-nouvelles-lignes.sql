-- Ferropolis · mise à jour 14 : 9 nouvelles lignes (tracés plus fidèles au réseau réel)
-- À coller dans Supabase > SQL Editor > New query, puis Run. Sans danger à relancer.
insert into public.cards (id, rar, reg) values
('l:539000','C','NAQ'),
('l:601000','C','NAQ'),
('l:718000','N','NAQ'),
('l:656000','C','NAQ'),
('l:893000','N','ARA'),
('l:787000','C','ARA'),
('l:906000','C','ARA'),
('l:770000','N','ARA'),
('l:888000','C','ARA')
on conflict (id) do update set rar = excluded.rar, reg = excluded.reg;
