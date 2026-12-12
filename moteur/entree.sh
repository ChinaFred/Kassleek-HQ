#!/bin/sh
# Point d'entrée d'une tâche du job Cloud Run « kassleek-moteur » (sonde du moteur, ADR-005). Aucun secret : l'entrée et la
# sortie passent par des adresses signées propres à la sonde, lues dans l'environnement (ENTREE) et dans l'entrée.
# Essai local, hors Docker : MOTEUR_APP=<dossier de generator.jar, data/ et lanceur.jar> ENTREE=file:///…/entree.json moteur/entree.sh
set -eu
DEBUT_TACHE_MS=$(date +%s%3N)
export DEBUT_TACHE_MS
if [ -z "${ENTREE:-}" ]; then
	echo "Variable ENTREE absente : adresse de l'entrée de la sonde." >&2
	exit 1
fi
APP=${MOTEUR_APP:-/app}
MOTEUR_TRAVAIL=${MOTEUR_TRAVAIL:-$(mktemp -d)}
export MOTEUR_TRAVAIL
# Horloge du moteur relâchée (correctif generateur-horloge.patch, ADR-005) : sur le site, seul le budget d'opérations borne un
# tour ; ici, une machine plus lente ou chargée ne doit couper aucun tour. Production : 5 s par tour, 15 s d'attente ou de
# calcul natif inexpliqué par combat, 5 s par fichier transpilé. Garde-fou gardé contre une IA qui bloque sans compter
# d'opérations : 60 s par tour (IA neutralisée au 3e dépassement), plus le délai de la tâche.
POLYGLOT_TURN_WALL_CLOCK_MS=${POLYGLOT_TURN_WALL_CLOCK_MS:-60000}
POLYGLOT_TIME_FIGHT_BUDGET_MS=${POLYGLOT_TIME_FIGHT_BUDGET_MS:-3600000}
POLYGLOT_TS_TRANSPILE_TIMEOUT_MS=${POLYGLOT_TS_TRANSPILE_TIMEOUT_MS:-60000}
export POLYGLOT_TURN_WALL_CLOCK_MS POLYGLOT_TIME_FIGHT_BUDGET_MS POLYGLOT_TS_TRANSPILE_TIMEOUT_MS
# Valeur illisible ou hors bornes (100 ms à 1 h) : arrêt franc, plutôt qu'un garde-fou désactivé ou un moteur qui plante.
for v in "$POLYGLOT_TURN_WALL_CLOCK_MS" "$POLYGLOT_TIME_FIGHT_BUDGET_MS" "$POLYGLOT_TS_TRANSPILE_TIMEOUT_MS"; do
	case $v in
		'' | *[!0-9]* | 0* | ????????*) echo "Échéance du moteur illisible ou hors bornes : $v" >&2; exit 1 ;;
	esac
	if [ "$v" -lt 100 ] || [ "$v" -gt 3600000 ]; then
		echo "Échéance du moteur hors bornes (100 à 3600000 ms) : $v" >&2
		exit 1
	fi
done
# Le générateur lit data/ (armes, puces, composants) à côté de generator.jar ou dans le dossier courant.
cd "$APP"
# 75 % de la mémoire du conteneur pour le tas Java : le reste va à l'isolat GraalJS (mémoire native) et au système.
exec java --enable-native-access=ALL-UNNAMED -XX:MaxRAMPercentage=75 \
	-cp "$APP/generator.jar:$APP/lanceur.jar" com.kassleek.moteur.Sonde
