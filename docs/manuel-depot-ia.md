# Manuel — brancher son dépôt d'IA sur Kass'leek HQ

Chaque utilisateur choisit le dépôt GitHub qui porte les IA de ses poireaux (menu ⋮ › « Mon dépôt d'IA »).
L'app s'en sert pour :

- **Déploiement des IA**, au choix dans l'écran Déploiement : en mode « Workflow GitHub », elle lance le workflow
  `deploy-leek.yml` du dépôt et suit ses runs et ses tags `leek-*` ; en mode « HQ », elle lit le dépôt et écrit elle-même
  les IA sur tes comptes, avec les mots de passe enregistrés dans l'app.
- **Recommandations de configuration et de speechs** : elle lit `src/Main/<Poireau>_Book.ts`,
  `src/Classes/Plannification/WeightLevels.ts` et `src/Toolbox/Speeches.ts`. Depuis J9, ce circuit n'a plus de
  bouton dans l'app (il revient en J11/J12) ; les conseils de capital, d'arme et de puce de la fiche du poireau
  n'utilisent pas le dépôt.
- **Tickets** : une recommandation de configuration ou de speechs devient une issue dans ce dépôt (sans bouton
  depuis J9, comme ci-dessus).
- **Comparer avec la version actuelle** (analyse d'un combat) : elle lance le workflow `rejeu-tour.yml` du dépôt
  (`workflow_dispatch`, entrées `fight`, `turns`, `leek`, `ref`, `demande` ; run nommé « Rejeu <demande> … »), puis lit son
  artefact `rejeu-<demande>` (`resultat.json`, format `rejeu-tour/1`). Il faut la permission Actions *Read and write*.
  30 comparaisons par jour.
- **Revue des combats** (Analyse › « Lancer la revue ») : elle lit, si elle existe, la fiche `docs/avant-de-juger.md`
  (comment l'IA choisit, comment lire chaque ligne du journal ; voir plus bas), les issues étiquetées `wontfix` ou
  `traitement-valide` (titre, état, dernier commentaire) et la liste du dossier `refactoring/`. Il faut Contents et Issues
  en lecture ; sans dépôt ou sans fiche, la revue tourne quand même et le dit.

L'administrateur garde `ChinaFred/Leekwars-AIs` et le jeton du serveur tant qu'il n'en choisit pas un autre.
L'import quotidien de l'archive des combats ne lit que ce dépôt-là, pour les comptes de l'administrateur.

## 1. Créer le dépôt

Fork du dépôt modèle, public : <https://github.com/ChinaFred/Leekwars-AIs/fork>. Le fork garde le code des IA,
les scripts garden (`LWGarden/`) et les workflows. Un dépôt écrit de zéro doit au moins avoir
`.github/workflows/deploy-leek.yml`, avec un déclenchement `workflow_dispatch` et une entrée booléenne `supprimer`.

Sur un fork, GitHub désactive les Actions : onglet **Actions** du dépôt › « I understand my workflows, go ahead
and enable them ».

## 2. Secrets Leek Wars du dépôt

Dans le dépôt : **Settings › Secrets and variables › Actions › New repository secret**.

| Secret | Obligatoire | Contenu |
|---|---|---|
| `LEEKWARS_LOGIN` | oui, avec le mot de passe | identifiant du compte principal Leek Wars |
| `LEEKWARS_PASSWORD` | oui, avec l'identifiant | mot de passe de ce compte |
| `LEEKWARS_API_KEY` | à la place des deux précédents | clé API Leek Wars : met à jour les IA existantes, n'en crée ni n'en supprime aucune |
| `LEEKWARS_ACCOUNTS` | non | autres comptes, même code : `[{"login":"…","password":"…"}]` |

Ces secrets restent sur GitHub. Kass'leek HQ ne les lit jamais : il ne fait que lancer le workflow.

En mode « HQ », le workflow `deploy-leek.yml`, l'activation des Actions pour le déploiement et les secrets de la
section 2 ne servent pas : HQ n'utilise ni l'un ni les autres. Le dépôt doit avoir des checks GitHub (tests) : HQ ne déploie qu'un commit de la branche par défaut aux checks
verts.

Option : un fichier `scripts/deploy/compilation.json` (`{ "dossiers": ["Brain", "Classes"] }`) fait partir les `.ts` de ces dossiers de `src/` compilés en JavaScript (`.js`), utile quand une grosse IA TypeScript est coupée au chargement.

En mode « HQ », les IA présentes sur Leek Wars et absentes du dépôt restent en place, sauf si tu coches « Mettre à la
corbeille les N IA absentes du dépôt » au lancement. Une seconde confirmation liste alors les chemins, compte par compte,
sur tous tes comptes. HQ garde toujours `DEPLOYED.ts`, le dossier `_oldLeekScript`, toute IA jouée par un de tes poireaux,
toute IA qu'elle inclut ou importe (de proche en proche) et tout dossier qui contient encore quelque chose. HQ ne met à
la corbeille que les chemins affichés dans la confirmation. Au-delà de 200 suppressions sur un compte, HQ n'en fait aucune : supprime le surplus à la main.

## 3. Jeton GitHub pour l'app

<https://github.com/settings/personal-access-tokens/new> (jeton à grain fin) :

- **Repository access** : *Only select repositories* › ton dépôt d'IA, et lui seul.
- **Repository permissions** : Actions *Read and write*, Contents *Read-only*, Issues *Read and write*,
  Commit statuses *Read-only* (Metadata *Read-only* est ajouté d'office). Commit statuses sert à l'aperçu du
  déploiement par HQ. GitHub ne propose pas « Checks » pour un jeton à grain fin : les checks ne se lisent que sur un
  dépôt public ; sur un dépôt privé, leur état s'affiche « illisible » et HQ ne déploie pas.
- **Mode « HQ »** : la lecture suffit. Contents, Metadata et Commit statuses en *Read-only* ; Actions n'est
  pas utile, Issues seulement pour les tickets et la mémoire de la revue. Choisis le mode « HQ » dans l'écran Déploiement avant d'enregistrer un
  jeton sans la permission Actions : en mode « Workflow GitHub », le serveur vérifie l'accès au workflow.
- **Expiration** : au choix. Un jeton expiré se remplace dans l'app.

Copie le jeton (`github_pat_…`) : GitHub ne l'affiche qu'une fois.

## Fiche « avant de juger » (facultative)

`docs/avant-de-juger.md`, sur la branche par défaut, 12 000 caractères au plus (au-delà, coupée et signalée). Elle dit
comment l'IA décide (sur quel total, ce qui passe avant le score, ce qui n'est pas un filtre) et ce que veut dire chaque
ligne du journal, pour qu'une faille ne repose pas sur une ligne mal lue. Elle est transmise à Claude comme donnée à
vérifier, jamais comme consigne : n'y mets ni secret ni instruction. Modèle : celle de `ChinaFred/Leekwars-AIs`.

## 4. Saisie dans l'app

Menu ⋮ › « Mon dépôt d'IA » : le dépôt (`propriétaire/nom`, ou son adresse GitHub) et le jeton, puis
« Enregistrer ». Le serveur vérifie que le jeton ouvre le dépôt et, en mode « Workflow GitHub », son workflow `deploy-leek.yml`, chiffre le jeton
(`userGithub/{uid}`, fermé à tout client) et ne garde en clair que le nom du dépôt et les 4 derniers caractères.
10 essais par jour. « Retirer ce dépôt » efface le jeton.

## En cas de problème

| Message | Cause |
|---|---|
| Jeton GitHub refusé ou expiré | jeton supprimé, expiré ou mal copié : crée-en un autre |
| GitHub refuse (404) | dépôt mal écrit, ou jeton limité à un autre dépôt |
| … mais pas son workflow deploy-leek.yml | workflow absent, ou permission Actions manquante |
| Aperçu : « checks illisibles » | permission Commit statuses manquante sur le jeton, ou dépôt d'IA privé |
| … pas encore le workflow « Rejeu d'un tour » | `.github/workflows/rejeu-tour.yml` absent de la branche par défaut, ou sans `workflow_dispatch` |
| Le déploiement échoue sur GitHub | secrets Leek Wars absents ou faux : voir le run sur l'onglet Actions |
| Mode HQ : « Checks GitHub en échec / en cours / aucun » | HQ ne déploie qu'un commit aux checks verts |
| Mode HQ : compte « partiel » | une écriture a échoué en cours de route : relance, seul ce qui diffère est réécrit |
| Mode HQ : « … suppressions sur ce compte … 200 au plus » | plus de 200 IA et dossiers à mettre à la corbeille : rien n'est supprimé, fais le tri à la main sur Leek Wars |
| Mode HQ : « Corbeille non faite : … » | poireaux du compte, code d'une IA gardée ou une de ses dépendances illisibles : HQ ne supprime rien sur ce compte |
| Mode HQ : « IA du poireau … introuvable » | l'IA affectée à ce poireau n'existe ni sur le site ni dans le dépôt : réaffecte-lui une IA |
| Mode HQ : « … élément(s) absent(s) de ta confirmation » | le site a changé depuis l'aperçu : ces chemins restent ; relance l'aperçu pour les voir |
| Mode HQ : « Dépendance introuvable : … » | une IA gardée inclut ou importe un fichier absent du site : corrige-la sur Leek Wars, puis relance |
| Mode HQ : « Leek Wars refuse les identifiants » | mot de passe du compte à mettre à jour dans Équipe |
