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
Les polices du client sont copiées au build (`fonts/`).

Suffixes de version : le client ajoute une chaîne de requête à ses images, `?0` à toute texture du jeu (constructeur de
`Texture`, `src/component/player/game/texture.ts`), `?2` aux chapeaux et drapeaux (`?2?0` pour un chapeau en texture),
`?<avatar_changed>` aux avatars ; les sons n'en ont pas. Après le durcissement du 10 décembre, `lwAsset` répondait 404 à
toutes ces URL : grille vide, ni décor, ni poireau, ni icône (relevé en ligne le 11 décembre, 65 images en 404 ; reproduit en
local avec l'ancien relais). Depuis le 11 décembre, un chemin accepté suivi d'un à trois nombres (`?N`, 12 chiffres au plus
chacun) reçoit une redirection permanente (301, gardée une semaine par le navigateur et un mois par le CDN) vers le même
chemin sans chaîne de requête, sans aucun appel à Leek Wars ; toute chaîne de requête d'au plus 200 caractères est redirigée de même, car Hosting ne la transmet pas telle quelle à la fonction (une règle limitée aux formes exactes du client ne reconnaissait aucune requête réelle, constaté en ligne le 11 décembre 2026) ; un chemin refusé reste un 404 `no-store`. Faire
varier le suffixe ne contourne donc pas le cache : le fichier n'est relayé et gardé que sous son chemin nu. La redirection
reste sur la même origine : les textures, chargées en `crossOrigin = "anonymous"`, se dessinent dans le canvas.

Les avatars des éleveurs (fichiers envoyés par des joueurs) sont relayés depuis le 11 décembre 2026 : `/avatar/**` est
réécrit vers `lwAsset`, qui n'accepte que `/avatar/<id>.png` (identifiant numérique, PNG seul, jamais de SVG), demande
`https://leekwars.com/avatar/<id>.png` et applique les mêmes contrôles. Le compteur `?<avatar_changed>` est ôté par la
redirection : un avatar changé garde le même chemin, d'où un cache d'un jour seulement pour les avatars.
Un éleveur sans avatar (404 de Leek Wars) retombe sur l'avatar vide.

## Protocole

1. L'app lit le rapport par `fightForPlayer({fightId, test?, tournoi?, jeu?})` : combat de l'appelant (même contrôle que `analyzeFight` ;
   pour un combat d'un tournoi du jeu, `jeu`, le combat doit figurer dans un tournoi de l'appelant gardé par `classicTournamentFights`),
   rapport rangé (`fightRaw`) ou `fight/get` public, 4 Mo au plus, sans journal d'IA (voir « Journaux d'IA »).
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
requête qu'à `gamedata.json` ; images et sons sont des éléments `img`/`audio`, hors `connect-src`). Sous `/image/**`,
`/avatar/**` et `/sound/**`, Hosting pose la même CSP fermée que `lwAsset` (`default-src 'none'; style-src 'unsafe-inline'; sandbox`) : que
Hosting remplace l'en-tête de la fonction ou s'y ajoute, la CSP effective reste fermée. Les fichiers hachés (`/assets/…`)
sont gardés un an. `lwAsset` ne relaie aucune URL portant une chaîne de requête (suffixe de version : redirection vers le chemin nu ;
autre : 404) et ne suit aucune redirection de leekwars.com.

Son : sur le web, l'iframe délègue `autoplay` ; sur Android, la WebView est réglée sans geste requis pour les médias
(`AndroidWebViewController.setMediaPlaybackRequiresUserGesture(false)`, paquet `webview_flutter_android`), sinon le lecteur
restait muet.

## Journaux d'IA

Décidé le 11 décembre 2026 : le lecteur ne reçoit pas les journaux de l'IA. Le lecteur officiel ne les affiche que si un
éleveur est connecté (`store.state.farmer`) et les demande lui-même à `fight/get-logs` : il faudrait simuler une connexion
dans le code tiers et y intercepter `LeekWars.get`, au risque de déclencher d'autres appels du client et de casser au
moindre changement du commit épinglé. Les journaux sont une donnée privée de l'éleveur, que l'on enverrait à du code tiers
sur une autre origine, alors que l'« Analyse du combat » de HQ les lit déjà. Pour y revenir : seuls les journaux des comptes
de l'appelant (propriété vérifiée par `fightForPlayer`), taille bornée, remis par le même `postMessage` à origine fermée.

## Ce qui casse si le client officiel évolue

- Le commit épinglé fige le client : rien ne change tant qu'on ne le déplace pas. Le déplacer peut casser `main.ts`
  (plugins, composants globaux, i18n recopiés de `model/vue.ts`), `vite.lecteur.config.ts` (copie réduite de
  `vite.config.ts`) ou le composant `player` (props `fight`, `no-report`).
- Un nouveau format de rapport (`fight/get`) ou de catalogue (`data/get-all`, figé au build dans `gamedata.json`) peut
  rendre le lecteur épinglé incapable de jouer un combat récent : reconstruire, ou déplacer le commit.
- Une image ou un son déplacé sur leekwars.com, ou une nouvelle extension, donne un 404 du relais (liste fermée).
