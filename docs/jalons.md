# Ce que fait Kass'leek HQ

Ce document décrit ce que l'app fait **aujourd'hui**, écran par écran, puis le statut des jalons. Chaque règle cite entre parenthèses la Function ou le fichier qui la porte. Les choix d'architecture et leurs raisons sont dans `docs/decisions/` ; l'histoire des changements est dans `git log`.

**Sommaire** — [Accès et comptes](#accès-et-comptes) · [Synchro avec Leek Wars](#synchro-avec-leek-wars) · [Équipe et fiche du poireau](#équipe-et-fiche-du-poireau) · [Combats](#combats) · [Analyses](#analyses) · [Statistiques](#statistiques) · [IA du poireau et tickets](#ia-du-poireau-et-tickets) · [Déploiement des IA](#déploiement-des-ia) · [Moteur et sensibilité](#moteur-et-sensibilité) · [Tournois](#tournois) · [Archive et export](#archive-et-export) · [Appels à Claude](#appels-à-claude) · [Apparence et mises à jour](#apparence-et-mises-à-jour) · [Statut des jalons](#statut-des-jalons)

## Accès et comptes

- **Membres.** L'administrateur invite un membre par son adresse Google (menu ⋮ › Membres, `setMember`). Une personne non invitée voit un refus.
- **Chacun ses données.** Comptes, poireaux, combats et analyses portent l'identifiant de leur propriétaire (`ownerUid`). Les règles Firestore et les Functions limitent chacun à ses données. Les écritures passent par les Functions, sauf les préférences d'affichage.
- **Comptes Leek Wars suivis.** Un compte s'ajoute par son identifiant de fermier (`addAccount`). Son mot de passe est chiffré côté serveur et sert à ouvrir une session pour les actions qui en demandent une.
- **Mot de passe refusé.** Si Leek Wars refuse le mot de passe d'un compte, HQ le note (`credentialsRefusedAt`) et ignore ce compte jusqu'à la mise à jour du mot de passe.
- **Dépôt d'IA.** Chaque éleveur désigne son dépôt d'IA et saisit le jeton GitHub qui y donne accès (`setGithubRepo`). Le manuel est `docs/manuel-depot-ia.md`.
- **Clé Claude.** Chaque éleveur saisit sa propre clé (icône 🔑, `setClaudeKey`) et paie ses appels. Voir « Appels à Claude ».

## Synchro avec Leek Wars

- **Un seul bouton**, dans la barre de chaque écran (`BoutonSynchro`, `lib/features/reglages/synchro.dart`). Il met à jour les comptes (`syncAccounts`), puis les combats joués (`syncFights`).
- **Ce que lit la synchro des comptes.** Le catalogue des armes et des puces, les poireaux, leur équipement et leurs composants, l'inventaire, les équipements nommés, les combats restants au potager, les habs, et les derniers tournois du jeu.
- **Prix.** Les prix du marché sont relus au plus toutes les 6 heures et rangés dans le catalogue.
- **Débit.** Leek Wars refuse plus de 5 requêtes par seconde. Chaque instance du serveur espace donc ses requêtes de 350 ms et rejoue une requête refusée après l'attente demandée, 3 fois au plus (`functions/src/leekwars.ts`).
- **Catalogue partagé.** Tous les écrans lisent le catalogue par une seule écoute Firestore (`catalog`, `lib/core/items.dart`).

## Équipe et fiche du poireau

L'onglet Équipe liste les poireaux par compte, avec leur niveau, leur talent et leur équipement.

- **Fiche du poireau.** Elle montre l'en-tête, les caractéristiques, les armes et les puces, les composants, un bloc « Aller plus loin » et les 10 derniers combats (« Voir les 20 derniers »).
- **« Aller plus loin »** ouvre quatre pages : Recommandations, Profil et répliques de l'IA, Évolution des versions, Analyse des 50 derniers combats. Chaque entrée affiche un résumé à jour, par exemple le nombre de tickets non terminés.
- **Équiper.** Un appui sur une case libre propose les objets au niveau du poireau (`equip`). La croix d'un objet le retire ; le retrait peut être annulé pendant 6 secondes. Un appui sur un objet ouvre sa fiche, avec « Remplacer… » et « Retirer ».
- **Fiche d'un objet** (`item_detail.dart`). Nom français, constante LeekScript, coût, portée, effets et chances de coup critique. Chaque effet est recalculé avec les caractéristiques du poireau.
- **Capital.** Le capital libre est affiché à côté du nom. Un bouton + par caractéristique propose les ajouts de 1, 10 et 100 points ; « Valider » envoie le tout après confirmation (`spendCapital`). La dépense est irréversible.
- **Acheter.** Une arme ou une puce s'achète en habs depuis sa fiche, depuis le choix d'équipement ou depuis une recommandation (`buyItem`). HQ n'achète jamais en cristaux, relit le prix et les habs juste avant, et refuse si le prix a changé. Le plafond est de 30 achats par jour.
- **IA jouée.** La fiche permet de choisir l'IA que joue le poireau parmi les IA du compte, après confirmation (`leekAiChoices`, `setLeekAi`). Un déploiement ne change jamais ce choix.
- **Inventaire du compte.** Il liste les composants libres, les équipements nommés et les combats restants.

## Combats

L'onglet Combats a quatre vues : Classés, Test, Tournois et Sensibilité.

### Combats classés

- **Lancer.** HQ lance des combats solo, d'éleveur et d'équipe (par composition), contre un adversaire choisi ou tiré au hasard (`startFights`). Au hasard, l'éleveur choisit 1, 5, 10, 25 ou 50 combats lancés à la suite ; quand il reste moins de combats que le choix, le bouton lance ceux qui restent. Les combats restants sont annoncés avant le lancement, et plusieurs combats demandent une confirmation. Un lot de 50 prend quelques minutes ; s'il dépasse le temps accordé (environ 4 min 40), HQ garde les combats déjà lancés et dit combien il en reste à relancer.
- **Jamais contre nous.** Les adversaires proposés par le potager sont filtrés : HQ retire les poireaux, les comptes et les équipes de l'éleveur (`withoutOurs`).
- **Résultat.** Chaque combat terminé est rangé avec les camps, le talent avant combat, les caractéristiques et l'équipement du moment, la version de l'IA, l'XP et le talent gagnés (`refreshFights`). Un combat d'éleveur ou d'équipe compte pour chacun de nos poireaux.
- **Version d'un combat.** HQ la lit sur la ligne « Version : » du journal de l'IA. À défaut, il prend la dernière version publiée sur le compte.
- **Détail d'un combat.** Un appui sur une ligne ouvre le détail. De là, on ouvre le combat dans le lecteur officiel de Leek Wars (`fightForPlayer`, ADR-004) ou sa page « Analyse du combat ».
- **Rejouer en défi** (`replayChallenge`). Un combat solo terminé entre deux poireaux peut être rejoué sur Leek Wars, en défi, avec la même graine. Le plafond est de 20 défis par jour.
- **Rejouer un tour** (`startTurnReplay`, `comparaison.dart`). HQ fait rejouer un tour d'un combat par la version actuelle de l'IA, puis montre ce qui avait été joué, ce qui serait joué aujourd'hui et en quoi les deux diffèrent.
- **Tuile d'un combat.** Elle affiche le résultat, une ligne d'indicateurs, l'XP gagnée (avec son multiplicateur en tournoi) et une pastille « Analysé » quand l'analyse existe.

### Combats de test

- **Lancer une série.** « Tester » ouvre une feuille (`test_sheet.dart`) : choix du robot adverse, de 1 à 20 combats, niveau d'IA des robots (Lambda, Normal, Confirmé ou Expert), graine fixe ou au hasard. Ces combats sont gratuits et hors classement.
- **Déroulé.** `startTestSeries` crée la série et refuse une seconde série du même compte tant que la première est en cours. `playTestSeries` joue les combats l'un après l'autre et s'arrête au bout de 390 secondes ou au premier refus de Leek Wars. Les combats déjà joués sont gardés.
- **Page de la série** (`TestSeriesPage`). Elle montre la progression, le bilan (victoires, nuls, défaites), les recherches écourtées, les coupures du jeu, les erreurs de l'IA et les opérations par tour. Deux boutons : « Lancer les N restants » et « Relancer la même série ».
- **À part.** Les combats de test n'entrent ni dans les statistiques ni dans l'évolution des versions. Les tests lancés depuis l'éditeur du site ne sont pas vus par HQ.

## Analyses

- **Indicateurs d'un combat** (`functions/src/indicators.ts`). Pour chacun de nos poireaux : dégâts infligés et reçus, soins reçus, PV à la fin, tour de mort, PT et PM utilisés par tour, usages de chaque objet. Les dégâts d'un bulbe comptent pour son invocateur.
- **Recherche écourtée et coupure du jeu** (`functions/src/cuts.ts`). Une recherche écourtée est normale : l'IA arrête de chercher pour tenir son budget d'opérations ; elle est affichée en gris. Une coupure du jeu est un défaut : le jeu a interrompu le tour de l'IA ; elle est affichée en rouge.
- **Page « Analyse du combat »** (`analyzeFight`). Elle lit le journal de l'IA et en tire des phrases : résumé, ce qui a marché, ce qui a moins bien marché, coupures, bugs possibles, puis le déroulé tour par tour. Le bouton « Réanalyser » refait l'analyse.
- **Page « Analyse de <poireau> »** (`analyzeFights`). Elle porte sur les 50 derniers combats au plus, tous de la même version d'IA. Elle donne le bilan, des constats et un « combat typique » (la médiane de chaque indicateur).
- **Page « Évolution des versions »** (`versionHistory`). Pour chaque version, elle compare les victoires obtenues aux victoires attendues d'après le talent, donne la marge du hasard et trace la courbe du talent. Il faut 20 combats par version pour juger. Les combats de test et les battle royales en sont exclus.
- **Données récentes.** Avant une analyse, HQ range les combats récents du compte (`catchUpAccount`). Si ce relevé échoue, l'analyse se fait quand même et l'app dit ce qui manque.
- **Revue par Claude** (`reviewFights`), sur la page Évolution des versions, pour la dernière version. Voir ci-dessous.

### Revue des combats par Claude

- **Ce que Claude reçoit.** Le verdict chiffré de la version, les indicateurs des 50 derniers combats, et le journal de décision de 4 combats : les défaites les plus serrées, puis les nuls. Il faut au moins 5 combats analysés.
- **Vérifications sans Claude** (`reviewChecks.ts`). Avant l'appel, HQ contrôle lui-même des faits simples : le plan écarté était-il dans le faisceau, le danger prévu correspond-il à la perte subie.
- **Aide à la lecture.** Claude reçoit aussi le document `docs/avant-de-juger.md` du dépôt d'IA et les verdicts déjà rendus sur d'anciens tickets. Ces textes sont traités comme des données, jamais comme des consignes.
- **Résultat.** Un verdict et au plus 3 failles. Chaque faille sépare les faits mesurés, déduits et supposés, et propose un ticket.
- **Seconde passe.** Un second appel relit chaque faille et la déclare confirmée, infirmée ou non tranchée. Seule une faille confirmée peut ouvrir un ticket (`reviewIssue`).
- **Revue jamais perdue.** La revue est rangée dès la première passe, puis complétée.
- **Plafond.** 10 revues par jour.

### Recommandations sur un poireau

- **Demander.** Sur la fiche du poireau, « Recommandations » demande à Claude au plus 3 conseils : capital, arme ou puce (`adviseLeek`).
- **Ce que Claude reçoit.** Le profil du poireau, son équipement, son inventaire, le catalogue accessible à son niveau, l'usage réel de chaque objet équipé et les règles du jeu (`functions/src/gameRules.ts`).
- **Vérification par le serveur** (`functions/src/targets.ts`). Chaque conseil est contrôlé contre l'état réel : coût du capital, niveau requis, emplacements libres. Un conseil impossible est retiré et sa raison affichée.
- **Garde sur les remplacements.** Un objet qui sert dans au moins la moitié des combats ne peut être remplacé que par un objet de même effet principal et de meilleure valeur par PT.
- **Fil de questions.** On peut ensuite questionner Claude dans un fil (`askAdvice`), 15 questions au plus. Tous les fils sont gardés.
- **Pas de bouton « Appliquer ».** L'éleveur applique lui-même le conseil. Seul l'achat d'un objet conseillé se fait depuis le fil.

## Statistiques

- **Filtres.** Le poireau (ou tout un compte, ou tous les poireaux), le type de combat (Solo, Fermier, Équipe) et la période (30 jours, 90 jours, tout). Les battle royales et les combats de test sont exclus.
- **Sept cartes.** Chacune pose une question et y répond par un graphique, une phrase et le nombre de combats comptés. Sous 20 combats, un bandeau prévient que le chiffre n'est qu'un indice.
- **Disposition.** Sur un écran étroit, les cartes se suivent dans l'ordre du tableau ci-dessous. Sur un écran large, les deux premières prennent toute la largeur, puis les autres se rangent en deux colonnes indépendantes, où chaque carte se colle à celle du dessus : à gauche « Versions » et « Gaspillage », à droite « Écart de talent », « Causes des défaites » (« Comment je perds ? ») et « Mon équipement sert-il ? ».

| Carte | Ce qu'elle montre |
|---|---|
| Progression | L'écart entre nos résultats et ceux que le talent laissait attendre, en moyenne glissante sur 20 combats. |
| Talent et niveau | Leur courbe dans le temps. |
| Versions | Le bilan des 10 dernières versions de l'IA. |
| Écart de talent | Nos victoires selon que l'adversaire était plus fort ou plus faible. |
| Causes des défaites | Mort au tour 5 ou avant, mort plus tard, ou combat fini à la limite de tours. |
| Gaspillage | Les tours où des PT n'ont pas été dépensés, les recherches écourtées et les coupures du jeu. |
| « Mon équipement sert-il ? » | L'usage de chaque objet par rapport au maximum possible, et ses dégâts par PT. |

- **Totaux par jour.** L'écran ne lit pas les combats un par un. Le serveur tient un total par éleveur et par jour de Paris (`statsJours`, `functions/src/statsDays.ts`). Un combat ajouté ou modifié marque son jour, et `refreshStats` le recalcule en entier.
- **Pendant un recalcul.** L'écran affiche « Calcul des totaux en cours… » à la place des cartes.
- **« Décrypter avec Claude »** (`explainStats`). HQ envoie le résumé des cartes ; Claude rend au plus 3 constats, chacun avec son chiffre, sa confiance et une action. Avant l'envoi, HQ analyse le journal des combats qui ne l'ont pas encore été (`analyzeReports`) ; une barre montre l'avancement et « Arrêter » annule.
- **« Poser une question à Claude »** (`askStatsQuestion`). Trois questions sont suggérées d'après les cartes. Un fil compte 10 questions au plus. La réponse sépare le verdict, les faits chiffrés, les limites et les suites possibles. Changer un filtre propose de commencer un nouveau fil.

## IA du poireau et tickets

- **Page « Profil et répliques de l'IA »** (`leekAiSettings`). HQ lit dans le dépôt d'IA le fichier du poireau (`src/Main/<Poireau>_Book.ts`), les niveaux nommés (`WeightLevels.ts`) et les répliques (`Speeches.ts`).
- **Profil.** Chaque poids se règle par un menu de niveaux nommés. Les poids sont affichés par leur nom lisible (Attaque, Mise à mort…).
- **Répliques.** On ajoute, modifie ou supprime une ligne du récit du poireau et des tableaux communs. « Texte thématique… » fait écrire de 1 à 30 lignes par Claude sur un thème (`themedSpeech`) ; le dernier texte est gardé en brouillon.
- **« Demander ce changement »** (`requestAiChange`). HQ ouvre un ticket dans le dépôt d'IA, 20 par jour au plus. Le ticket porte un bloc que le dépôt d'IA sait appliquer seul : son workflow « Ticket automatique » applique le changement, le teste, le déploie et ferme le ticket.
- **Garde.** Un texte écrit par Claude ou par un tiers ne peut jamais contenir ce bloc : le dépôt d'IA l'appliquerait sans relecture (`issueText.ts`). Les mentions et les liens vers d'autres dépôts sont neutralisés.
- **Suivi des tickets** (`syncTickets`). La liste montre l'état de chaque ticket et, pour un ticket qui ne s'applique pas seul, la proposition de traitement écrite dans le dépôt.
- **Page d'un ticket** (`decideTicket`). « Valider le traitement » pose l'étiquette `traitement-valide`. « Refuser » ferme le ticket avec la raison.

## Déploiement des IA

L'onglet Déploiement envoie les IA du dépôt vers Leek Wars. Les choix sont expliqués dans l'ADR-003.

- **Deux modes par éleveur** (`setDeployMode`). En mode `workflow`, HQ lance le workflow de déploiement du dépôt d'IA et suit son exécution (`deployAIs`, `deployStatus`). En mode `hq`, HQ écrit lui-même les IA sur Leek Wars.
- **Quel commit.** HQ déploie le dernier commit de la branche par défaut, à condition que ses contrôles GitHub soient verts. Un commit qui ne change que des données ou de la doc reprend les contrôles de son plus proche ancêtre testé.
- **Aperçu sans écriture** (`previewDeploy`). Pour chaque compte, l'aperçu liste les IA et les dossiers à créer, à mettre à jour, inchangés, ou présents seulement sur le site. Le plafond est de 10 aperçus par jour.
- **Déployer avec HQ** (`startDeploy`). Après l'aperçu et une confirmation, HQ traite les comptes un par un (`deployAccount`) : il crée les dossiers et les IA absents, réécrit les IA dont le code diffère, puis écrit `DEPLOYED.ts` avec le numéro de version. L'écran suit l'avancement compte par compte. Le plafond est de 10 déploiements par jour et de 10 comptes.
- **Bibliothèques compilées.** Les dossiers listés par `scripts/deploy/compilation.json` du dépôt d'IA partent compilés en JavaScript.
- **Pas de combat pendant l'écriture.** Tant qu'un compte est en cours d'écriture, HQ refuse d'y lancer un combat.
- **Numéro de version** (`deployCounters`). Un code déjà publié garde son numéro ; un code nouveau prend le numéro suivant. Un nouvel éleveur commence à 1.
- **Corbeille.** Une case, décochée par défaut, propose de supprimer les IA présentes sur le site et absentes du dépôt. Une seconde confirmation liste les chemins. HQ ne supprime que les chemins que l'éleveur a vus.
- **Jamais supprimés** (`functions/src/deployTrash.ts`). `DEPLOYED.ts`, l'archive `_oldLeekScript/`, une IA jouée par un poireau, et toute IA qu'une IA de poireau inclut ou importe. Dans le doute, HQ garde.
- **Versions publiées et retour arrière** (`listVersions`). L'écran liste les versions publiées, quelle que soit leur origine. Le retour arrière vers une version passe par le mode `hq`.
- **Contrôle de conformité** (`checkOnline`). Pour chaque compte, HQ vérifie que le `DEPLOYED.ts` du site annonce bien la version qu'il croit en ligne.
- **Tickets automatiques** (`ticketDeploy`). Quand l'administrateur est en mode `hq`, le workflow « Ticket automatique » du dépôt d'IA demande à HQ de déployer le commit qu'il vient de pousser.

## Moteur et sensibilité

HQ fait jouer des combats simulés par le moteur officiel de Leek Wars, sur un job Cloud Run (`kassleek-moteur`, dossier `moteur/`, ADR-005). Ces combats ne passent pas par le site et ne comptent nulle part.

- **Tournoi d'archétypes** (vue Sensibilité, `tournoi_moteur.dart`, `runEngineProbe`). Chaque candidat est un couple build et profil. Il joue contre chaque adversaire sur les mêmes graines, pour que les résultats soient comparables.
- **Réglages.** L'onglet « Réglages et lancement » règle les builds, les profils (les neuf poids, par niveaux nommés), les adversaires et les graines. Il affiche l'estimation du coût et demande une confirmation. Le menu « Réglages prêts » propose des tournois tout faits.
- **Plafonds.** 1 000 combats par tournoi et 1 200 par jour.
- **Résultats.** L'onglet « Résultats » classe les candidats, puis détaille par build, par profil, et contre chaque adversaire : score, marge de PV, nombre de tours.
- **Cumul.** Les tournois de mêmes réglages peuvent être additionnés, par version de l'IA ou toutes versions réunies (`tournoi_cumul.dart`).
- **Conservation.** Les graines, le déroulé et les journaux de chaque combat sont archivés sans expiration.

## Tournois

La vue Tournois a deux parties : « Tournoi d'IA » et « Tournois du jeu ».

- **Tournoi d'IA, semaine** (`tournoi_ia_semaine.dart`). Une semaine à la fois, choisie par des flèches. En tête, le classement général de chaque compte (rang, points, manches jouées sur 6). Puis une carte par manche, dans l'ordre de la semaine : par compte, le rang final (ou le rang après les nuits jouées), le score de la manche et le nombre de combats sur les 4 nuits, l'IA inscrite, et la comparaison avec la même manche de la semaine précédente (mieux, pareil ou moins bien, selon la marge d'erreur ; pas de verdict en Équipe et en Guerre). Le Battle royale rappelle qu'au hasard on gagne 1 combat sur 10 ; l'Équipe et la Guerre, que les coéquipiers sont d'autres éleveurs.
- **Score d'une manche.** Chaque nuit a ses propres combats : le score de la manche est la moyenne des scores de Leek Wars des 4 nuits, pondérée par leurs combats (`tournoi_ia_calcul.dart`). En Battle royale, ce score ne se déduit pas des victoires.
- **Évolution** (`tournoi_ia_evolution.dart`, section repliable). Pour le mode choisi, un trait par compte : le score de chaque manche, semaine après semaine.
- **Page d'une manche** (`tournoi_ia_manche.dart`). Rang et score nuit par nuit, puis nos combats de la manche, défaites d'abord, filtrables par résultat, compte et nuit ; un appui ouvre le lecteur. Le bouton « Ranger le détail des défaites » range le détail et le journal de 40 combats par appel (`syncAiTournament` avec la manche).
- **Relevé automatique** (`tournamentHourly`, chaque heure). Pour chaque membre : les classements de toutes les semaines (`syncAiTournamentResults`, `ai-tournament/results`), puis la liste de nos combats de la semaine jouée (`syncAiTournament` sans détail, une requête par nuit). Aucun des deux ne touche au quota de lecture des combats. « Relever maintenant » fait la même chose à la demande.
- **Quota de lecture.** Leek Wars limite la lecture du détail des combats (environ 1 000, quota partagé avec la synchro). HQ lit donc 40 détails au plus par appel, les défaites d'abord, ne relit jamais un combat rangé, et s'arrête 50 minutes au premier refus.
- **Tournois du jeu** (`tournois_jeu.dart`). Les tournois quotidiens de chaque poireau, de chaque éleveur et de chaque composition d'équipe, sur les 30 derniers jours (ou tout l'historique) : une ligne par poireau, éleveur ou composition, avec le nombre de tournois, le meilleur stade et une pastille par tournoi (stade atteint, date). Leek Wars ne rend que les 6 ou 7 derniers : la synchro les range au fil de l'eau pour garder l'historique. Un appui sur une pastille montre les combats du tournoi, un par tour joué, avec l'adversaire et le résultat, et un appui sur un combat l'ouvre dans le lecteur (`classicTournamentFights`, qui lit le tournoi sur Leek Wars une fois et garde ses combats dans HQ dès que le tournoi est fini).

## Archive et export

- **Archivage** (`archiveFights`, toutes les 2 heures). Pour les comptes de l'administrateur, HQ lit l'historique de Leek Wars et range le détail et le journal de l'IA des combats qui lui manquent, 30 par compte et par passage.
- **Ce qui est rangé.** Le détail compressé de chaque combat (`fightRaw`), le journal vu par chaque fermier, et les publications. Aucun client n'y accède directement. Le rapport complet d'un combat est rangé à part (`fightReports`) ; le combat n'en garde qu'un résumé.
- **Export** (`exportFights`, `GET /api/export`). Le dépôt d'IA lit les combats par cette adresse, protégée par un jeton.

| Paramètre | Ce qu'il rend |
|---|---|
| `?list=1` (avec `since`, `version`, `after`) | La liste des combats. `tests=0` écarte les combats de test, `tests=only` ne garde qu'eux. |
| `?fights=<ids>` | Le détail et le journal de 5 combats au plus. |
| `?publications=1` | Les versions publiées. |
| `?inventory=1` | Le stock, les habs et les équipements nommés de chaque compte, et le capital libre de chaque poireau à la dernière synchro. |
| `?tournois=1` | Nos combats du tournoi d'IA. |
| `?classements=1` | Les classements des tournois. |
| `?probes=1`, `?probe=<id>&combat=<clé>` | Les tournois du moteur, et un combat archivé. |

## Appels à Claude

- **Rien sans clic.** Chaque appel est précédé d'une confirmation qui rappelle qu'il est facturé et montre le compteur du jour. Sans clé, le bouton mène à la saisie de la clé.
- **Clé.** Elle est vérifiée, chiffrée côté serveur et jamais renvoyée. L'app n'en garde que les 4 derniers caractères.
- **Plafond.** 100 appels par jour et par éleveur, tous écrans confondus. Certains usages ont en plus leur propre plafond, indiqué dans leur section.
- **Coût suivi par poste** (`COST_ITEMS`, `claude.ts`). Chaque réponse est rangée avec les jetons consommés et se relit sans nouvel appel.
- **Faits et hypothèses.** Les consignes demandent à Claude de séparer ce qui est mesuré de ce qui est supposé, et de ne rien conclure sur un groupe de moins de 20 combats.

## Apparence et mises à jour

- **Habillage.** L'app reprend le look de Leek Wars (`lib/core/theme.dart`), en thème clair ou sombre selon le système.
- **Navigation.** Une barre en bas sur téléphone, un rail à gauche à partir de 840 px de large (`lib/accueil.dart`).
- **Images.** Les images officielles sont chargées depuis leekwars.com, sans copie. Sur le web, elles passent par un relais (`lwImage`) parce que Leek Wars n'autorise pas leur lecture directe par une autre page.
- **États communs** (`lib/core/etats.dart`). Chargement, vide, erreur avec « Réessayer ».
- **Lecteur de combat.** Le lecteur officiel est un programme séparé, servi par un second site (ADR-004). Il ne montre pas les journaux de l'IA : la page « Analyse du combat » les lit.
- **Mises à jour** (ADR-002). Sur le web, un bandeau « Recharger » apparaît quand une nouvelle version est en ligne. Sur Android, l'app propose la mise à jour au lancement.
- **Deux adresses.** La même app est publiée sur `kassleek.web.app` et sur `leekwars-ais-prod.web.app`.

## Statut des jalons

| # | Jalon | Statut |
|---|---|---|
| J1 | Socle et lecture des équipes | validé le 2026-12-03 |
| J2 | Inventaire et équipement | validé le 2026-12-03 |
| J3 | Redéploiement des IA par le workflow | validé le 2026-12-03 |
| J4 | Combats et résultats | validé le 2026-12-03 |
| J5 | Statistiques | validé le 2026-12-03 |
| J6 | Décryptage par Claude | livré, à valider |
| J7 | Recommandations et tickets | livré, à valider |
| J8 | Indicateurs de combat | livré, à valider |
| J9 | Recommandations sur un poireau et fil de questions | livré, à valider |
| J10 | Achat dans l'app | livré, à valider |
| J11 | Profil et répliques de l'IA | livré, à valider |
| J12 | Revue des combats par Claude | livré, à valider |
| J13 | Combats de test | séries contre les robots livrées ; poireaux de test à étudier (`docs/etude-combats-test.md`) |
| M1 | Un combat du moteur sur Google Cloud | livré, joué sur Cloud Run |
| M2 | Contrôle avant la campagne de sensibilité | livré, joué |
| M3 | Comparaison des builds | remplacé par le tournoi (M4) |
| M4 | Tournoi d'archétypes | livré |

Déploiement par HQ (ADR-003) : l'aperçu, le déploiement, la corbeille, le retour arrière et le choix de l'IA jouée sont dans le code.

Reste à faire ou à valider :

- Valider sur téléphone la nouvelle vue Tournois (semaine, manche, tournois du jeu) et le premier relevé horaire.
- Revoir dans le lecteur un combat archivé du moteur.
- Refaire dans HQ l'outil de gestion des équipements nommés.
