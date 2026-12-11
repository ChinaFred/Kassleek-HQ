# Moteur de combat Leek Wars pour Kass'leek HQ

Image Docker du générateur officiel de combats [leek-wars/leek-wars-generator](https://github.com/leek-wars/leek-wars-generator)
(Copyright (c) 2012-2026 Dawyde & Pilow, licence MIT), plus le lanceur de la sonde du moteur. Elle tourne dans le job
Cloud Run `kassleek-moteur`, lancé par la Function `runEngineProbe`. Décision : `docs/decisions/ADR-005-moteur-cloud-run.md`.

Ce dossier est un **programme séparé** de l'app : rien sous `lib/` ni `functions/` ne l'importe. Le générateur n'est pas
copié : le `Dockerfile` le clone au commit épinglé.

## Contenu

- `Dockerfile` : clone le générateur (commit et sous-module `leekscript` épinglés), construit `generator.jar`, compile le
  lanceur ; image finale sans secret, utilisateur sans droits.
- `lanceur/src/com/kassleek/moteur/Sonde.java` : une tâche = une JVM. Lit l'entrée `moteur-sonde/1` (`ENTREE`, adresse
  signée), écrit les sources des IA, les transpile toutes avant le premier combat (mesure à froid, cache du générateur),
  joue les combats de sa tâche (`CLOUD_RUN_TASK_INDEX`) et réécrit son résultat `moteur-sonde-resultat/1` après chaque combat.
- `entree.sh` : point d'entrée du conteneur (heure de début, mémoire de la JVM).

Formats : `functions/src/engineProbe.ts` (`probeInput`, `checkTaskResult`) ; exemples dans `functions/test/fixtures/moteur-*.json`.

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
