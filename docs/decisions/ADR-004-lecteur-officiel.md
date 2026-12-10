# ADR-004 — Combats affichés par le lecteur officiel de Leek Wars

- **Statut** : accepté le 2026-12-10 (décision de l'éleveur).
- **Modifie** la règle « pas de rejeu graphique des combats » : HQ n'écrit toujours pas de rejeu, il affiche celui du jeu.

## Décision

« Voir le combat » (analyse d'un combat, bloc « Aller plus loin ») ouvre en plein écran le lecteur du client officiel
[leek-wars/leek-wars](https://github.com/leek-wars/leek-wars), monté seul (sans le reste du site) et nourri par le rapport
du combat que HQ détient.

## Séparation (GPL v3)

- Le lecteur est un **programme séparé** sous GPL v3, dans le dossier `lecteur/` (licence, `build.sh`, fichiers ajoutés au
  client dans `overlay/`). Simple agrégation : rien sous `lib/` ni `functions/` ne l'importe. Un seul fichier du client
  officiel est copié dans le dépôt, sous forme réduite : `overlay/vite.lecteur.config.ts`, dérivé de son `vite.config.ts`
  (en-tête GPL §5a : origine, commit, date de modification). Le reste n'est pas copié : `build.sh` le clone au commit épinglé.
- Il est servi par un **second site Hosting**, `leekwars-ais-prod-lecteur` (cible `lecteur`), sur une autre origine que
  l'app : l'app porte la connexion Google, le code tiers ne partage pas son origine. L'app l'affiche dans une iframe
  (`sandbox="allow-scripts allow-same-origin"`, web) ou une WebView restreinte à son hôte (Android).
- Le workflow « Déploiement Firebase » le construit dans un job à part, sans secret ; un échec du build donne un
  avertissement et l'app se déploie quand même. Les identifiants de site sont globaux à Firebase et l'app code en dur
  l'origine du lecteur : avant toute mise en ligne, le job de l'app vérifie que le site appartient au projet
  (`hosting:sites:get`, sinon `hosting:sites:create`) et **échoue** s'il ne l'est pas et ne peut pas l'être (identifiant pris
  ailleurs, droits), plutôt que de déployer une app pointant sur un site étranger. Le job qui déploie le lecteur, fiable,
  revérifie l'artefact du build (`lecteur.html` présent, ni `image/` ni `sound/`, aucun lien symbolique, 80 Mo au plus).

## Images et sons

Le lecteur charge ses images et ses sons par `/image/…` et `/sound/…` sur sa propre origine. leekwars.com n'envoie pas
d'en-tête CORS : la fonction `lwAsset` les relaie depuis leekwars.com (liste fermée d'extensions, chemin strict, type et
signature vérifiés, taille bornée, cache CDN d'un mois). L'auteur du jeu (Pilow) a donné son accord pour ce relais le
10 décembre 2026 (rapporté par l'éleveur). Les corps de poireaux (`/image/leek/svg/…`) sont générés par son serveur.
Les polices du client sont copiées au build (`fonts/`). Les avatars ne sont pas relayés (repli sur l'avatar vide).

## Protocole

1. L'app lit le rapport par `fightForPlayer({fightId, test?})` : combat de l'appelant (même contrôle que `analyzeFight`),
   rapport rangé (`fightRaw`) ou `fight/get` public, 4 Mo au plus, sans journal d'IA.
2. Elle charge `https://leekwars-ais-prod-lecteur.web.app/lecteur.html?origin=<origine autorisée>`. `?origin=` est
   obligatoire et n'est accepté que dans une liste fermée : `https://leekwars-ais-prod.web.app`,
   `https://leekwars-ais-prod.firebaseapp.com` (web) ou l'origine propre du lecteur (Android). Sinon le lecteur n'écoute
   aucun message et affiche un message sobre. Il n'existe pas d'autre mode (plus de `?report=<url>`).
3. Le lecteur annonce `{type: 'kassleek:ready'}` : à la page parente avec `?origin=` pour cible (web, jamais `*`), ou au
   canal `KassleekHQ` (WebView Android).
4. Web : l'app n'accepte ce message que de l'iframe et de l'origine exacte du lecteur, puis envoie
   `{type: 'kassleek:fight', fight}` avec cette origine pour cible (jamais `*`). Android : `?origin=` vaut l'origine du
   lecteur, et l'app exécute `window.postMessage(<JSON>, <origine du lecteur>)` dans la page.
5. Pas de « prêt » en 15 s : « lecteur indisponible », avec « Voir sur Leek Wars ».

Le site du lecteur envoie `X-Content-Type-Options: nosniff` partout ; sur ses pages HTML, `Content-Security-Policy:
frame-ancestors` limité aux origines de l'app (`web.app` et `firebaseapp.com`) et `connect-src 'self'` (le lecteur ne fait de
requête qu'à `gamedata.json` ; images et sons sont des éléments `img`/`audio`, hors `connect-src`). Sous `/image/**` et
`/sound/**`, Hosting pose la même CSP fermée que `lwAsset` (`default-src 'none'; style-src 'unsafe-inline'; sandbox`) : que
Hosting remplace l'en-tête de la fonction ou s'y ajoute, la CSP effective reste fermée. Les fichiers hachés (`/assets/…`)
sont gardés un an. `lwAsset` refuse toute URL portant une chaîne de requête et ne suit aucune redirection.

## Ce qui casse si le client officiel évolue

- Le commit épinglé fige le client : rien ne change tant qu'on ne le déplace pas. Le déplacer peut casser `main.ts`
  (plugins, composants globaux, i18n recopiés de `model/vue.ts`), `vite.lecteur.config.ts` (copie réduite de
  `vite.config.ts`) ou le composant `player` (props `fight`, `no-report`).
- Un nouveau format de rapport (`fight/get`) ou de catalogue (`data/get-all`, figé au build dans `gamedata.json`) peut
  rendre le lecteur épinglé incapable de jouer un combat récent : reconstruire, ou déplacer le commit.
- Une image ou un son déplacé sur leekwars.com, ou une nouvelle extension, donne un 404 du relais (liste fermée).
