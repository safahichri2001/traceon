#!/usr/bin/env bash
# Brute force CONTRÔLÉ du formulaire de connexion (Phases 4 et 5).
# Objectif : produire une rafale d'échecs de connexion (HTTP 401) visible dans Loki,
# et déclencher l'alerte « rafale d'échecs de connexion ».
#
# Sécurité : la cible est codée en dur sur le conteneur local (127.0.0.1:8080).
# Les mots de passe essayés sont faux par construction (« essai-N ») : aucun compte n'est forcé.
#
# Usage : load-tests/bruteforce.sh [nombre_essais] [pause_en_secondes]     (défaut : 40 essais, 0,5 s)
set -eu
# Sous Git Bash, MSYS_NO_PATHCONV=1 (hérité d'un script appelant) casse « curl -o /dev/null » (code 23)
# et arrêterait le script après le premier essai : on le retire ici.
unset MSYS_NO_PATHCONV
N="${1:-40}"
PAUSE="${2:-0.5}"
WEB="http://127.0.0.1:8080"     # ne jamais changer : uniquement notre conteneur local
USER_TARGET="alice@traceon.local"
JAR=$(mktemp); trap 'rm -f "$JAR"' EXIT

echo "Brute force contrôlé : $N essais sur $WEB (compte $USER_TARGET), pause $PAUSE s"
codes=""
for i in $(seq 1 "$N"); do
  token=$(curl -s -c "$JAR" -b "$JAR" "$WEB/?_task=login" | grep -o 'name="_token" value="[^"]*"' | head -n1 | sed 's/.*value="//; s/"$//')
  code=$(curl -s -o /dev/null -w '%{http_code}' -b "$JAR" -c "$JAR" \
         --data-urlencode "_token=$token" -d "_task=login" -d "_action=login" \
         --data-urlencode "_user=$USER_TARGET" --data-urlencode "_pass=essai-$i" "$WEB/?_task=login")
  codes="$codes $code"
  sleep "$PAUSE"
done
echo "Codes HTTP reçus :"
echo "$codes" | tr ' ' '\n' | grep . | sort | uniq -c
