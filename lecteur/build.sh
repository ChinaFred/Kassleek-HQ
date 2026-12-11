#!/usr/bin/env bash
# Construit le lecteur de combat de Kass'leek HQ (programme séparé sous GPL v3, jamais importé par l'app) : clone le
# client officiel au commit épinglé dans .work/, y pose les fichiers de overlay/, construit, récupère le catalogue du jeu,
# et sort lecteur/dist-lecteur/. Lancé par le workflow « Déploiement Firebase » dans un job sans secret.
set -euo pipefail
UPSTREAM=https://github.com/leek-wars/leek-wars
COMMIT=1364cd25c7ea4f913601b4c78dd64cb4003b2ff4
ROOT="$(cd "$(dirname "$0")" && pwd)"
WORK="$ROOT/.work"
rm -rf "$WORK" "$ROOT/dist-lecteur"
mkdir -p "$WORK"
git -C "$WORK" init -q
git -C "$WORK" remote add origin "$UPSTREAM"
git -C "$WORK" fetch -q --depth 1 origin "$COMMIT"
git -C "$WORK" checkout -q FETCH_HEAD
cp -R "$ROOT/overlay/." "$WORK/"
cd "$WORK"
npm ci --ignore-scripts --no-audit --no-fund
# Le build du client dépasse le tas par défaut de Node sur un runner GitHub (manque de mémoire constaté le 11 décembre 2026).
NODE_OPTIONS="--max-old-space-size=6144" npx vite build --config vite.lecteur.config.ts
curl -fsS --max-time 60 https://leekwars.com/api/data/get-all -o dist-lecteur/gamedata.json
node -e 'const d=JSON.parse(require("fs").readFileSync("dist-lecteur/gamedata.json","utf8")); const g=d.data||d; if(!g.chips||!g.weapons) process.exit(1)'
# Polices du client officiel (licences libres, fournies dans son dépôt), demandées en /fonts/… par la feuille de style.
# Images et sons ne sont pas copiés : servis par le relais de HQ (/image/…, /sound/…).
cp -R public/fonts dist-lecteur/fonts
cp "$ROOT/LICENSE" dist-lecteur/LICENSE.txt
mv dist-lecteur "$ROOT/dist-lecteur"
echo "Lecteur construit dans dist-lecteur/ (client officiel $COMMIT)."
