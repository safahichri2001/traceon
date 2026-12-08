#!/usr/bin/env bash
# Remet les notes du plugin traceon_demo dans un ÉTAT CONNU :
#   1. toutes les notes sont supprimées (y compris celles laissées par un scan ZAP) ;
#   2. quatre notes de test sont recréées : trois pour alice, une pour bob.
# Utilisé avant chaque scan ZAP (security/zap/zap_scan.sh), par scripts/verify_phase1.sh
# et par scripts/demo.sh : les résultats ne dépendent plus de ce qu'un scan précédent a laissé en base.
#
# Usage : scripts/reset_notes.sh        (la stack doit tourner : make up)

set -eu
cd "$(dirname "$0")/.."
if [ -f .env ]; then set -a; . ./.env; set +a; fi
: "${ALICE_PASSWORD:?ALICE_PASSWORD manquant (fichier .env)}"
: "${BOB_PASSWORD:?BOB_PASSWORD manquant (fichier .env)}"

COMPOSE="docker compose -f infra/docker-compose.yml --env-file .env"
WEB="http://127.0.0.1:8080"

# Roundcube crée le compte (table users) à la première connexion, et le plugin crée sa table
# à la première visite de la page Notes : on se connecte donc une fois avec chaque compte.
visit() {
  local jar token code
  jar=$(mktemp)
  token=$(curl -s -c "$jar" "$WEB/?_task=login" | grep -o 'name="_token" value="[^"]*"' | head -n1 | sed 's/.*value="//; s/"$//')
  code=$(curl -s -o /dev/null -w '%{http_code}' -b "$jar" -c "$jar" \
         --data-urlencode "_token=$token" -d "_task=login" -d "_action=login" \
         --data-urlencode "_user=$1" --data-urlencode "_pass=$2" "$WEB/?_task=login" || true)
  curl -s -o /dev/null -b "$jar" "$WEB/?_task=notes" || true
  rm -f "$jar"
  [ "$code" = "302" ] || { echo "reset_notes : connexion de $1 impossible (HTTP $code)" >&2; exit 1; }
}
visit "alice@traceon.local" "$ALICE_PASSWORD"
visit "bob@traceon.local"   "$BOB_PASSWORD"

# Vidage, puis notes de test. Les propriétaires sont retrouvés par leur identifiant de connexion.
$COMPOSE exec -T db psql -v ON_ERROR_STOP=1 -q -U roundcube -d roundcube <<'SQL'
TRUNCATE traceon_contact_notes RESTART IDENTITY;
INSERT INTO traceon_contact_notes (user_id, contact_email, note)
SELECT u.user_id, v.contact, v.note
FROM (VALUES
  ('alice@traceon.local', 'bob@traceon.local',   'Projet traceon : reunion lundi'),
  ('alice@traceon.local', 'bob@traceon.local',   'Devis traceon a rappeler'),
  ('alice@traceon.local', 'bob@traceon.local',   'Anniversaire de Bob'),
  ('bob@traceon.local',   'alice@traceon.local', 'Preparer la demo avec Alice')
) AS v(owner, contact, note)
JOIN users u ON u.username = v.owner;
SQL

echo "Notes réinitialisées : $($COMPOSE exec -T db psql -U roundcube -d roundcube -tAc \
  "SELECT string_agg(u.username || '=' || c, ', ') FROM (SELECT user_id, count(*) c FROM traceon_contact_notes GROUP BY user_id) n JOIN users u USING (user_id)" | tr -d '\r')"
