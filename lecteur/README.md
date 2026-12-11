# Lecteur de combat Leek Wars pour Kass'leek HQ

Page autonome qui rejoue un combat Leek Wars à partir de son rapport. C'est le lecteur du client officiel
[leek-wars/leek-wars](https://github.com/leek-wars/leek-wars) (Copyright (c) 2016-2026, Pilow, licence GPL v3),
monté seul, sans le reste du site.

Ce dossier est un **programme séparé** de l'app Kass'leek HQ, distribué à côté d'elle dans le même dépôt (simple
agrégation) : rien sous `lib/` ni `functions/` ne l'importe. Il est servi par un second site Hosting
(`leekwars-ais-prod-lecteur`), sur une autre origine que l'app, qui l'affiche dans une iframe (web) ou une WebView
(Android). Décision : `docs/decisions/ADR-004-lecteur-officiel.md`.

## Ce que contient ce dossier

Uniquement ce qui est ajouté au client officiel (dossier `overlay/`, ajouts du 10 décembre 2026) :

- `lecteur.html` : page d'entrée.
- `src/lecteur/main.ts` : monte le composant lecteur du client officiel.
- `src/lecteur/lecteur.vue` : reçoit le rapport du combat par `postMessage`.
- `vite.lecteur.config.ts` : copie réduite à cette seule entrée de `vite.config.ts` du client officiel (en-tête GPL §5a).

Les autres fichiers du client officiel ne sont ni copiés ni modifiés. `build.sh` le clone au commit épinglé, y pose ces
fichiers et construit.

## Construire

```
lecteur/build.sh
```

Il faut git, node, npm, curl et le réseau vers github.com, le registre npm et leekwars.com. Sortie : `lecteur/dist-lecteur/`
(`lecteur.html`, `assets/`, `fonts/`, `gamedata.json`, `LICENSE.txt`), à servir à la racine d'un site : le lecteur charge ses
images, les avatars des éleveurs et ses sons par `/image/…`, `/avatar/…` et `/sound/…`, que le site relaie depuis
leekwars.com (fonction `lwAsset` de HQ).
Le workflow « Déploiement Firebase » le construit dans un job sans secret ; un échec n'empêche pas le déploiement de l'app.

## Protocole

`?origin=` est obligatoire et doit être dans une liste fermée : `https://leekwars-ais-prod.web.app`,
`https://leekwars-ais-prod.firebaseapp.com` (app web) ou l'origine propre du lecteur (WebView Android). Sinon la page
n'écoute rien et affiche un message. La page annonce `{type: 'kassleek:ready'}` à la page parente, à cette seule origine
(jamais `*`) ; sans page parente (WebView Android), elle appelle le canal `KassleekHQ.postMessage('kassleek:ready')`.
Elle attend ensuite `{type: 'kassleek:fight', fight}` venant de l'origine `?origin=`, où `fight` est la réponse de l'API
`fight/get` de Leek Wars, sans journal d'IA (le lecteur n'affiche donc pas la console des journaux ; choix expliqué dans
l'ADR-004).

## Licence et crédits

Programme distribué sous licence GPL v3 (fichier `LICENSE`), comme le client officiel dont il dérive.
Les images et les sons du jeu appartiennent à Leek Wars et sont relayés avec l'accord de son auteur ; plusieurs sons
viennent de tiers sous licences CC BY et CC0, crédités dans la page « À propos » du client officiel
(`src/component/about/about.vue`).
