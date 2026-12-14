# Ferropolis

Jeu de collection de cartes sur les gares et les lignes ferroviaires françaises — https://ferropolis.app

## Organisation
- `site/` : le site publié tel quel par Netlify (index.html, config.js, photos, fond de carte).
- `src/` : sources. `src/template_online.html` est le code du jeu ; `python3 src/build.py` reconstruit `site/index.html` en y injectant les données de `src/data/`.
- `supabase/` : scripts SQL. `schema.sql` pour une première installation ; les `maj-*.sql` sont des mises à jour à exécuter une fois, dans l'ordre, dans Supabase > SQL Editor (elles peuvent être relancées sans risque).

## Mise en ligne
Chaque envoi sur la branche `main` est publié automatiquement par Netlify (ferropolis.app).
En cas de problème : Netlify > Deploys > choisir une version précédente > « Publish deploy ».

## Réglages
- `site/config.js` : adresse du projet Supabase et clé publique (anon / publishable). Ne jamais y mettre la clé secrète (service_role).
- Boutique : `SHOP_OPEN` dans `src/template_online.html` (false pendant la phase de test).
- Régions ouvertes : table `game_config` dans Supabase (colonne `open_regions`, ex. `{NAQ,OCC}`).
