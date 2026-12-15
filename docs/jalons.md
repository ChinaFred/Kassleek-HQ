# Jalons

| # | Jalon | Problème résolu | Secrets | Statut |
|---|---|---|---|---|
| J1 | Socle et lecture des équipes | Voir ses poireaux par compte (équipe en étiquette), niveau, talent, équipement | aucun | validé le 2026-12-03 |
| J2 | Inventaire et équipement | Équiper un poireau sans ouvrir le site | mots de passe chiffrés (app) | validé le 2026-12-03 |
| J3 | Redéploiement des IA | Lancer `deploy-leek.yml` et suivre le run | `LEEKWARS_GITHUB_TOKEN` (secret GitHub de Kassleek-HQ) | validé le 2026-12-03 |
| J4 | Combats et résultats | Lancer des combats solo (choisi ou au hasard ×N), voir les résultats | session du compte | validé le 2026-12-03 |
| J5 | Statistiques | % victoire, stats par version pondérées par le talent, multi-critères | aucun | validé le 2026-12-03 |
| J6 | Décryptage Claude | Expliquer les résultats | clé Claude de chaque utilisateur (saisie dans l'app) | livré, clé à saisir |
| J7 | Recommandations et issues | Équipement, profil, config, speechs → issues dans `leekwars-ais` | `LEEKWARS_GITHUB_TOKEN` (Contents lecture, Issues écriture) | livré, à valider |

## Critères clés

- J1 : non-admin refusé ; données identiques au site ; une synchro en échec s'affiche (pas de données périmées muettes).
- J2 : item absent ou hors niveau refusé avec message ; l'échec d'un compte n'arrête pas les autres.
- J3 : un clic = un run ; statut final, tag `leek-*` et compte en échec affichés.
- J4 : quota de combats affiché avant lancement ; import idempotent (clé : id du combat).
- J5 : chaque chiffre porte son échantillon (« fragile » sous 20) ; comparaison de versions sur le score pondéré.
- J6 : aucun appel sans clic ; plafond journalier ; faits séparés des hypothèses.
- J7 : aucune issue sans validation ; une issue par recommandation.

## Décisions par défaut

- J2/J4 : une Function TypeScript appelle l'API Leek Wars (session par login) ; mots de passe copiés dans Secret
  Manager. Pas de nouveau workflow dans `leekwars-ais`.
- `fight.json` ne contient pas les puces : J2/J4 gardent un instantané de l'équipement au moment du combat.
- Images des items : chargées depuis `leekwars.com/image/...` (aucune copie des assets, pas de question de licence).
- J1 : l'API publique (`farmer/get`, `leek/get`, `weapon/get-all`, `chip/get-all`) donne équipe, caractéristiques,
  armes et puces sans mot de passe. Les comptes suivis s'ajoutent par identifiant de fermier.
- Écritures Firestore par les Functions, sauf préférences d'affichage.

## Notes J4

- Combats solo, fermier (`garden/start-farmer-fight`) et d'équipe par composition (`garden/start-team-fight`,
  compositions lues dans `garden/get` › `my_compositions`, vérifiées côté serveur). Un combat d'équipe ou fermier
  compte dans les stats de chacun de nos poireaux.
- Résultat lu par `fight/get` (public), statut 2 = terminé. Caractéristiques et équipement au moment du combat :
  `data.leeks`, apparié par nom (ses ids sont ceux des entités du combat). Talent avant combat : `report.leeksN`.

## Notes J6

- `explainStats` : un clic, après confirmation, envoie les tableaux de l'écran Statistiques (tous critères, 25 groupes
  au plus chacun) à `claude-opus-5-5`. Réponse en trois sections : Faits, Hypothèses, À vérifier. Remplacé le
  2026-12-05 par des constats structurés (« Statistiques en cartes »).
- Chaque utilisateur saisit sa clé API Claude (icône 🔑) et paie ses appels. Clé vérifiée, chiffrée dans
  `userSecrets/{uid}` (fermé à tout client), jamais renvoyée ; `users/{uid}` garde ses 4 derniers caractères.
- Plafond : 100 appels par jour (UTC) et par utilisateur depuis J9 (20 avant), tous écrans confondus, compteur `usage/claude-{uid}-AAAA-MM-JJ` écrit par la Function seule. Poste de coût
  `decryptage-stats` et jetons consommés rangés avec chaque analyse (`analyses`), relue sans nouvel appel.

## Espaces par utilisateur (2026-12-03)

- L'administrateur invite un membre par son adresse Google (menu ⋮ › Membres). Un non-invité voit un refus.
- Comptes, poireaux, combats et décryptages portent `ownerUid` ; règles et Functions limitent chacun aux siens.
  Les données sans propriétaire sont rattachées à l'administrateur par `functions/scripts/migrate-owner.js`,
  lancé après chaque déploiement (idempotent).
- Redéploiement des IA (J3) et import de l'archive : administrateur seul (l'archive vient de ses comptes).

## Notes J7

- Écran Statistiques filtré sur un poireau › « Recommander » : au plus 3 recommandations (faits, hypothèse, action).
  Tout membre : équipement et profil (capital). Administrateur : aussi configuration (poids du livre `*_Book.ts`,
  niveaux nommés de `WeightLevels.ts`, sans nouvelle règle) et speechs (`Speeches.ts`), lus dans Leekwars-AIs.
- Config et speechs : « Créer le ticket » (administrateur, après confirmation) ouvre une issue dans Leekwars-AIs.
  Équipement et profil : l'éleveur applique lui-même puis marque « Appliquée », ou « Rejeter ».
- Même clé Claude et même plafond journalier que le décryptage (poste de coût `recommandations`).

## Après J7 (2026-12-03)

- Détail d'un combat (appui sur une ligne) : camps, talent avant combat, caractéristiques et équipement au moment
  du combat, version d'IA, adresse sur Leek Wars. Pas de rejeu.
- Fiche d'un poireau : ses 20 derniers combats (champ `usNames`, posé par le résumé et complété par
  `migrate-owner.js` pour les anciens combats).
- Statistiques : critère « Semaine » (tendance dans le temps, la plus récente d'abord).
- Dépense du capital depuis l'app (2026-12-04) : capital affiché à côté du nom ; dans le tableau des caractéristiques,
  un bouton + par caractéristique ouvre les ajouts 1, 10 et 100 du site, « Valider » envoie le tout. `leek/spend-capital` reçoit le gain
  par caractéristique (format du front officiel), coûts par paliers repris du front ; irréversible, confirmation.

## Mises à jour (2026-12-03)

- Web : bandeau « Recharger » quand une nouvelle version est en ligne. Android : APK signé publié à chaque
  changement de l'app, mise à jour proposée au lancement. Détail : `docs/decisions/ADR-002-mises-a-jour.md`.

## Refonte visuelle (2026-12-03)

- Habillage v3 de Leek Wars (`lib/core/theme.dart`) : thème clair parchemin et thème sombre, suivant le système ;
  formes carrées, cartes à bordure, couleurs des caractéristiques et des résultats dans l'extension `LwColors`.
- Navigation : barre en bas sur téléphone, rail à gauche dès 840 px ; onglets Équipe, Combats, Stats, Déploiement
  (`lib/accueil.dart`), chacun construit à sa première visite.
- Images officielles chargées par URL depuis leekwars.com (aucun fichier copié) : armes, puces, caractéristiques,
  talent, avatar du poireau selon niveau et skin (champ `skin` posé par la synchro ; icône de repli avant la
  prochaine synchro ou pour un skin sans PNG).
- États communs (`lib/core/etats.dart`) : chargement, vide, erreur avec « Réessayer ».
- Fiche poireau : cases d'équipement, emplacements libres dessinés, retrait annulable. Combats : combats restants
  annoncés avant le lancement, confirmation pour plusieurs combats.
- Synchro (2026-12-12) : un seul bouton, dans la barre de chaque écran à côté du menu du compte (`BoutonSynchro`,
  `lib/features/reglages/synchro.dart`). Il enchaîne `syncAccounts` (catalogue, poireaux, armes, puces, composants,
  inventaire, équipements nommés `loadout/get-all`, combats restants `garden/get`) puis `syncFights` (combats joués).
  Il remplace le bouton de l'écran Équipe et « Actualiser » de l'écran Combats. Après chaque synchro, l'écran Combats
  relit combats restants et compositions (avant : lus une seule fois à l'ouverture, un achat de combats restait
  invisible). Rangé par la synchro : `leeks.components`, `accounts.garden`, `accounts.loadouts`,
  `accounts.inventory.components` ; noms des composants gardés 24 h dans `meta/componentNames`. Affichage : composants
  sur la fiche poireau ; composants libres, équipements nommés et combats restants dans l'inventaire du compte.
- Débit des appels à Leek Wars (2026-12-12, `functions/src/leekwars.ts`) : le site refuse au-delà de 5 requêtes par
  seconde (`429 rate_limit`, `retry_after`). Chaque instance met ses requêtes en file, 350 ms entre deux (même lancées
  ensemble), et rejoue une requête refusée après l'attente demandée, 3 fois au plus. L'écran Combats relit les
  combats restants un compte après l'autre.
- Adversaires (2026-12-12, `withoutOurs` dans `functions/src/fights.ts`) : `startFights` et `fightOpponents` écartent
  des adversaires proposés par le potager les poireaux, comptes et équipes de l'appelant (tous ses comptes) ; le
  tirage au hasard se fait sur le reste. Plus de combat entre nos propres poireaux.
- Catalogue des items : une seule écoute Firestore partagée par tous les écrans (`catalog` dans
  `lib/core/items.dart`) ; corrige les « #37 » affichés à la place des noms quand plusieurs écrans le lisaient.

## Fiche des objets (2026-12-04)

- Chaque arme et puce : nom français (traductions publiques du front, lues à la synchro), constante LeekScript,
  coût, portée, effets ; une ligne par caractéristique qui modifie un effet, valeurs simulables.
- Web : images servies par le relais `/lwimg` (fonction `lwImage`, cache CDN) ; sans en-tête CORS chez Leek Wars,
  Flutter les posait en éléments HTML au-dessus du canvas (images mélangées, fenêtres recouvertes).

## Évolution du poireau (décidé le 2026-12-04)

Sur la fiche du poireau. Décisions de l'utilisateur : combats analysés = les 50 derniers au plus, **tous de la même
version d'IA** (par défaut la dernière jouée) ; détail des anciens combats rattrapé (1 `fight/get` public par combat,
une fois) ; plafond Claude 100 appels par jour et par utilisateur, 15 questions par fil ; achat d'armes et puces
dans l'app (habs seulement) ; anciennes recommandations gardées en lecture seule ; tous les fils gardés, le dernier
ouvert, aucune purge. Pas de bouton « Appliquer » : l'éleveur applique lui-même.

| # | Étape | Problème résolu | Statut |
|---|---|---|---|
| J8 | Indicateurs de combat (sans Claude) | Voir sur chaque combat et sur les 50 derniers d'une version où le poireau perd : dégâts, soins, PT non dépensés, PV de l'adversaire à la défaite, tour de mort | livré, à valider |
| J9 | Recommandations et chat | Bouton sous Caractéristiques : 3 conseils au plus (capital, arme, puce) vérifiés par le serveur, puis fil de questions en bulles (bot à gauche) ; « Recommander » retiré de Stats | livré, à valider |
| J10 | Achat in-app | Acheter en habs une arme ou une puce recommandée ou consultée (`market/buy-habs-quantity`, session), avec confirmation | livré, à valider |
| J11 | Profil et speechs | Lire les poids du livre `*_Book.ts` et les répliques de `Speeches.ts`, les modifier dans l'app (lignes, texte thématique de x lignes) ; la demande devient une issue dans le dépôt d'IA | livré, à valider |
| J13 | Combats de test | Lancer des combats de test (bots, scénarios, poireau de test avec un capital ou un équipement proposé) et comparer leurs indicateurs ; étude : `docs/etude-combats-test.md` | à étudier |
| J12 | Revue des 50 combats | Revue par Claude sur le modèle du stratège de Leekwars-AIs (ressources, choix, chaîne d'actions), depuis la fiche et l'écran Combats ; peut mener à un ticket IA ou profil | livré, à valider |

Source des indicateurs : `data.actions` de `fight/get` (format : `src/model/action.ts` du front officiel ; END_TURN
porte le total de PT/PM, pas le reste ; PT dépensés recalculés par le coût du catalogue, comme `statistics.ts`).
Stockés en champ `indicators` (~1 Ko) par combat, jamais les actions brutes.

## Notes J8

- Calcul : `functions/src/indicators.ts` (fonction pure, `version: 1`), tests `functions/test/` (`npm test`).
  Par poireau à nous : dégâts infligés et reçus (PV retirés, érosion exclue), soins reçus, PV fin et max, tour de mort,
  PT utilisés par tour (moyenne, tours sous le total de PT du tour d'après END_TURN), PM par tour, usages par objet
  (clé du catalogue). Par combat : PV restants de l'ennemi vivant le plus entamé (0 % s'ils sont tous morts), fin à
  la limite de tours (aucune équipe entièrement morte).
- Bulbes : leurs dégâts infligés comptent pour l'invocateur ; les dégâts qu'ils reçoivent ne comptent pas. Poison :
  attribué au lanceur de l'effet le plus fort sur la cible ; renvoi : à la dernière cible touchée.
- Coût en PT : `meta/catalog.templates` (template → id d'objet), écrit par la synchro ; un catalogue plus ancien est
  resynchronisé au premier calcul. Coût inconnu : PT moyens absents (jamais estimés).
- Écrits par `refreshFights` (même réponse `fight/get`) et `import-archive.js`. Rattrapage : `analyzeFights`
  (50 derniers combats d'une version, test exclus, `fight/get` espacés de 250 ms), qui rend l'agrégat : bilan, puis
  médiane et moyenne par indicateur pour défaites et victoires, chacune avec son échantillon.
- Version d'un combat : `aiVersion.commit` ; les combats lancés depuis l'app n'en ont pas et forment la version
  « inconnue ».
- Fiche du poireau : bouton « Analyser les 50 derniers combats » (choix de la version), ligne d'indicateurs sous
  chaque combat, section « Analyse » dans le détail. Écran Combats : même analyse par poireau (icône).

## Notes J9

- Fiche du poireau › « Recommandations » (sous Caractéristiques) : `adviseLeek` (poste `recommandations-poireau`) envoie
  profil, `pointsAjoutes` par caractéristique, équipement, inventaire, catalogue accessible (nom français, PT, portée,
  effets en libellés officiels `effect.json`) et l'agrégat J8 des 50 derniers combats de la dernière version connue,
  lu sans `fight/get` (`storedAggregate`) : les combats sans indicateurs sont comptés « sans détail », avec une note qui
  renvoie vers « Analyser ». Le bilan Elo n'est calculé que dans l'app (`stats.dart`) : il n'est pas envoyé.
- Cibles vérifiées par `functions/src/targets.ts` contre l'état courant : capital (paliers de `capital.ts`, gain exact,
  coût ≤ capital libre ; refusé si capital nul ou inconnu), arme et puce (catalogue, niveau, déjà équipé, emplacements,
  `replaces` porté ; statut inventaire / à acheter). Une cible refusée est retirée et sa raison affichée dans la bulle.
- Fil `advice/{id}` (contexte JSON figé, `questions`) et `advice/{id}/messages` (`seq`, rôle, genre, cible, jetons,
  poste). `askAdvice` (poste `chat-poireau`) : 1 000 caractères, 15 questions par fil, système + contexte en cache de
  prompt, tout le fil rejoué. Lecture : propriétaire seul ; écriture : Functions seules.
- Confirmation avant chaque appel : 1 appel facturé, clé, compteur du jour (`users/{uid}.claudeUsage`) ; sans clé,
  bouton vers la saisie. Postes de coût listés dans `COST_ITEMS` (`claude.ts`), comptés par poste dans `usage`.
- Retirés : « Recommander » de Stats et `recommandations.dart` ; `recommend` ne propose plus que config et speechs et,
  comme `decideRecommendation`, n'a plus de point d'entrée dans l'app (repris en J11/J12). Les anciennes
  recommandations restent lisibles dans l'historique de la fiche.

## Notes J10

- Prix : la synchro d'un compte lit `market/get-item-templates` (session) au plus toutes les 6 h et recopie `price` et
  `buyable` dans `meta/catalog.items` (fusion : la resynchro publique du catalogue les garde). Habs : `accounts.habs`.
- `buyItem` (`functions/src/market.ts`) : propriétaire du compte, arme ou puce seulement, quantité 1, jamais de
  cristaux ; relit prix et habs juste avant, refuse si le prix diffère de celui affiché ; plafond de 30 achats faits
  par jour (compté après le POST). Réponse perdue après le POST : message « vérifie l'inventaire avant de racheter ».
  Synchro après achat : son échec n'annule pas l'achat (`synced: false`).
- App : bouton « Acheter · N habs » avec confirmation dans la fiche d'un objet ouverte depuis la fiche du poireau,
  « Acheter une arme/puce… » dans le choix d'équipement (objets au niveau du poireau, prix en rouge si les habs
  manquent), et sur une cible « à acheter » du fil de recommandations actif.

## Notes J11

- Fiche du poireau › « Profil et répliques de l'IA » (lecture au premier dépliage) : `leekAiSettings` lit dans le dépôt
  d'IA de l'éleveur le livre `src/Main/<Poireau>_Book.ts` (nom le plus proche, comme `recommend`), `WeightLevels.ts` et
  `Speeches.ts` ; parseurs purs dans `functions/src/aiSource.ts` (tests `functions/test/aiSource.test.js`). Une forme
  inattendue rend une liste vide ou un tableau absent, jamais une valeur inventée.
- Profil : un menu de niveaux nommés par poids (sens du niveau en info-bulle). Répliques : récit du poireau
  (`lifeLinesOf`) et tableaux communs (salutations, début, dégâts, pas de tir, adversaire mort), signalés comme partagés ;
  ajouter, modifier, supprimer une ligne ; « Texte thématique… » : `themedSpeech` (poste `speechs-poireau`, 1 à 30
  lignes, thème par défaut : nom du poireau et répliques existantes), à ajouter ou à mettre à la place ; rien n'est envoyé
  au dépôt, le dernier texte est gardé en brouillon (`users/{uid}/speechDrafts`) à reprendre si l'éleveur a quitté l'écran.
- « Demander ce changement » : `requestAiChange` revérifie contre le dépôt relu, ouvre une issue (avant/après des poids
  avec le sens des niveaux, ou lignes ajoutées/retirées et tableau final à coller), 20 par jour ; trace `aiRequests`
  (lecture : propriétaire). Les @ sont neutralisés hors du bloc de code. Le jeton doit avoir Issues en écriture.

## Notes J12

- Analyse des 50 derniers combats › « Lancer la revue » (sous le tableau) : `reviewFights` (poste `revue-combats`,
  réflexion élevée, 10 par jour) envoie le verdict Elo de la version (`reviewData.ts` : observé − attendu sur le talent
  moyen avant combat, probabilité que le hasard l'explique), l'agrégat J8, une ligne par combat, et le journal de
  décision (`fight/get-logs`, session du compte du combat revérifié) de 4 combats : défaites les plus serrées, puis nuls
  et combats à la limite. Journal réduit à `[History]`, `[Book] chosen`, `[Book] unchosen…`, `[Book] danger…`,
  `[Threat]`, 9 000 caractères par combat (derniers tours d'abord), recherches écourtées et coupures du jeu comptées à part ; entrée totale ≤ 90 000.
  Il faut au moins 5 combats analysés : sinon « Analyser » d'abord.
- Sortie (schéma JSON) : verdict, au plus 3 failles (couloir ia/profil, priorité, taille, modèle conseillé, points
  perdus, faits étiquetés mesuré/déduit/supposé avec source, alternative par le score, ticket Markdown au format de
  `docs/etude-revue-combats.md`), rangée dans `reviews` (lecture : propriétaire).
- « Ouvrir le ticket » : `reviewIssue`, une issue par faille (réservation en transaction), avertissement « texte écrit
  par Claude, à relire », @ neutralisés, plafond commun de 20 issues par jour ; trace aussi dans `aiRequests`.
- Revue corrigée après les tickets #101 à #103 (chiffres justes, conclusions fausses) :
  - Journal plus complet (`reduceLogs`) : en plus, lignes `[Book] beam` (totaux), prévision à 2 tours, pertes, soins et
    boucliers ennemis, `[Reachable]`, lignes des bulbes à part ; décimales abrégées ; priorité aux tours cités, aux 3 derniers, aux
    plus grosses pertes, aux tours à 0 PT et aux écartés létaux ; troncature annoncée (« tours omis … »). PV et cases de chaque poireau
    par tour, tirés du combat rangé. Budgets 20 000 / 12 000 / 7 000 caractères par combat, entrée ≤ 160 000.
  - Vérifications mécaniques sans Claude (`reviewChecks.ts`) : plan écarté présent ou non dans le faisceau et écart de total ; danger de la
    case finale contre perte subie au tour suivant ; fréquences par version (version et précédente). Cases atteignables sans les
    alliés : non calculées (pas de calcul de chemin côté serveur), dit tel quel à Claude.
  - Fiche `docs/avant-de-juger.md` du dépôt d'IA (12 000 caractères au plus, absente : la revue tourne sans) et mémoire des verdicts
    (issues `wontfix` / `traitement-valide`, dernier commentaire, liste de `refactoring/`), données non fiables.
  - Passe contradictoire (poste `revue-contradictoire`, réflexion élevée) : chaque faille « confirmée », « infirmée » ou « non tranchée »
    avec motif et ligne qui tranche. Seule une faille confirmée ouvre un ticket (`reviewIssue` refuse les autres et les revues
    antérieures) ; l'écran affiche le verdict et le motif. Délai porté à 900 s. Coût estimé par revue : 0,25–0,30 $ avant,
    0,55–0,75 $ après (deux appels, entrée ~3 fois plus grande).
  - Revue payée jamais perdue : rangée dès la première passe (contrôle « en cours », échéance `jusqua`), complétée après la
    seconde ; chaque appel reçoit le temps restant moins 30 s, sans relance ; fiche et mémoire lues en parallèle en 25 s au plus.
  - Garde des tickets (`issueText.ts`) : un texte écrit par Claude ou par un tiers qui porte une ouverture de bloc ```kassleek
    (même déguisée) est refusé, puisque le dépôt d'IA appliquerait et déploierait ce bloc sans relecture ; commentaires et balises
    HTML, mentions et renvois vers d'autres dépôts neutralisés. Le dialogue d'ouverture montre le ticket entier (`preview`).

## Combats complets dans HQ (2026-12-04)

Demande de l'éleveur, préparée avec la session du dépôt d'IA : HQ remplace l'archive Git `LWGarden/Data/fights`.
Ordre : 1) HQ range combats, journaux et publications, import initial ; 2) export lisible par la session du dépôt d'IA,
testé par elle ; 3) une analyse de HQ comparée à la sienne ; 4) seulement alors, arrêt de `archive-leek.yml` (décision
de l'éleveur). D'ici là, l'import quotidien lit toujours l'archive Git et `publications.json`.
- `fightRaw/{id}` : `fight/get` compressé (gzip, 24 Ko au plus mesuré) ; `fightRaw/{id}/logs/{fermier}` :
  `fight/get-logs` vu par ce fermier (60 Ko au plus compressé). `publications/{compte}-{commit}` : `publications.json`.
  Aucun accès client. Sources : import de l'archive (ce qui manque seulement), combats lancés depuis l'app, première
  analyse d'un combat (journal lu par la session du compte, puis gardé).
- XP et talent par combat (12 déc. 2026) : le résumé `fights/{id}` porte `xpBonus` (multiplicateur d'XP du combat : 1 au
  potager, 2 à 10 en tournoi) et, pour chaque poireau de `us` et `them`, `xp`, `talentBonus` (bonus de talent en %, champ
  `tb` du rapport ; celui du fermier en combat d'éleveur), `talentGain`, `dead`, `xpLocked` (`xpByLeek`, `fights.ts`). Lus
  dans le rapport de `fight/get` déjà demandé par la synchro : aucun appel en plus. L'IA ne peut pas les noter elle-même
  (`afterFight` s'exécute dans le combat, le serveur calcule XP et talent après). Combats rangés avant : repris depuis
  `fightRaw` par le passage planifié (`backfillXp`, 300 par passage, puis `config/xpBackfill.done`), sans appel à Leek Wars.
  Affichage : ligne de la tuile d'un combat (« +1806 XP », « (×3) » en tournoi) et fiche de chaque poireau du détail
  (XP, bonus de talent, talent gagné).
- Export : `GET https://leekwars-ais-prod.web.app/api/export` (`exportFights`), jeton `EXPORT_TOKEN` en
  `Authorization: Bearer` (créé par le workflow de déploiement dans Secret Manager ; l'éleveur le copie de la console
  Google Cloud dans la session du dépôt d'IA, jamais par le chat). `?list=1[&since=][&version=]`,
  `?fights=<ids>` (5 au plus), `?publications=1`, `?inventory=1` (stock, habs et équipements nommés de chaque compte
  de l'administrateur, tels que la dernière synchro les a rangés).
- Archivage par HQ (`archiveFights`, toutes les 2 h) : comptes de l'administrateur seulement, comme Garden ;
  `history/get-farmer-history` puis détail (réutilisé s'il est rangé) et journal des combats qui manquent, 30 par compte
  et par passage. Journal de moins de 10 min retenté ; journal refusé abandonné après 3 passages, sans reconnexion.
  Compte dont Leek Wars refuse le mot de passe : `credentialsRefusedAt`, ignoré jusqu'à la mise à jour du mot de passe
  (un 429 ou un 5xx n'est pas un refus). Version du combat : ligne « Version : » du journal, sinon publication du compte.

## Analyses lisibles (2026-12-04)

Demande de l'éleveur : des pages entières plutôt que des fenêtres, en français simple, une analyse par combat, et la
comparaison des versions sur l'historique depuis la reprise (27 novembre 2026).
- Page « Analyse du combat » (bouton du détail d'un combat) : `analyzeFight` range les indicateurs et un rapport tiré du
  journal de l'IA (`fightReport.ts` : lignes `[History]` par tour, lignes `COUPURE`, erreur 101 du jeu = indice de coupure du jeu, voir `cuts.ts`
  pour trop d'opérations, autres erreurs et avertissements traduits par `leekscript.json`). Journal illisible : nouvel
  essai au plus une fois par heure. La page en tire des phrases (`lireCombat`) : résumé, ce qui a marché, ce qui a moins
  bien marché, coupures, bugs possibles, tour par tour.
- Page « Analyse de <poireau> » (ancienne fenêtre des 50 derniers combats) : constats et « combat typique » (médiane)
  sans jargon.
- Page « Évolution des versions » (écran Combats, fiche du poireau) : `versionHistory` (`versions.ts`) compte, par
  version et depuis la reprise, les victoires obtenues face aux victoires attendues d'après le talent avant combat (solo,
  équipe), la marge du hasard à 95 %, la comparaison avec la version précédente pour 10 combats ; combats de test,
  battle royales et combats internes exclus ; courbe du talent avec les périodes des versions ; bloc « Comment lire ces
  chiffres ». Il faut 20 combats par version pour juger. La revue par Claude est sur cette page, pour la dernière
  version, et reçoit le verdict de la version précédente.

## Recommandations : règles du jeu (2026-12-04)

Constat de l'éleveur : un conseil remplaçait une puce utile par une puce inutile, faute de connaître les règles.
- Système de `adviseLeek` et `askAdvice` = format des conseils + `RULES` (`functions/src/gameRules.ts`) : formules du
  moteur (multiplicateur de la caractéristique du lanceur par type d'effet, effets bruts, critique agilité/1000 × 1,3,
  vol de vie par la sagesse, boucliers, PT, récupération, emplacements), jeu par score du livre, méthode obligatoire
  (valeur réelle, comparaison chiffrée de l'objet retiré et du proposé, effet utile au profil).
- Données ajoutées : `valeurs` de chaque objet du catalogue avec les caractéristiques du poireau (moyenne par effet,
  critique moyen compris, effet principal par PT) ; `usage` de chaque objet équipé (part des combats analysés, usages par
  combat, victoires et défaites) ; `profil` (poids du livre lus dans le dépôt d'IA).
- Garde serveur (`replacementProblem`) : un objet servi dans au moins 50 % d'au moins 10 combats analysés ne se retire
  que pour un objet de même effet principal et de meilleure valeur par PT ; sinon la cible est refusée avec sa raison.
- Les formules de `gameRules.ts` sont celles de la fiche d'un objet (`item_detail.dart`) : un changement des deux côtés.

## Tickets suivis dans HQ (2026-12-04)

Décision de l'éleveur : un changement de profil ou de répliques demandé dans HQ est appliqué et déployé directement.
- `requestAiChange` ajoute au ticket un bloc ```kassleek (contrat : `scripts/tickets/ticket.mjs` du dépôt d'IA) :
  profil (`poids` et `avant` en `GROUPE.niveau`), répliques (`lignes`, `avant`). Le workflow « Ticket automatique » du
  dépôt d'IA l'applique, le teste, le commite, le déploie et ferme le ticket, ou pose `automatique-en-echec`. Un poids
  écrit en nombre n'a pas de bloc : le ticket reste à traiter à la main. « ``` » est neutralisé dans la note.
- `syncTickets` (à l'ouverture de la liste, une fois par 30 s, 30 tickets) range dans `aiRequests` l'état, la réponse du
  workflow et, pour les autres tickets, la proposition de traitement : dernier commentaire d'un OWNER, MEMBER ou
  COLLABORATOR (un inconnu peut commenter un dépôt public).
- Page du ticket : « Valider le traitement » (`decideTicket` : commentaire qui cite la proposition, puis étiquette
  `traitement-valide`) ou « Refuser » (commentaire avec la raison, ticket fermé comme non retenu).
- Corrections du 4 décembre au soir, après comparaison de l'export avec l'archive Git par la session du dépôt d'IA :
  version d'un combat tirée d'abord de la ligne « Version : N (commit) — titre » du journal, même si la publication n'est
  pas encore connue (import et archivage, `fightVersion`) ; publications relues sur GitHub à chaque passage ;
  `repairVersions` corrige 300 combats par passage ; `fight/get` lu avec la session du compte (sans elle : 409
  `fight_with_secret_trophy`) ; export : curseur `after`/`next` et `folders` au format de l'archive Garden.

## Analyses sur les données les plus récentes (2026-12-05)

Demande de l'éleveur : une analyse porte sur les combats les plus récents, rangés dans la base.
- `catchUpAccount` (archive.ts) : avant « Analyser les 50 derniers combats », la revue par Claude et l'évolution des
  versions, range les combats récents du compte du poireau (même travail que le passage planifié, 20 combats et 40 s au
  plus, une fois par 3 min et par compte). Un échec n'arrête pas l'analyse : l'app affiche ce qui a été récupéré ou
  pourquoi rien ne l'a été (`catchUp`).
- Les analyses lisent d'abord le détail et le journal rangés (`fightRaw`), ne demandent à Leek Wars que ce qui manque
  (session du compte, revérifié) et le rangent.

## Fiche du poireau allégée (2026-12-04)

- Fiche : en-tête, caractéristiques, armes et puces, « Aller plus loin », 10 derniers combats (« Voir les 20 derniers »).
  « Aller plus loin » ouvre des pages dédiées : Recommandations (équipement actuel rappelé en haut), Profil et répliques
  de l'IA (`IaPoireauPage`), Évolution des versions, Analyse des 50 derniers combats (`ouvrirAnalyse`). Résumés vivants :
  titres du dernier fil, nombre de tickets non terminés.
- Armes et puces : × de retrait dans le coin (retrait annulable, message effacé après 6 s), appui sur l'objet : sa fiche
  avec « Remplacer… » (retrait puis choix d'un autre objet) et « Retirer ». Cases pleines : phrase d'aide sous le titre.
- Fiche d'un objet : chances de coup critique une fois sous « Effets », valeur critique sous chaque effet.
- Page IA : Profil et Répliques repliables (compteur de modifications), une barre « Demander ce changement » en bas,
  tickets listés même si le dépôt est illisible (liens limités à `https://github.com`). Poids affichés par leur nom
  lisible (Attaque, Mise à mort…), clé en second.
- Déploiement des IA : « version N (commit) », numéro lu dans `LWGarden/Data/publications.json` du dépôt d'IA par
  `deployStatus` ; sans ce fichier, le commit seul.
- Web : polices et ressources (`otf`, `ttf`, `bin`, `frag`) en `no-cache`, pour que les nouvelles icônes s'affichent
  dès la mise à jour.

## Adresse kassleek.web.app (2026-12-05)

- Second site Hosting `kassleek` (créé par l'éleveur dans la console) : `firebase.json` publie la même app sur
  `leekwars-ais-prod` et `kassleek`, avec les mêmes réécritures (`/lwimg/**`, `/api/export`). L'ancien site continue de
  servir l'APK et ses manifestes (`hostingUrl` des APK déjà installés).
- `repairVersions` ne relit tous les combats que jusqu'à la fin de la reprise des anciens (`config/versionsRepair.done`),
  puis seulement ceux des 2 derniers jours.

## Combats de test (2026-12-05)

- Écran Combats : sélecteur « Classés | Test » (depuis le 2026-12-13 : « Classés | Test | Tournois | Sensibilité »). En mode Test, « Tester » ouvre une feuille (`test_sheet.dart`) : robot
  (solo : un des six ou tous à tour de rôle ; fermier et équipe : autant de robots tirés au hasard que de poireaux),
  1 à 20 combats, IA des robots Lambda, Normal, Confirmé ou Expert, graine au hasard ou fixe. Gratuits, hors classement.
- `startTestSeries` vérifie la cible comme les combats classés (`targetOf`), refuse une seconde série du même compte
  en attente ou en cours depuis moins de 15 min, et crée `testSeries/{id}`. `playTestSeries` (déclencheur, 540 s, sans
  nouvel essai) règle le scénario HQ du compte (un par type, id dans `accounts.testScenarios`), joue les combats l'un
  après l'autre, range chacun dans `testFights/{id}` (résumé, indicateurs, rapport du journal, version de l'IA) et met
  le bilan à jour : V/N/D, recherches écourtées et coupures du jeu (`cuts.ts`), erreurs de l'IA, opérations par tour (max,
  `data.ops` divisé par les tours joués). Arrêt à 390 s (« Temps écoulé ») ou au premier refus de Leek Wars : les combats
  joués restent.
- 2026-12-06 : « coupure » séparée en deux (`functions/src/cuts.ts`, `classifyCut`, cas dans `functions/test/fixtures/cut-classification.json`) : recherche écourtée (`COUPURE [x]`, x ≠ `jeu`, l'IA tient son budget, gris) et coupure du jeu (`COUPURE [jeu]`, `[Guard] context reloaded`, erreur 101 ou AI_ERROR 1002 d'une de nos entités, un tour compté une fois, en rouge) ; rapport v2 (`searchCuts`, `gameCuts`), séries (`searchCuts`, `gameCuts`), carte gaspillage, page d'analyse, contextes Claude ; ancien total affiché « non distingué », sans migration.
- Page de série (`TestSeriesPage`) : progression, bilan, combats (appui : analyse du combat, `analyzeFight` avec
  `test: true`), « Lancer les N restants », « Relancer la même série ». Fiche du poireau : ligne « Combats de test ».
- `fights`, statistiques et versions ne reçoivent aucun combat de test. Depuis le 2026-12-05, le détail et le journal de
  chaque combat de test sont rangés dans `fightRaw`, marqués `test: true` (`testInfo` : propriétaire, fermier, série,
  version) ; ceux joués avant sont rattrapés par l'archivage (30 par passage). L'export les rend avec `test: true`
  (`?list=1&tests=0` les écarte, `tests=only` ne garde qu'eux). Les tests lancés hors de HQ (éditeur du site) ne sont pas
  vus : l'historique de Leek Wars ne les liste pas.

## Statistiques en cartes (2026-12-05)

- Écran Statistiques refait en tableau de bord (`fl_chart` 1.3.2, et `equatable` 3.0.0 qu'il tire). Filtres fixes :
  poireau (seulement ceux de nos comptes, regroupés par compte avec « Tout le compte » ; « Tous mes poireaux »), type (Solo par défaut, Fermier, Équipe ; battle royale et combats de test exclus),
  période (30 j, 90 j, Tout). Sélecteur de critères, grand tableau, `groupBy` et `levelGapBucket` retirés.
- 7 cartes, chacune une question, un graphique, une phrase de lecture, « n = X combats », un bandeau « Indice » sous
  20 combats et « Voir les chiffres » : progression (écart au talent en moyenne glissante sur 20 combats, débuts de
  version en pointillés), talent et niveau, versions (V/N/D et écart ± erreur standard × 1,96, 10 dernières),
  victoires par écart de talent (score réel, nul = ½, contre score attendu), causes des défaites (mort au tour 5 ou
  avant, plus tard, limite de tours à 50 % de vie adverse ou plus, en dessous), tours sous les PT max, recherches écourtées et coupures du jeu par
  version (comptées sur les combats dont le journal a été analysé), usage par tour des items portés.
  Courbes des cartes 1 et 2 zoomables sur l'axe du temps (pincement, molette, glisser ; « Toute la période »). Calculs purs dans `stats.dart`, testés par `test/stats_jours_test.dart` (depuis le 10 décembre, sur les totaux par jour). Une couleur fixe par poireau (ordre alphabétique).
- « Décrypter avec Claude » envoie le résumé des cartes (`resumePourClaude`, sans donnée personnelle hormis les noms de
  poireaux et d'items). `explainStats` vérifie l'entrée (`checkStatsInput` : périmètre, filtres, 20 000 caractères au
  plus) et rend par sortie structurée 3 constats au plus (texte, chiffre, confiance forte/moyenne/indice, action,
  cible), consigne : aucun groupe sous 20 combats commenté. Même poste de coût (`decryptage-stats`), même plafond,
  même confirmation ; rangés dans `analyses` (même `scope`, plus `filters` et `constats`). Un ancien décryptage
  (texte) s'affiche « Ancien décryptage : relance-le » ; une app ancienne qui envoie `tables` reçoit « Mets l'app à jour ».
- 8 décembre : « Décrypter avec Claude » analyse d'abord le journal des combats du périmètre sans rapport à jour (`analyzeReports`, même analyse qu'`analyzeFight`, Leek Wars seulement ; lots de 25 envoyés par l'app, 200 au plus par appel, budget de 150 s vérifié avant chaque requête (combat interrompu ni écrit ni compté), 2 000 combats lus sur Leek Wars par jour ; journal refusé 404/410 marqué `fightReportUnavailable` et plus retenté, 403 compté en erreur ; détail illisible depuis moins de 24 h pas retenté ; barre « Analyse des journaux : X / N » et Arrêter, qui annule le décryptage, comme un filtre changé pendant l'analyse ; règle partagée `functions/test/fixtures/report-todo.json`).
- 8 décembre (correctif) : le rapport complet d'un combat est rangé dans `fightReports/{id}` (lecture `mine()`, écrit par les Functions seules) ; `fights/{id}.fightReport` n'en garde qu'un résumé (`reportSummary` : version, `searchCuts` auteur et nombre, `gameCuts` auteur et tour, `tp` PT relevés et non dépensés par poireau). REPORT_VERSION 3. Les rapports complets déjà dans les combats sont déplacés sans perte après chaque déploiement (`functions/scripts/compact-reports.js`). Statistiques : pendant l'analyse en lot, cartes masquées, puis cartes et résumé calculés une fois avant l'appel à Claude (l'écran recevait le rapport complet de chaque combat et recalculait les 7 cartes à chaque écriture : plantage). Depuis le 10 décembre, l'écran ne lit plus les combats mais les totaux par jour (voir « Totaux des statistiques par jour »). Pastille « Analysé » et bouton « Voir l'analyse » sur les combats (vue Combats, fiche du poireau), section « Combats analysés » de la fiche du poireau ; la page d'analyse lit l'analyse rangée à la version courante sans appel au serveur (version antérieure ou lecture refusée : `analyzeFight`, qui rend l'ancienne analyse si le journal est illisible) ; bouton « Réanalyser » (`analyzeFight` avec `force`, propriétaire vérifié, délai d'une heure après un journal illisible, plafond du jour compté). Combats sans `ownerUid` ignorés par le déplacement.
- 5 décembre : l'archive Git des combats (`LWGarden/Data/fights`, workflow « Archive des combats ») quitte le dépôt d'IA ;
  le workflow « Import des combats » de HQ est retiré. HQ archive seul (`archive.ts`) ; le dépôt d'IA lit une copie
  (`HqCopy.py`). Garden ne sert plus qu'au déploiement (`Garden.py push`, `publications.json`).

## Questions stratégiques (2026-12-05)

- Écran Statistiques, sous les constats : « Poser une question à Claude ». 3 questions suggérées tirées des cartes (objet le
  plus utilisé et sa part du maximum, version la plus récente en baisse, plus grande cause de défaite) ; une puce, ou
  l'icône d'aide du titre d'une carte, pré-remplit le champ et ouvre le fil sans envoyer. Fil en panneau de 400 px à
  droite à partir de 1 200 px de large (`largeurPanneauQuestions`, les cartes passent sur une colonne), en page entière
  en dessous. Confirmation du coût à chaque question (« Question N sur 10 »).
- `askStatsQuestion` (poste `question-stats`, même plafond du jour) : la première question construit côté serveur le
  contexte du fil, figé dans `statsThreads/{id}` (120 000 caractères au plus, troncature dite à Claude) : poireaux de
  l'appelant (8 au plus, vérifiés), fiche des objets équipés (PT, portée, ligne de vue, recharge, usages par tour,
  valeurs réelles), usage par tour et part du maximum possible, rapports de combat (recherches écourtées, coupures du jeu, PT perdus par tour) avec
  leur n, et le résumé des cartes. Le fil n'est rangé que si la réponse arrive. 10 questions par fil ; une question qui
  échoue ne compte pas. Sortie structurée : verdict, réponse, faits (chiffre, n), limites, suites (ticket pour l'IA,
  équipement, analyse des combats). HQ n'a pas d'écran de ticket libre : « Ouvrir un ticket pour l'IA » copie le texte.
- Filtres changés pendant un fil : bandeau « Nouveau fil avec ces filtres ». « Fils précédents (n) » du même périmètre,
  en lecture seule.
- Carte « Mon équipement sert-il ? » : « % du max » (usages par tour sur le maximum possible : recharge, usages par
  tour, PT) et « Dégâts / PT » (dégâts directs, force actuelle du poireau, critique moyen) ; « — » avec la raison en
  infobulle sans donnée. Calcul en double app / serveur, cas partagés dans `functions/test/fixtures/stats-questions.json`.
- 5 décembre (suite) : Garden et tout le Python quittent le dépôt d'IA. Déploiement : `npm run deploy` (`scripts/deploy/`) ;
  combats : `npm run fights:copy` et `npm run fights:summary` (`scripts/fights/`) ; historique des versions :
  `data/publications.json` (HQ lit aussi l'ancien `LWGarden/Data/`). L'outil d'équipement `ExternalTooling/loadout` est
  retiré : à refaire dans HQ.

## Déploiement des IA par HQ (ADR-003, décidé le 2026-12-05)

- Mode par éleveur (`workflow` ou `hq`) ; l'administrateur passe aussi en `hq` après essai. Commit de la branche par
  défaut aux checks verts. Numérotation reprise de `publications.json` pour l'administrateur, à 1 pour un nouvel
  éleveur. Suppression sur confirmation, tous comptes. Affectation manuelle de l'IA d'un poireau.
- Étapes : 1 aperçu à blanc · 2 déploiement · 3 retour arrière et suppression · 4 affectation. Étape 1 livrée le 2026-12-05. Étape 2 écrite le 2026-12-06, pas encore essayée sur Leek Wars. Étape 3, partie suppression, écrite le 2026-12-06, pas encore essayée sur Leek Wars ; retour arrière à faire.
- Étape 1, aperçu à blanc : onglet Déploiement › « Aperçu du déploiement (sans écriture) ». `previewDeploy`
  (`functions/src/hqDeploy.ts`, 300 s, 10 aperçus par jour, compteur `usage/previewdeploy-{uid}-AAAA-MM-JJ`) lit le commit
  (tête de la branche par défaut, ou `commit` donné : refusé s'il n'est pas sur cette branche, API compare), l'état de ses
  checks (check-runs et statuts : vert, rouge, en cours, aucun, illisible si le jeton n'a pas la permission), l'arbre
  (`git/trees?recursive=1`) et le code de chaque IA une seule fois (`git/blobs`). Puis, compte par compte (`ownerUid` vérifié
  avant toute session), `ai/get-farmer-tree` et `ai/read` des IA déjà présentes : dossiers et IA à créer, IA à mettre à
  jour, inchangées, IA et dossiers présents seulement sur le site. `src/**/*.ts` hors `src/_oldLeekScript/` (2026-12-14 : les dossiers listés par `scripts/deploy/compilation.json` du dépôt d'IA partent compilés en `.js`, comme par son workflow ; ADR-003) ; `DEPLOYED.ts`
  hors comparaison ; un chemin avec `..` ou un lien symbolique fait échouer l'aperçu. Un compte en échec ou hors délai
  (270 s) porte son erreur, les autres continuent. Comparaison reprise de `scripts/deploy/` du dépôt d'IA, cas dans
  `functions/test/fixtures/deploy-plan.json` (pas encore rejoués côté dépôt d'IA). Rien n'est écrit, ni sur Leek Wars ni
  dans le dépôt. Dépôt refusé au-delà de 2 000 IA, 1 Mo par IA ou 20 Mo au total (tailles de l'arbre Git) ; délai de
  20 s sur chaque requête GitHub (`gh`) et Leek Wars (`lwSend`) ; `farmerId` pris dans l'id du document de compte.
- Charge : dans le format lu par `scripts/deploy/`, `ai/get-farmer-tree` ne donne que des chemins (taille et date non vérifiées), donc un aperçu lit chaque IA présente (`ai/read`),
  soit environ 115 requêtes par compte à 4 par seconde ; d'où le plafond de 10 aperçus par jour.
- Étape 2, déploiement en mode `hq` (`functions/src/hqDeployRun.ts`, fonctions pures dans `deployRelease.ts`) :
  - Mode : `users/{uid}.deployMode` (`workflow` par défaut, ou `hq`), changé par `setDeployMode` (refusé pendant un
    déploiement). En mode `hq`, `deployAIs` refuse, `setGithubRepo` n'exige plus le workflow, `deployStatus` ne lit ni
    runs ni tags `leek-*` : le dernier déploiement `ok` de HQ tient lieu de tag.
  - Écran : choix du mode, « Déployer avec HQ » (aperçu du commit de tête, puis confirmation), suivi en direct du
    déploiement en cours (`deployments/{id}`) compte par compte, journal des 10 derniers (numéro, commit, date, état).
  - `startDeploy({commit})` (300 s) : mode `hq`, commit sur la branche par défaut et checks au vert, plafonds de taille,
    un commit de `src/` au moins, 10 comptes au plus. 10 par jour (`usage/hqdeploy-{uid}-AAAA-MM-JJ`, lu avant toute requête
    GitHub puis recompté en transaction) ; un seul en cours par éleveur
    (`usage/deployLock-{uid}`, transaction, expiré 20 min après le dernier compte commencé ; un déploiement resté en cours
    passe en échec au lancement suivant). Crée `deployments/{id}` : `ownerUid`, `commit`, `sha7`, `srcCommit`, `titre`
    (ligne `Version:` du dernier commit de `src/`, sinon son sujet), `numero`, `hash`, état global et état par compte
    (`en attente`, `en cours`, `ok`, `partiel`, `échec`, compteurs, erreur).
  - File Cloud Tasks `deployAccount` (`onTaskDispatched`, `maxConcurrentDispatches: 1`, 900 s, 2 essais) : une tâche par
    compte, une à la fois pour tout HQ, au débit de `slot()`. Au dernier essai en erreur, le compte passe en `échec`. Choisie plutôt qu'un déclencheur Firestore enchaîné : l'ADR
    la prévoit, elle sérialise les comptes de tous les éleveurs, et un arrêt brutal est rejoué une fois. Chaque tâche relit
    le commit sur GitHub par son sha (le code des IA n'entre pas dans Firestore) et vérifie l'empreinte du lancement.
  - Par compte (`ownerUid` et `farmerId` vérifiés avant toute session) : dossiers absents (`ai-folder/create {path}`), IA
    absentes (`ai/create {folder, name, version: 4}` puis `ai/write {path, code}`), IA dont le code diffère (`ai/write`),
    puis la corbeille si demandée (étape 3), puis `DEPLOYED.ts`, réécrit seulement si sa constante `DEPLOYED_VERSION` change. Chemin rendu par
    `ai/create` différent du chemin demandé : erreur. Refus
    `rate_limit` : 3 nouveaux essais (2, 4, 8 s). Relancer le même commit n'écrit que ce qui diffère. Pendant l'écriture
    (`usage/deployAccount-{farmerId}`, gardé entre deux essais, expiré au bout de 33 min), `startFights`, `startTestSeries` et une série en cours refusent de lancer un combat.
  - Chemins d'IA (aperçu et déploiement) : caractères de contrôle, segment de plus de 100 caractères et chemin de plus de
    500 caractères refusés ;
    `src/_oldLeekScript/` exclu quelle que soit la casse.
  - Numéro : `deployCounters/{uid}` (transaction). Un commit de `src/` déjà numéroté garde son numéro, des sources
    d'empreinte identique (`hashSources` de `publications.mjs`) gardent le dernier, sinon plus grand + 1 ; un nouvel
    éleveur commence à 1. Administrateur : `data/publications.json` importé au premier déploiement (numéro commun à tous
    les comptes, comme `nextVersionNumber`), publications rattachées à lui.
  - Publication par compte qui a changé : `publications/hq-{deploymentId}-{farmerId}`, champs de `publications.json` plus
    `ownerUid`. L'archivage et l'export ne lisent que les publications de l'éleveur (un fork partage les commits de son
    modèle) ; celles copiées de `publications.json` portent désormais `ownerUid` de l'administrateur (`refreshPublications`,
    `migrate-owner.js`), et `publicationsOf` les lit par requête sur `ownerUid`.
  - Cas de référence : `functions/test/fixtures/deploy-release.json` (sorties de `release.mjs` et `publications.mjs` du
    dépôt d'IA du 2026-12-06), rejoués par `test/deployRelease.test.js`.
  - Console Google : API Cloud Tasks activée par le workflow Firebase ; le compte de service des Functions doit pouvoir
    mettre en file (rôle Cloud Tasks Enqueuer) et agir en tant que lui-même (Service Account User).
- Étape 3, suppression (`functions/src/deployTrash.ts` ; branchée dans `hqDeploy.ts` et `hqDeployRun.ts`) :
  - Candidats : IA et dossiers présents sur le site et absents du dépôt (`siteSeulement`, `dossiersSiteSeulement` de
    `planOf`). Jamais supprimés : `DEPLOYED.ts` ; l'archive `_oldLeekScript/` (toute casse) ; une IA jouée par un poireau
    du compte (« gardée : utilisée par <poireau> ») ; une IA qu'une IA de poireau inclut ou importe, de proche en proche
    (« gardée : importée par <IA> ») ; un dossier qui contient encore une IA ou un dossier gardés. Chemins comparés sans
    casse : en cas de doute, HQ garde.
  - IA des poireaux : `farmer/get/{farmerId}` (API publique, champ `leeks[id].ai_path` ; `null` : poireau sans IA), plus
    `leek_ais` de `ai/get-farmer-tree` s'il est présent (poireau -> chemin, lu par le site dans `filesystem.ts`, sans le
    cache de l'API publique) : union des deux. Champ illisible, ou IA de poireau absente du site et du dépôt : aucune
    suppression sur ce compte, avec le poireau et le chemin dans le refus.
  - Dépendances, suivies depuis toutes les IA de poireau, celles du dépôt comprises (code du dépôt déjà en mémoire ; code
    du site lu par `ai/read`, 1 Mo au plus par IA, 200 lectures au plus) : `include("…")` (LeekScript) et `import … from
    "…"`, `export … from "…"`, `import "…"`, `import("…")` (TypeScript), cherchés dans tout fichier, hors commentaires
    puis dans le code brut. Chemin résolu depuis le dossier de l'IA, `..`, `.` et `/` (racine) comme `FileSystem.find`
    du site ; nom essayé tel quel, `.js` ramené à `.ts` (convention du site : `import { x } from './fichier.js'`), puis
    `.ts`, `.leek`, `.js` ou sans extension. Aucune suppression sur le compte si un code est illisible ou trop gros, ou si
    une IA du site inclut ou importe (chemin relatif) un fichier introuvable. Ignorés : dépendance introuvable dans le code
    du dépôt, ou vue seulement dans le code brut ; import TypeScript sans `./`, `../` ni `/` qui ne désigne aucune IA
    (module du jeu). Motifs bornés et commentaires retirés en un passage : temps linéaire.
  - Ordre repris de `deployLocalAis` (`scripts/deploy/deploy.mjs`) : après les écritures, IA (`DELETE ai/delete {path}`),
    puis dossiers vidés des plus profonds aux moins profonds (`DELETE ai-folder/delete {path}`), puis `DEPLOYED.ts`. Un
    dossier dont une IA n'a pas pu partir, ou non confirmée, est gardé, ses parents aussi.
  - Aperçu : chaque compte porte `corbeille` (`ia`, `dossiers`, `gardees` avec `poireaux` et `importeePar`,
    `dossiersGardes`, `refus`), ou `corbeille.erreur` si une lecture échoue. Écran : « À mettre à la corbeille (si
    demandé) » et « Gardées (jouées par un poireau ou importées) ».
  - Lancement : case « Mettre à la corbeille les N IA absentes du dépôt », décochée par défaut ; cochée, une seconde
    confirmation liste les chemins par compte. `startDeploy({commit, supprimer: true, corbeille: {farmerId: chemins}})` :
    sans liste, refus ; 10 comptes et 200 chemins par compte au plus, chemins validés (`normalizeAiPath`, 500 caractères
    au plus), comptes de l'appelant seulement. Empreinte de chaque chemin (SHA-256 tronqué) rangée dans
    `deployments/{id}.corbeilleConfirmee`. La tâche du compte refait la liste au moment d'écrire et ne supprime que
    l'intersection avec les empreintes confirmées : jamais un chemin que l'éleveur n'a pas vu.
  - Plafond : plus de 200 suppressions (IA et dossiers) sur un compte, HQ n'en fait aucune et le dit (`corbeille.refus`).
    Arrêt après 5 échecs sur un compte. Corbeille refusée ou en erreur : compte `partiel`, le code reste écrit.
  - Suivi : `comptes.{id}.corbeille` (`supprimees`, `dossiersSupprimes`, `gardees`, `dossiersGardes`, `erreurs`, `echecs`,
    `refus`, `nonConfirmees`) ; publication du compte avec `deleted_files` et `deleted_folders`. Cas dans
    `functions/test/fixtures/deploy-trash.json`.
- 2026-12-06 : un commit sans checks qui ne change que `data/`, `docs/` ou des `.md` (ex. `publications.json` poussé par un workflow, que GitHub ne fait pas tester) reprend les checks de son plus proche ancêtre testé (10 commits au plus, `dataOnly` dans `hqDeploy.ts`).

## Totaux des statistiques par jour (2026-12-10, étapes 1 à 4 : serveur, app et questions)

- Décidé : l'écran Statistiques lira des totaux calculés par le serveur, sans plus lire `fights` ni de plafond. Un
  document par éleveur et par jour civil de Paris, `statsJours/{uid}_{jour}`, recalculé en entier à partir des combats du
  jour (idempotent : combat réécrit, déclencheur rejoué, rapport ajouté après coup se règlent seuls).
- Calcul pur (`functions/src/statsDays.ts`, `SCHEMA` = 1) : combats comptés comme l'écran (terminés, hors test et défi,
  solo, fermier ou équipe) ; un groupe par sorte × version × composition (noms triés de `us`), pour ne jamais compter
  deux fois un combat fermier ou équipe. Groupe : premier combat (date, id, version), `agg` (V/N/D, inconnus, écart au
  talent et variance), tranches de talent, causes des défaites, gaspillage, liste des combats (id, date, écart, version du
  rapport ou -1 si le journal est indisponible) et, par poireau, dernier talent et niveau, gaspillage, usage de
  l'équipement (items par clé, dernier équipement), PT relevés par les rapports (pour `statsQuestions`, étape 4).
  Fixtures `functions/test/fixtures/stats-fights.json` (317 combats pseudonymes, 5 jours) et `stats-days.json`
  (`MAJ_FIXTURES=1 npm test`) ; `test/statsDays.test.js` recalcule les cartes sur la liste des combats et les compare aux
  sommes des groupes pour 4 sortes × 4 versions × 7 périmètres × 2 périodes.
- Stockage (`functions/src/statsDaysStore.ts`) : déclencheur `markStatsDays` sur `fights/{id}` (marqueur
  `statsDirty/{uid}_{jour}` posé par un `set` si la vue utile du combat change, sans lecture ; `echecs` et `dernierEssai`
  pour les jours en échec) ; appelable `refreshStats({forcer})`, un seul appel à la fois par éleveur (réservation
  `statsMeta.appelJusqua`, sinon réponse `occupee` immédiate) : jours marqués (écriture en transaction sans écraser une
  lecture plus récente, `luA`, puis suppression du marqueur), jours forcés (40 au plus par appel, 400 derniers jours,
  300 par jour), puis reprise de tous les combats par pages de 500, reprenable (`statsMeta/{uid}`), 90 s de travail par
  appel. Réponse : `refaits`, `reste`, `differes` (jours en attente après échec ou abandonnés), `reprise`, `erreurs`,
  `encore`. Règles : `statsJours` lu par son propriétaire, `statsMeta` par son chemin ; `statsDirty`
  fermé. Index `statsJours (ownerUid, jour DESC)` ; `groupes` exclu de l'indexation.
- Mesures : 21 à 30 Ko par jour sur la fixture, 62 Ko pour 500 combats sur un jour ; jour réel du 9 décembre
  (228 combats comptés, 7 groupes) : 24 Ko, totaux égaux à ceux de la liste. Garde-fou : un jour au-delà de 900 Ko n'est
  pas écrit, l'erreur est rendue et journalisée.
- App (étape 3) : l'écran Statistiques ne lit plus `fights`. Il lit `statsMeta/{uid}` (état de la reprise) puis les
  documents du jour de la période (`mine('statsJours')`, `jour` ≥ premier jour, tri `jour` décroissant), par pages de 32
  converties au fil de l'eau (`lib/features/stats/stats_jours.dart`) : 30 j = aujourd'hui et les 30 jours civils pleins
  de Paris qui précèdent, 32 lectures ; Tout = un document par jour avec combats. Cartes, versions proposées, poireaux,
  journaux à analyser, résumé envoyé à Claude et questions suggérées sont calculés sur les groupes (`stats.dart`) :
  filtre poireau = composition qui le contient, compte ou tous = composition qui croise ses poireaux. Plus de plafond
  ni de combats allégés (`maxCombatsLus`, `combatPourStats` retirés).
- Mise à jour : `refreshStats` appelé en arrière-plan après le premier affichage, à la fin d'un relevé (`forcer` = hier
  et aujourd'hui) et à la fin d'un lot d'analyse (`forcer` = jours des combats traités) ; appels enchaînés, jamais deux
  à la fois, tant que `encore` (20 au plus ; `occupee` : rappel toutes les 4 s avec les mêmes jours, 80 fois au plus),
  puis relecture des seuls jours recalculés (relecture complète si la reprise avançait). Erreurs et jours abandonnés
  dits une fois sous les filtres, avec « Réessayer ». Reprise en cours : « Calcul des totaux en cours… N jours » à la
  place des cartes, constats et suggestions désactivés. Document d'un autre schéma : ignoré, l'écran invite à mettre
  l'app à jour (schéma plus récent) ou à patienter (plus ancien). Lecture en échec (index en construction) : état
  d'erreur avec « Réessayer ».
- Écarts visibles avec l'ancien écran : période en jours civils de Paris (jusqu'à un jour de combats en plus), point par
  jour de la carte 2 au jour de Paris (et non du téléphone), égalités départagées par l'id (combats à la même seconde)
  et par la clé (items de la carte 7 à usage égal), battle royale plus comptée pour l'état « Aucun combat pour
  l'instant ». `test/stats_jours_test.dart` compare l'ancien calcul (gardé dans `test/stats_reference.dart`) au nouveau
  sur les fixtures du serveur : 4 sortes × 8 périmètres × 4 versions × 2 périodes.
- Questions (étape 4, `functions/src/statsQuestions.ts`) : le contexte d'un nouveau fil somme, par poireau demandé, les
  groupes des documents du jour de la période qui le contiennent, de la sorte et de la version du fil (`addDay`) : V/N/D
  et écart au talent, usage de l'équipement, part des tours sous les PT max, rapports. Même source et même période que
  les cartes (aujourd'hui et les N jours civils pleins de Paris, `firstDay` = `premierJour` ; « tout » : tous les jours,
  par pages de 60, 1 080 au plus) ; `selectFights` (500 combats lus par poireau) n'y sert plus, `echantillonTronque`,
  `lus` et `limiteDeLecture` disparaissent. Totaux incomplets dits à Claude (`totauxPartiels`, règle 9 de la consigne) :
  reprise pas finie au schéma courant, documents d'un autre schéma, plafond de lecture, jours marqués à recalculer
  (`statsDirty`, 100 lus au plus ; pas de recalcul ici, l'app appelle `refreshStats`). Écarts : tours sous les PT max à
  la règle de l'app (`turns` du poireau, sinon du combat ; l'ancien calcul ignorait le poireau sans `turns`), talents
  des fermiers plus remplis depuis le détail rangé (`withFarmerTalents`, comme l'écran), « autres objets utilisés » :
  les 10 plus utilisés. Lectures par question : poireaux, catalogue, `statsMeta`, marqueurs, puis 31 documents sur 30 j
  (au lieu de 500 combats par poireau). `explainStats` dit la règle de période à Claude. `test/statsQuestions.test.js`
  compare ces totaux à l'ancien calcul sur la liste (`test/statsQuestionsReference.js`) : 4 périodes × 4 sortes × 4
  versions × 5 poireaux.
- Correctifs après revue de sécurité (10 décembre) : marqueurs `statsDirty` lus sur la période, les plus récents d'abord
  (`readDirty`, index `statsDirty (ownerUid, jour DESC)` ; index en construction : erreur `unavailable` claire, rien de
  facturé), aussi dans `refreshStats` ; clé et plafond Claude vérifiés avant les lectures, refus sans appel quand aucun total
  n'existe (reprise jamais commencée ou en cours), documents mal formés ignorés et signalés, version de 7 ou 40 caractères,
  reprise arrêtée sur un jour ni écrit ni marqué.

## Restes connus : lecteur de combat et boucliers adverses (2026-12-11)

- Lecteur en ligne « grille vide, pas d'icône » : le client ajoute `?0` à toute texture (`?2?0` aux chapeaux), et `lwAsset`
  répondait 404 à toute chaîne de requête depuis le 10 décembre. Un chemin accepté suivi d'un à trois nombres (`?N`) est
  désormais redirigé (301 en cache) vers le chemin nu, sans appel à Leek Wars ; toute autre chaîne reste en 404. Vérifié en
  local (lecteur construit, en-têtes de `firebase.json`, relais compilé, combat 55667928 dans Chromium) : combat dessiné et joué,
  aucune image en 404, sons en 200 ; avec l'ancien relais, même essai : grille vide et 58 réponses 404.
- Avatars dans le lecteur : le client les demande en `/avatar/<id>.png?<avatar_changed>`, chemin que le site du lecteur ne
  relayait pas. `/avatar/**` est réécrit vers `lwAsset` avec la même CSP fermée ; seul `/avatar/<id>.png` est relayé, en PNG
  seul (fichiers envoyés par des joueurs : pas de SVG), le compteur est ôté par la redirection, cache d'un jour.
  Aucun changement de la surcouche.
- Son sur Android : la WebView du lecteur n'exige plus de geste pour jouer un son (`setMediaPlaybackRequiresUserGesture(false)`,
  `webview_flutter_android` passé de dépendance transitive à directe, même version). Web inchangé (`allow="autoplay"`).
- Journaux d'IA dans le lecteur : non faits, choix motivé dans l'ADR-004 (connexion simulée dans le code tiers, donnée privée,
  l'« Analyse du combat » les lit déjà).
- Boucliers adverses des combats passés (`hitsOut`, `hitsIn`, `enemyAbsShield`, `enemyRelShield`) : `INDICATORS_VERSION` reste
  à 1. `fillIndicators` (analyse, revue, recommandations : les seuls lecteurs de ces champs) complète les indicateurs rangés qui
  ne les ont pas depuis le détail rangé (`fightRaw`), sans appel à Leek Wars, et ne réécrit que ces champs (`withShields`) :
  la vue des statistiques ne change pas, aucun jour n'est marqué. Détail non rangé : champs à null (inconnus). Au plus les 50
  combats d'un appel, une fois par combat : ni rafale, ni planificateur.

## Banc de combats : M1 à M4, moteur officiel (2026-12-11 et 12, ADR-005)

| # | Jalon | Critère de réussite vérifiable | Statut |
|---|---|---|---|
| M1 | Un combat sur Google Cloud : image `moteur/` construite par le workflow, job Cloud Run `kassleek-moteur`, `runEngineProbe` (administrateur ; carte « Sonde du moteur » retirée de l'écran le 2026-12-12, mode gardé côté serveur) joue 8 tâches × 5 combats (poireau en miroir et contre `Test_Offensif`, `Test_Tank`) au commit en ligne, résultat dans `engineProbes/{id}` | 40 combats rendus avec vainqueur, tours, opérations ; affichés : durée d'un combat (médiane, max), transpilation, mémoire max, démarrage d'une tâche, vCPU-secondes, coupures au temps, même graine rejouée → même résultat | livré, joué sur Cloud Run les 11 et 12 décembre |
| M2 | Contrôle de la campagne de sensibilité (phase 0) : `runEngineProbe({mode: "controle"})` (bouton retiré avec la carte, mode gardé côté serveur) ; 32 combats du profil en ligne (16 en miroir, 16 contre `Test_Soigneur`) et 8 rejeux d'une variante « plus offensif » (attaque et avance au niveau au-dessus, `Banc/Variante_offensif.ts` généré par le serveur) aux mêmes graines | 40 combats rendus ; affichés : bilan, marge de PV et tours par groupe, avantage du premier camp en miroir, paires variante/témoin (différents, meilleurs, écart moyen) | livré, joué le 2026-12-12 sur Kassbi (40 sur 40) |
| M3 | Comparaison des builds : `runEngineProbe({mode: "builds"})` (bouton retiré avec la carte, mode gardé côté serveur) ; build en ligne, build magie (force passée en magie, Lance-flammes, Double gun, Venin) et build mixte (même capital partagé), 8 graines contre `Test_Soigneur` et 8 en duel contre le build en ligne ; recettes fixées dans `buildVariants`, niveau 90 requis | 40 combats rendus ; affichés : bilan, marge et tours par build et adversaire, paires contre le build en ligne | livré, jamais joué : remplacé par le tournoi (M4) |
| M4 | Tournoi d'archétypes (analyse de sensibilité des profils et des builds) : `runEngineProbe({mode: "tournoi", config})`, carte « Tournoi d'archétypes » de Combats → Sensibilité ; chaque candidat (build × profil) joue chaque adversaire (build et profil choisis) sur les mêmes graines ; builds, profils (neuf poids aux niveaux nommés), adversaires et graines réglés à l'écran, validés par `tournamentConfig` ; jusqu'à 1 000 combats par tournoi (200 tâches de 5, 8 de front), 1 200 par jour | tableaux : classement des candidats, par build, par profil, build et profil contre adversaire (score, marge de PV, tours) ; export `?probes=1` | livré, premier tournoi lancé le 2026-12-12 (480 combats, version 48) |

- Lanceur et script d'entrée joués hors Docker et dans l'image construite en session (base locale : même empreinte, autorité du
  proxy de la session ajoutée) ; appel réel à Cloud Run, IAM, adresses signées et Artifact Registry non vérifiés.
- Essai local avec le code de Kassbi (ADR-005) : 20 combats sur 20, ~2,5 min par combat, 10 combats ≈ 30 min (plafond de
  tâche porté à 60 min) ; un jumeau coupé à froid a divergé : « même graine » peut répondre « non » sous charge.
- Sonde du 2026-12-11 sur Cloud Run (Kassbi, horloge relâchée) : 0 coupure, graines identiques, tour le plus long 5,2 s ; mais
  28 combats rendus sur 40, les 4 tâches arrêtées au délai (combat : médiane 158 s, max 582 s ; 29 507 vCPU-s). D'où 8 tâches
  × 5 combats, budget de durée par tâche (arrêt propre, `nonJoues`) et PV finaux par camp (`margePv`).
- Constats du stratège (2026-12-11) pris en compte dans M2 : adversaire soigneur (nuls au tour 64, dégâts repris par les
  soins), attaque et avance parmi les poids qui varient, nuls et marge de PV mesurés à part.
- Contrôle du 2026-12-12 sur Kassbi (40 sur 40, sans coupure) : 18 nuls sur 40 (9 sur 16 contre le soigneur) ; variante plus
  offensive sur 8 paires : 4 V 1 D 3 N contre 5 V 1 D 2 N, marge meilleure 5 fois sur 8 ; marge en miroir de −82 à +74 : le
  bruit d'un combat dépasse l'effet d'un cran de poids, le criblage de 16 profils est abandonné au profit des builds (M3).
- Hors M2 : criblage factoriel des profils (phase 1), pool d'adversaires réels, mesure à 1 vCPU.
- Écran Sensibilité au 2026-12-12 (`tournoi_moteur.dart`) : seul le tournoi s'y lance. Deux onglets, « Résultats » (état du
  dernier tournoi, tournois à cumuler, tableaux) et « Réglages et lancement » (builds, profils, adversaires, graines, estimation
  du coût, confirmation). La carte « Sonde du moteur » et ses boutons (sonde, contrôle, comparaison des builds) sont retirés.
- Cumul : chaque tournoi enregistre la version de l'IA ; les tournois cochés de mêmes builds, profils et adversaires se cumulent
  (`tournoi_cumul.dart`), un jeu de tableaux par version ou un seul si « Grouper les versions de l'IA » est coché.
- Réglages : un build ou un profil peut être « Adversaire seulement (pas candidat) » ; modèles de profil tirés des robots
  `Tests/Test_*.ts` et des livres `Main/*_Book.ts` ; menu « Réglages prêts » : défaut (4 archétypes × 5 profils, 480 combats) et
  « PT de Kassbi » (build réel à 14 PT, ancien à 10 PT, variantes à 13 et 15 PT, mage), « Force contre mage » (build réel de Kassbi sous six
  profils contre un mage, 180 combats) ; caractéristiques négatives acceptées (malus de composants).
- Conservation : graines du tournoi dans `engineProbes/{id}.graines` ; déroulé et journaux de chaque combat archivés sans
  expiration (`moteur/combats/{id}/t{tâche}.json.gz`), lus par l'export `?probe=<id>&combat=<clé>` (ADR-005). Reste à faire :
  revoir un combat archivé dans le lecteur.

## Combats du tournoi d'IA (2026-12-13)

- Écran Combats : onglets « Classés | Test | Tournois | Sensibilité ». « Tournois » (`tournois_ia.dart`) liste nos combats du
  tournoi d'IA de Leek Wars, toutes manches et toutes nuits par défaut (1 500 combats affichés au plus), filtrables par manche,
  nuit et résultat (bilan par compte) ; un appui ouvre le
  combat dans le lecteur (`fightForPlayer` avec `tournoi: true`).
- `syncAiTournament` (`functions/src/aiTournament.ts`) : lit la semaine (`ai-tournament/get-week`), puis la liste de nos combats
  par compte, manche et nuit (`ai-tournament/my-fights`, session du compte, une requête par nuit ; une nuit classée n'est jamais
  redemandée) et range une ligne par combat et par compte dans `aiTournamentFights/{combat}-{fermier}` ; état dans
  `aiTournamentMeta/{uid}`.
- Détail (`fight/get`) et journal de l'IA rangés dans `fightRaw`, marqués `tournoi: true`. Leek Wars limite la lecture des combats
  (`fight_read_quota`, environ 1 000, partagé avec la synchro) : 40 détails au plus par appel, défaites puis nuls puis victoires,
  un combat rangé n'est jamais relu, arrêt au premier refus de quota puis pause de 50 min. Boutons « Relever (40 détails) » et
  « Ranger 200 détails ».
- Export : `?tournois=1[&round=][&after=]` liste ces combats (résultat, manche, nuit, `detail`) ; `?fights=<id>` rend détail et
  journal rangés ; `?list=1` les écarte sauf `tournois=1` ou `tournois=only`.
- Semaine relevée : la dernière ; si elle n'a encore aucune nuit jouée (semaine suivante déjà ouverte), la semaine jouée d'avant
  (ids non consécutifs : recherche en descendant, 12 essais au plus, retenue dans `aiTournamentMeta.previousOf`).
- À valider en ligne : `my-fights` avec la session d'un compte (refusé avec une clé d'API : `wrong_token`).

## Classements du tournoi d'IA, semaine après semaine (2026-12-15)

- Onglet « Tournois » : bascule « Combats IA | Évolution IA | Tournois du jeu ». « Évolution IA » (`tournois_evolution.dart`) lit Firestore seulement et
  trace, pour le mode choisi (Solo par défaut, Éleveur, Battle royale, Équipe, Guerre) et un trait par compte : le classement
  final de chaque manche (part des participants classés derrière nous, ou score, ou talent ; rang brut, IA inscrite au toucher),
  le talent nuit après nuit, et les victoires, nuls et défaites en barres empilées. Dessous, le classement général de chaque
  semaine en tableau (points, place par manche). Rappel affiché en Équipe et Guerre : les coéquipiers ne sont pas nous.
- `syncAiTournamentResults` (`functions/src/aiTournamentResults.ts`), bouton « Relever les classements » : lit chaque semaine
  depuis la première (`ai-tournament/get-week/<id>/0`, ids non consécutifs retenus), puis `ai-tournament/results/<manche>/<nuit>/<page>`
  (20 lignes par page, jusqu'à trouver nos comptes) pour chaque nuit classée. Range `aiTournamentResults/{fermier}-{manche}-{nuit}`
  (`absent: true` si le compte n'y figure pas) et `aiTournamentGeneral/{fermier}-{semaine}` (ligne de Leek Wars pour les 20
  premiers ou `me`, sinon points recalculés : classés de la nuit finale - place + 1, sans rang général). Une nuit rangée n'est
  jamais relue ; aucun `fight/get`, donc rien du quota de lecture des combats. Appels de 30 s repris par l'app tant que `more`.
- Rang général : lu aussi par la synchro des comptes dans `ai_tournament_history` de `farmer/get` (rang, classés, points, place
  par manche, pour chaque semaine jouée), rangé dans `aiTournamentGeneral` sans requête de plus.
- « Tournois du jeu » (`tournois_jeu.dart`) : tournois quotidiens de chaque poireau, de chaque éleveur et de chaque composition
  d'équipe. Leek Wars n'en rend que les 6 ou 7 derniers (`tournaments` de `leek/get`, `farmer/get`, `team/get`) : la synchro des
  comptes (`syncOne`, `functions/src/classicTournaments.ts`) les range dans `classicTournaments/{type}-{entité}-{tournoi}`
  (tours gagnés, stade atteint sur 5 tours, 32 inscrits) et n'écrit que si le relevé change (`accounts.tournamentsSig`) ;
  `team/get` au plus toutes les 3 heures. Graphique : stade atteint par tournoi, un trait par poireau, éleveur ou composition ;
  bilan dessous (tournois, tours gagnés en moyenne, meilleur stade).
- Export : `?classements=1` rend ces lignes (`results`, `general`, `jeu`).
- À valider en ligne : le premier relevé (environ 400 requêtes sur 4 semaines) et le rendu des graphiques sur téléphone.
