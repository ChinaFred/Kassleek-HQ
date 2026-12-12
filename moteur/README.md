# Moteur de combat Leek Wars pour Kass'leek HQ

Image Docker du générateur officiel de combats [leek-wars/leek-wars-generator](https://github.com/leek-wars/leek-wars-generator)
(Copyright (c) 2012-2026 Dawyde & Pilow, licence MIT), plus le lanceur des combats. Elle tourne dans le job Cloud Run
`kassleek-moteur`, lancé par la Function `runEngineProbe` pour ses quatre modes : sonde, contrôle, comparaison des builds et
tournoi d'archétypes (écran Combats → Sensibilité). Décision : `docs/decisions/ADR-005-moteur-cloud-run.md`.

Ce dossier est un **programme séparé** de l'app : rien sous `lib/` ni `functions/` ne l'importe. Le générateur n'est pas
copié : le `Dockerfile` le clone au commit épinglé et lui applique un seul correctif, sur l'horloge (ci-dessous).

## Contenu

- `Dockerfile` : clone le générateur (commit et sous-module `leekscript` épinglés), applique `generateur-horloge.patch`
  (le build échoue s'il ne s'applique plus), construit `generator.jar`, compile le lanceur ; image finale sans secret,
  utilisateur sans droits.
- `generateur-horloge.patch` : écart assumé avec la production, limité à l'horloge. Les échéances de temps réel du moteur
  (chien de garde du tour, budget d'attente et de calcul natif du combat, transpilation) se lisent dans l'environnement,
  défauts de production ; les coupures dues au temps sont comptées à part. Sur le site, seul le budget d'opérations borne
  un tour : une machine plus lente ne doit pas couper un tour que le site aurait joué.
- `lanceur/src/com/kassleek/moteur/Sonde.java` : une tâche = une JVM. Lit l'entrée `moteur-sonde/1` (`ENTREE`, adresse
  signée), écrit les sources des IA, les transpile toutes avant le premier combat (mesure à froid, cache du générateur),
  joue les combats de sa tâche (`CLOUD_RUN_TASK_INDEX`) et réécrit son résultat `moteur-sonde-resultat/1` après chaque combat :
  coupures au budget d'opérations et à l'horloge séparées, erreurs hors coupures, tour d'IA le plus long, PV finaux de chaque
  camp. 240 tâches au plus par exécution ; une tâche ne lance plus de combat qui ne tiendrait pas dans son budget de durée
  (`nonJoues`). Si l'entrée porte des adresses `archives`, elle écrit aussi une archive par tâche (une ligne JSON par combat :
  déroulé et journaux des IA, gzip, 20 Mo au plus).
- `entree.sh` : point d'entrée du conteneur (heure de début, horloge relâchée : 60 s par tour, mémoire de la JVM).

Formats : `functions/src/engineProbe.ts` (`probeInput`, `checkTaskResult`), plan d'un tournoi : `functions/src/tournament.ts` ; exemples dans `functions/test/fixtures/moteur-*.json`.

## Essai local

Image :

```
docker build --platform linux/amd64 -t kassleek-moteur moteur/
docker run --rm -v "$PWD/functions/test/fixtures:/f:ro" -v /chemin/sortie:/out -e ENTREE=file:///f/moteur-entree.json \
  -e SORTIE=file:///out/resultat-0.json -e CLOUD_RUN_TASK_INDEX=0 kassleek-moteur
```

Hors Docker (JDK 25, `generator.jar`, `data/` et `lanceur.jar` dans un même dossier) :

```
MOTEUR_APP=<dossier> ENTREE=file:///…/moteur-entree.json SORTIE=file:///…/resultat-0.json moteur/entree.sh
```

`SORTIE` sert aux essais seulement : sur Cloud Run, l'adresse de sortie vient de l'entrée.
