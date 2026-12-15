-- Ferropolis · mise à jour 8 : seule la fonction save_state peut écrire une sauvegarde.
-- Empêche une ancienne version du site restée ouverte (autre onglet, téléphone) d'écraser ta partie.
drop policy if exists "je crée ma sauvegarde" on public.saves;
drop policy if exists "je modifie ma sauvegarde" on public.saves;
