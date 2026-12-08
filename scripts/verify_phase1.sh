#!/usr/bin/env bash
# Vérification de la Phase 1 : le Webmail (Roundcube, PostgreSQL, GreenMail, Nginx).
# Usage : make up   puis   make verify PHASE=1
# Le script affiche OK ou ÉCHEC pour chaque point. Il peut être relancé à tout moment.

set -u
cd "$(dirname "$0")/.." || exit 1

# Git Bash (Windows) convertit les chemins /var/... en C:/Program Files/Git/var/...
# avant de les passer à docker. On désactive cette conversion (sans effet sous Linux).
export MSYS_NO_PATHCONV=1

PASS=0
FAIL=0
ok() { printf "  [OK]     %s\n" "$1"; PASS=$((PASS + 1)); }
ko() { printf "  [ÉCHEC]  %s\n" "$1"; FAIL=$((FAIL + 1)); }
check() {
  local label="$1"; shift
  if "$@" >/dev/null 2>&1; then ok "$label"; else ko "$label"; fi
}

# Mots de passe lus dans .env (jamais affichés)
[ -f .env ] || { echo "Fichier .env absent : cp .env.example .env"; exit 1; }
set -a; . ./.env; set +a

COMPOSE="docker compose -f infra/docker-compose.yml --env-file .env"
P="${COMPOSE_PROJECT_NAME}"
WEB="http://127.0.0.1:8080"
ALICE="alice@traceon.local"
BOB="bob@traceon.local"

# Exécuter une commande dans un conteneur du projet
in_rc()    { $COMPOSE exec -T roundcube "$@"; }   # sur app-net ET mail-net
in_nginx() { $COMPOSE exec -T nginx "$@"; }       # sur app-net seulement

# --- Conteneurs et réseaux ---------------------------------------------------

service_running() { $COMPOSE ps --status running --services | grep -qx "$1"; }
networks_of()     { docker inspect -f '{{range $k,$v := .NetworkSettings.Networks}}{{$k}} {{end}}' "$P-$1-1" | xargs; }

greenmail_only_mail_net() { [ "$(networks_of greenmail)" = "${P}_mail-net" ]; }
mail_net_internal()       { [ "$(docker network inspect -f '{{.Internal}}' "${P}_mail-net")" = "true" ]; }
greenmail_no_port()       { [ -z "$(docker port "$P-greenmail-1")" ]; }

# Les ports publiés doivent écouter sur 127.0.0.1 uniquement (rien d'exposé au réseau)
only_localhost() {
  local bad
  bad=$(docker ps --filter "label=com.docker.compose.project=$P" --format '{{.Ports}}' \
        | tr ',' '\n' | grep -- '->' | grep -v '127.0.0.1:' || true)
  [ -z "$bad" ]
}

# --- Isolement de GreenMail --------------------------------------------------

# Depuis le PC : SMTP (3025) et IMAP (3143) ne doivent pas répondre
pc_port_closed() { ! curl -s --max-time 3 "telnet://127.0.0.1:$1" </dev/null >/dev/null 2>&1; }

# IP de GreenMail sur mail-net (pour tester aussi sans passer par le nom DNS)
GM_IP=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$P-greenmail-1" 2>/dev/null)

# Depuis Nginx (hors de mail-net) : ni le nom ni l'IP de GreenMail ne doivent répondre
nginx_cannot_reach() { ! in_nginx nc -w 3 "$1" "$2" </dev/null >/dev/null 2>&1; }
nginx_api_closed()   { ! in_nginx wget -q -T 3 -O /dev/null "http://$1:8080/api/user"; }

# Même depuis Roundcube (sur mail-net), l'API d'administration est fermée
rc_api_closed()      { ! in_rc curl -s --max-time 3 -o /dev/null "http://greenmail:8080/api/user"; }

# --- Comptes GreenMail (IMAP, testé depuis Roundcube) ------------------------

imap_login()   { in_rc curl -s --max-time 10 "imap://greenmail:3143/" -u "$1:$2" -o /dev/null; }
imap_refused() { ! imap_login "$1" "$2"; }

# --- Interface web (le chemin du brute force de la Phase 5) ------------------

JAR=$(mktemp)
trap 'rm -f "$JAR"' EXIT

# Connexion par le formulaire ; affiche le code HTTP : 302 = connectée, 401 = refusé
web_login_code() {
  local token
  rm -f "$JAR"
  token=$(curl -s --max-time 10 -c "$JAR" "$WEB/?_task=login" \
          | grep -o 'name="_token" value="[^"]*"' | head -n1 | sed 's/.*value="//; s/"$//')
  curl -s --max-time 15 -o /dev/null -w '%{http_code}' -b "$JAR" -c "$JAR" \
       --data-urlencode "_token=$token" -d "_task=login" -d "_action=login" \
       --data-urlencode "_user=$1" --data-urlencode "_pass=$2" "$WEB/?_task=login"
}
web_login_ok()      { [ "$(web_login_code "$1" "$2")" = "302" ]; }
web_login_refused() { [ "$(web_login_code "$1" "$2")" = "401" ]; }

# Alice écrit à Bob depuis le webmail : connexion, page de rédaction, envoi.
SUBJECT="traceon-verify-$(date +%s)"
web_send_mail() {
  local page cid rtok from
  web_login_ok "$ALICE" "$ALICE_PASSWORD" || return 1
  page=$(curl -s -L --max-time 15 -b "$JAR" -c "$JAR" -w '\nURL=%{url_effective}' "$WEB/?_task=mail&_action=compose")
  cid=$(echo "$page" | grep -o 'URL=.*_id=[^&]*' | sed 's/.*_id=//')
  rtok=$(echo "$page" | grep -o '"request_token":"[^"]*"' | head -n1 | sed 's/.*:"//; s/"$//')
  from=$(echo "$page" | tr '\n' ' ' | grep -o '<select name="_from".\{0,400\}' \
         | grep -o 'option value="[0-9]*"' | head -n1 | grep -o '[0-9]*')
  curl -s --max-time 20 -b "$JAR" -c "$JAR" "$WEB/?_task=mail&_action=send" \
       --data-urlencode "_token=$rtok" -d "_task=mail" -d "_action=send" -d "_id=$cid" -d "_from=$from" \
       --data-urlencode "_to=$BOB" --data-urlencode "_subject=$SUBJECT" \
       --data-urlencode "_message=Mail de test Phase 1, envoyé par le webmail." \
       -d "_is_html=0" -d "_framed=1" -d "_draft=" -d "_store_target=" \
  | grep -q 'sent_successfully'
}
bob_has_mail() {
  sleep 1
  in_rc curl -s --max-time 10 "imap://greenmail:3143/INBOX" -u "$BOB:$BOB_PASSWORD" -X "SEARCH SUBJECT $SUBJECT" \
  | grep -Eq '^\* SEARCH [0-9]'
}

# SMTP authentifié avec l'identifiant de l'utilisatrice connectée (%u / %p),
# configuration Traceon bien chargée par Roundcube
smtp_auth_configured() {
  grep -q "smtp_user'\] = '%u'" app/config/traceon.inc.php &&
  grep -q "smtp_pass'\] = '%p'" app/config/traceon.inc.php &&
  in_rc grep -q "traceon.inc.php" /var/www/html/config/config.docker.inc.php
}
smtp_wrong_password_refused() {
  ! printf 'Subject: t\r\n\r\nx\r\n' \
    | in_rc curl -s --max-time 10 "smtp://greenmail:3025" -u "$ALICE:mauvais-mot-de-passe" \
            --mail-from "$ALICE" --mail-rcpt "$BOB" -T - >/dev/null 2>&1
}

roundcube_tables() { $COMPOSE exec -T db psql -U roundcube -d roundcube -tAc '\dt' | grep -q '|users|'; }
no_password_in_compose() { ! grep -Eq '(PASSWORD|users=)[^$]*[A-Za-z0-9]{12,}' infra/docker-compose.yml; }

# --- Vérifications -----------------------------------------------------------

echo "== 1. Conteneurs"
for s in greenmail db roundcube nginx; do
  check "service $s démarré" service_running "$s"
done
check "ports publiés sur 127.0.0.1 uniquement" only_localhost

echo "== 2. Segmentation réseau"
check "mail-net est un réseau interne"              mail_net_internal
check "GreenMail sur mail-net uniquement"           greenmail_only_mail_net
check "GreenMail : aucun port publié sur le PC"     greenmail_no_port
check "SMTP (3025) inaccessible depuis le PC"       pc_port_closed 3025
check "IMAP (3143) inaccessible depuis le PC"       pc_port_closed 3143
check "Nginx -> SMTP GreenMail (nom) bloqué"        nginx_cannot_reach greenmail 3025
check "Nginx -> SMTP GreenMail (IP) bloqué"         nginx_cannot_reach "${GM_IP:-0.0.0.0}" 3025
check "Nginx -> API GreenMail (nom) bloquée"        nginx_api_closed greenmail
check "Nginx -> API GreenMail (IP) bloquée"         nginx_api_closed "${GM_IP:-0.0.0.0}"
check "Roundcube -> API GreenMail fermée"           rc_api_closed

echo "== 3. Base de données"
check "tables Roundcube créées dans PostgreSQL" roundcube_tables

echo "== 4. Comptes GreenMail (IMAP)"
check "alice : bon mot de passe accepté"       imap_login   "$ALICE" "$ALICE_PASSWORD"
check "bob : bon mot de passe accepté"         imap_login   "$BOB"   "$BOB_PASSWORD"
check "alice : mauvais mot de passe refusé"    imap_refused "$ALICE" "mauvais-mot-de-passe"
check "compte inconnu refusé"                  imap_refused "inconnu@traceon.local" "x"

echo "== 5. Interface web (via Nginx)"
check "page de connexion Roundcube"                 sh -c "curl -s --max-time 10 '$WEB/' | grep -q 'Roundcube'"
check "alice : connexion web réussie (302)"         web_login_ok      "$ALICE" "$ALICE_PASSWORD"
check "alice : mauvais mot de passe refusé (401)"   web_login_refused "$ALICE" "mauvais-mot-de-passe"

echo "== 6. Envoi d'un mail"
check "SMTP authentifié configuré (%u / %p)"   smtp_auth_configured
check "SMTP : mauvais mot de passe refusé"     smtp_wrong_password_refused
check "alice envoie un mail à bob (webmail)"   web_send_mail
check "bob reçoit le mail (IMAP)"              bob_has_mail

echo "== 7. Secrets"
check "aucun mot de passe en clair dans le compose" no_password_in_compose
check ".env ignoré par git"                         git check-ignore -q .env

echo
echo "Résultat : $PASS OK, $FAIL ÉCHEC"
[ "$FAIL" -eq 0 ]
