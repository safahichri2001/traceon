#!/usr/bin/env bash
# Scan DAST authentifié (OWASP ZAP) de la page Notes du plugin traceon_demo.
#
# Usage : security/zap/zap_scan.sh active      (scan actif : main et branches vuln/*)
#         security/zap/zap_scan.sh baseline    (exploration + analyse passive : autres PR)
# Prérequis : la stack tourne (make up) et .env contient ALICE_PASSWORD.
#
# Étapes :
#   1. connexion à Roundcube en tant qu'alice (comme verify_phase1.sh) -> cookies de session ;
#   2. notes remises dans un état connu (scripts/reset_notes.sh) ;
#   3. ZAP, dans un conteneur sur le réseau app-net, avec les cookies dans ZAP_AUTH_HEADER_VALUE ;
#   4. mesures côté serveur (logs Nginx et Roundcube) et résumé des alertes.
# Rapports : reports/zap/zap-<mode>.json et .html (dossier ignoré par git).

# (pas de « pipefail » : « curl | grep | head » ferait échouer curl quand head ferme le tube)
set -eu
cd "$(dirname "$0")/../.."

MODE="${1:-baseline}"
case "$MODE" in active|baseline) ;; *) echo "Usage : $0 active|baseline"; exit 2 ;; esac

if [ -f .env ]; then set -a; . ./.env; set +a; fi
: "${ALICE_PASSWORD:?ALICE_PASSWORD manquant (fichier .env)}"

ZAP_IMAGE="zaproxy/zap-stable:2.17.1"
P="${COMPOSE_PROJECT_NAME:-traceon}"
COMPOSE="docker compose -f infra/docker-compose.yml --env-file .env"
WEB="http://127.0.0.1:8080"
OUT="reports/zap"
HOST_PWD="$(pwd -W 2>/dev/null || pwd)"   # chemin au format attendu par Docker (Windows ou Linux)
mkdir -p "$OUT"
JAR=$(mktemp)
trap 'rm -f "$JAR"' EXIT

sql() { $COMPOSE exec -T db psql -U roundcube -d roundcube -tAc "$1" | tr -d '\r '; }

# --- 1. Connexion d'alice -------------------------------------------------------
token=$(curl -s -c "$JAR" "$WEB/?_task=login" | grep -o 'name="_token" value="[^"]*"' | head -n1 | sed 's/.*value="//; s/"$//')
code=$(curl -s -o /dev/null -w '%{http_code}' -b "$JAR" -c "$JAR" \
       --data-urlencode "_token=$token" -d "_task=login" -d "_action=login" \
       --data-urlencode "_user=alice@traceon.local" --data-urlencode "_pass=$ALICE_PASSWORD" "$WEB/?_task=login")
[ "$code" = "302" ] || { echo "Connexion d'alice impossible (HTTP $code)"; exit 1; }

# Cookies Roundcube (roundcube_sessid, roundcube_sessauth...) au format d'un en-tête Cookie
COOKIE=$(awk '$6 ~ /^roundcube_/ { printf "%s%s=%s", sep, $6, $7; sep="; " }' "$JAR")
echo "[1] alice connectée ; cookies transmis à ZAP : $(echo "$COOKIE" | grep -o 'roundcube_[a-z]*' | tr '\n' ' ')"

# --- 2. État connu des notes ---------------------------------------------------------
# Toutes les notes (dont celles d'un scan précédent) sont remplacées par les 4 notes de test :
# les réponses à la recherche « traceon » sont donc toujours les mêmes au début du scan.
bash scripts/reset_notes.sh
rtok=$(curl -s -b "$JAR" -c "$JAR" "$WEB/?_task=notes" | grep -o '"request_token":"[^"]*"' | head -n1 | sed 's/.*:"//; s/"$//')
ALICE_ID=$(sql "SELECT user_id FROM users WHERE username = 'alice@traceon.local'")
NOTES_BEFORE=$(sql "SELECT count(*) FROM traceon_contact_notes WHERE user_id = $ALICE_ID")
echo "[2] notes d'alice avant le scan : $NOTES_BEFORE"

# --- 3. Scan ZAP ------------------------------------------------------------------
echo "[3] scan $MODE en cours ($ZAP_IMAGE)..."
START=$(date -u +%Y-%m-%dT%H:%M:%SZ)
T0=$(date +%s)
# MSYS_NO_PATHCONV=1 : sous Git Bash (Windows), ne pas convertir les chemins /zap/... en chemins Windows.
# (Limité à cette commande : appliqué à curl.exe, il casserait « -o /dev/null ».)
MSYS_NO_PATHCONV=1 docker run --rm --network "${P}_app-net" \
  -e ZAP_AUTH_HEADER=Cookie \
  -e ZAP_AUTH_HEADER_VALUE="$COOKIE" \
  -e ZAP_AUTH_HEADER_SITE=nginx \
  -e TRACEON_TOKEN="$rtok" \
  -v "$HOST_PWD/security/zap:/zap/plans:ro" \
  -v "$HOST_PWD/$OUT:/zap/wrk:rw" \
  "$ZAP_IMAGE" zap.sh -cmd -silent -autorun "/zap/plans/plan-$MODE.yaml" > "$OUT/zap-$MODE.log" 2>&1 \
  || { echo "ZAP a échoué : voir $OUT/zap-$MODE.log"; tail -20 "$OUT/zap-$MODE.log"; exit 1; }
T1=$(date +%s)

# --- 4. Mesures côté serveur et résumé ---------------------------------------------
NGINX_LOG=$($COMPOSE logs --no-log-prefix --since "$START" nginx 2>/dev/null | grep -E '"(GET|POST|HEAD|PUT|DELETE|OPTIONS|PATCH) ' || true)
RC_LOG=$($COMPOSE logs --no-log-prefix --since "$START" roundcube 2>/dev/null || true)
NOTES_AFTER=$(sql "SELECT count(*) FROM traceon_contact_notes WHERE user_id = $ALICE_ID")

count() { printf '%s\n' "$1" | grep -c "$2" || true; }

echo
echo "================ Résumé du scan $MODE ================"
echo "Durée réelle du scan ZAP        : $(( (T1 - T0) / 60 )) min $(( (T1 - T0) % 60 )) s"
echo "Requêtes reçues par Nginx       : $(printf '%s\n' "$NGINX_LOG" | grep -c . || true)"
echo "  dont vers la page Notes       : $(count "$NGINX_LOG" '_task=notes')"
echo "  dont vers la page de connexion: $(count "$NGINX_LOG" '_task=login')"
echo "Enregistrements (POST save) par code HTTP :"
printf '%s\n' "$NGINX_LOG" | grep '"POST /?_task=notes&_action=save' | awk '{print "  HTTP " $9}' | sort | uniq -c || true
echo "Rejets CSRF (log Roundcube)     : $(count "$RC_LOG" 'Request security check failed')"
echo "Notes d'alice créées par ZAP    : $(( NOTES_AFTER - NOTES_BEFORE ))"
echo
PYTHONIOENCODING=utf-8 python3 security/zap/summary.py "$OUT/zap-$MODE.json" 2>/dev/null || PYTHONIOENCODING=utf-8 python security/zap/summary.py "$OUT/zap-$MODE.json"
echo "Rapports : $OUT/zap-$MODE.json, $OUT/zap-$MODE.html"
