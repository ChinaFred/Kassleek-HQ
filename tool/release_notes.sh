#!/usr/bin/env bash
# Notes de version de HQ, intégrées à l'app au build (APP_RELEASE_NOTES) : les 5 derniers commits feat/fix de main,
# chacun avec son numéro de build (nombre de commits jusqu'à lui), sa date et sa ligne « Version: », coupée à deux
# phrases. Sortie : JSON [{build, date, text}] sur la sortie standard. Usage : tool/release_notes.sh [nombre].
set -euo pipefail
n="${1:-5}"
git log --no-merges --format='%H' -n 300 | while read -r h; do
  subject=$(git log -1 --format=%s "$h")
  [[ "$subject" =~ ^(feat|fix)(\(|:) ]] || continue
  text=$(git log -1 --format=%B "$h" | sed -nE 's/^Version: *//p' | head -1)
  [ -n "$text" ] || text=$(sed -E 's/^[a-z]+(\([^)]*\))?: *//' <<<"$subject")
  # Deux phrases au plus, 280 caractères au plus.
  text=$(perl -CS -0pe 's/^((?:.*?[.!?](?:\s|$)){1,2}).*/$1/s; s/\s+$//' <<<"$text" | cut -c1-280)
  jq -nc --argjson b "$(git rev-list --count "$h")" --arg d "$(git log -1 --format=%cs "$h")" --arg t "$text" \
    '{build: $b, date: $d, text: $t}'
done | head -n 20 | jq -sc --argjson n "$n" 'sort_by(-.build) | .[:$n]
  | map(.text |= (.[0:1] | ascii_upcase) + .[1:])'
