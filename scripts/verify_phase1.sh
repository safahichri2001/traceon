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

# Fichiers de cookies = sessions web (une pour alice, une pour bob)
JAR=$(mktemp)
JAR_BOB=$(mktemp)
trap 'rm -f "$JAR" "$JAR_BOB"' EXIT

# Connexion par le formulaire ; affiche le code HTTP : 302 = connectée, 401 = refusé
# Usage : web_login_code <utilisateur> <mot de passe> [fichier de session]
web_login_code() {
  local token jar="${3:-$JAR}"
  rm -f "$jar"
  token=$(curl -s --max-time 10 -c "$jar" "$WEB/?_task=login" \
          | grep -o 'name="_token" value="[^"]*"' | head -n1 | sed 's/.*value="//; s/"$//')
  curl -s --max-time 15 -o /dev/null -w '%{http_code}' -b "$jar" -c "$jar" \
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
  local wrong="mauvais-mot-de-passe"   # volontairement faux : ce n'est pas un secret
  ! printf 'Subject: t\r\n\r\nx\r\n' \
    | in_rc curl -s --max-time 10 "smtp://greenmail:3025" -u "$ALICE:$wrong" \
            --mail-from "$ALICE" --mail-rcpt "$BOB" -T - >/dev/null 2>&1
}

roundcube_tables() { $COMPOSE exec -T db psql -U roundcube -d roundcube -tAc '\dt' | grep -q '|users|'; }
no_password_in_compose() { ! grep -Eq '(PASSWORD|users=)[^$]*[A-Za-z0-9]{12,}' infra/docker-compose.yml; }
# Les logs partiront dans Loki (Phase 4) : aucun mot de passe du .env ne doit y figurer
no_password_in_logs() {
  local s pw
  for s in greenmail db roundcube nginx; do
    for pw in "$ALICE_PASSWORD" "$BOB_PASSWORD" "$POSTGRES_PASSWORD"; do
      docker logs "$P-$s-1" 2>&1 | grep -qF -- "$pw" && return 1
    done
  done
  return 0
}

# --- Plugin traceon_demo « Notes de contact » --------------------------------

RUN=$(date +%s)   # marqueur unique de cette exécution, pour retrouver nos notes de test

sql() { $COMPOSE exec -T db psql -U roundcube -d roundcube -tAc "$1" | tr -d '\r '; }
# Nombre de notes contenant un texte (texte de test fixe, sans apostrophe)
notes_count() { sql "SELECT count(*) FROM traceon_contact_notes WHERE note LIKE '%$1%'"; }

# Page Notes vue par une session ($1), avec un terme recherché facultatif ($2)
notes_page() {
  if [ -n "${2:-}" ]; then
    curl -s --max-time 15 -b "$1" -c "$1" -G "$WEB/" -d "_task=notes" --data-urlencode "_search=$2"
  else
    curl -s --max-time 15 -b "$1" -c "$1" "$WEB/?_task=notes"
  fi
}
# Jeton de session, lu dans la configuration JavaScript de la page (rcmail.set_env),
# et non dans le formulaire du plugin : le test reste valable même si le formulaire n'en contient pas.
page_token() { notes_page "$1" | grep -o '"request_token":"[^"]*"' | head -n1 | sed 's/.*:"//; s/"$//'; }

# Envoie le formulaire d'ajout en POST ; affiche le code HTTP.
# $1 session, $2 contact, $3 note, $4 jeton ("-" = aucun jeton envoyé)
save_note_code() {
  local args=(-s --max-time 15 -o /dev/null -w '%{http_code}' -b "$1" -c "$1"
              --data-urlencode "_contact=$2" --data-urlencode "_note=$3")
  [ "$4" != "-" ] && args+=(--data-urlencode "_token=$4")
  curl "${args[@]}" "$WEB/?_task=notes&_action=save"
}
save_note_ok() { [ "$(save_note_code "$1" "$2" "$3" "$(page_token "$1")")" = "302" ]; }

both_logged_in() {
  [ "$(web_login_code "$ALICE" "$ALICE_PASSWORD" "$JAR")" = "302" ] &&
  [ "$(web_login_code "$BOB" "$BOB_PASSWORD" "$JAR_BOB")" = "302" ]
}
plugin_page()   { notes_page "$JAR" | grep -q 'id="tn-contact"'; }
plugin_button() { curl -s --max-time 15 -b "$JAR" "$WEB/?_task=mail" | grep -q '_task=notes" class="notes"'; }
plugin_table()  { [ "$(sql "SELECT to_regclass('traceon_contact_notes')")" = "traceon_contact_notes" ]; }
plugin_form_has_token() {
  notes_page "$JAR" | tr '\n' ' ' | grep -o '<form method="post"[^>]*_action=save[^>]*>.*</form>' | grep -q 'name="_token"'
}

plugin_add_note() {
  save_note_ok "$JAR" "$BOB" "Rappeler Bob demain matin $RUN" && [ "$(notes_count "matin $RUN")" = "1" ]
}
plugin_search_finds() { notes_page "$JAR" "matin $RUN" | grep -q "Rappeler Bob demain matin $RUN"; }

# [P1] Injection SQL
APOS="L'avis d'O'Brien $RUN"
plugin_apostrophe() {
  save_note_ok "$JAR" "$BOB" "$APOS" &&
  [ "$(sql "SELECT count(*) FROM traceon_contact_notes WHERE note = 'L''avis d''O''Brien $RUN'")" = "1" ]
}
plugin_sqli_or() {
  # Classique « ' OR '1'='1 », suivi d'un marqueur unique : version sûre = recherche du texte
  # littéral, donc 0 résultat ; version vulnérable = la condition devient vraie, toutes les notes
  # remontent. (Le marqueur évite de retrouver des notes contenant déjà ce texte, par ex. créées par ZAP.)
  # Et surtout : jamais la note de bob.
  local p; p=$(notes_page "$JAR" "' OR '1'='1 $RUN")
  echo "$p" | grep -q 'id="tn-summary".*: 0</p>' && ! echo "$p" | grep -q "Secret de bob $RUN"
}
plugin_sqli_drop() {
  local code
  code=$(curl -s --max-time 15 -o /dev/null -w '%{http_code}' -b "$JAR" -G "$WEB/" -d "_task=notes" \
         --data-urlencode "_search=x'; DROP TABLE traceon_contact_notes; --")
  [ "$code" = "200" ] && plugin_table
}

# [P2] XSS — deux couches, testées séparément
# Couche « sortie » (rcube::Q) : le terme recherché est réaffiché échappé.
# Les balises sont déjà retirées à l'entrée ; on vérifie donc l'échappement des caractères
# qui restent dangereux (" et >) et l'absence de toute balise <script> dans la page.
XSS='"><script>alert("traceon")</script>'
plugin_xss_reflected() {
  local p; p=$(notes_page "$JAR" "$XSS")
  echo "$p" | grep -qF '<strong>&quot;&gt;alert(&quot;traceon&quot;)</strong>' &&
  ! echo "$p" | grep -qF '<script>alert("traceon")' &&
  ! echo "$p" | grep -qF '">alert("traceon")'
}
# Couche « entrée » (get_input_string) : les balises d'une note sont retirées avant stockage
plugin_xss_input_filter() {
  save_note_ok "$JAR" "$BOB" "Note <img src=x onerror=alert(1)> importante $RUN" &&
  [ "$(sql "SELECT count(*) FROM traceon_contact_notes WHERE note LIKE '%importante $RUN%' AND note NOT LIKE '%<%'")" = "1" ]
}
# Couche « sortie » sur une donnée stockée : une note contenant du HTML, insérée directement en base
# (comme si elle avait contourné le filtre d'entrée), doit s'afficher comme du texte
plugin_xss_stored() {
  sql "INSERT INTO traceon_contact_notes (user_id, contact_email, note)
       SELECT user_id, 'bob@traceon.local', '<img src=x onerror=alert($RUN)>' FROM users WHERE username = '$ALICE'" >/dev/null || return 1
  local p; p=$(notes_page "$JAR")
  echo "$p" | grep -qF "&lt;img src=x onerror=alert($RUN)&gt;" && ! echo "$p" | grep -qF "<img src=x onerror=alert($RUN)>"
}

# [P3] CSRF : chaque tentative doit afficher la page d'erreur de vérification ET ne rien enregistrer.
# (Le POST sans jeton ou avec un faux jeton est bloqué par le cœur de Roundcube, dont la page
#  d'erreur répond 200 ; le GET est bloqué par notre plugin, qui répond 403.)
REFUSED='class="error-title"'
save_note_body() {   # comme save_note_code, mais renvoie le corps de la réponse
  local args=(-s --max-time 15 -b "$1" -c "$1" --data-urlencode "_contact=$2" --data-urlencode "_note=$3")
  [ "$4" != "-" ] && args+=(--data-urlencode "_token=$4")
  curl "${args[@]}" "$WEB/?_task=notes&_action=save"
}
plugin_csrf_no_token() {
  save_note_body "$JAR" "$BOB" "csrf-sans-jeton $RUN" - | grep -q "$REFUSED" &&
  [ "$(notes_count "csrf-sans-jeton $RUN")" = "0" ]
}
plugin_csrf_bad_token() {
  save_note_body "$JAR" "$BOB" "csrf-faux-jeton $RUN" "faux-jeton" | grep -q "$REFUSED" &&
  [ "$(notes_count "csrf-faux-jeton $RUN")" = "0" ]
}
plugin_csrf_get() {
  # Même avec un jeton valide, un GET (lien ou image piégés) est refusé
  local code
  code=$(curl -s --max-time 15 -o /dev/null -w '%{http_code}' -b "$JAR" -G "$WEB/" -d "_task=notes" -d "_action=save" \
         --data-urlencode "_contact=$BOB" --data-urlencode "_note=csrf-get $RUN" --data-urlencode "_token=$(page_token "$JAR")")
  [ "$code" = "403" ] && [ "$(notes_count "csrf-get $RUN")" = "0" ]
}

# [P4] Cloisonnement : bob ne voit pas les notes d'alice, alice ne voit pas celles de bob
plugin_isolation() {
  save_note_ok "$JAR_BOB" "$ALICE" "Secret de bob $RUN" || return 1
  notes_page "$JAR_BOB" | grep -q "Secret de bob $RUN" &&
  ! notes_page "$JAR" | grep -q "Secret de bob $RUN" &&
  ! notes_page "$JAR_BOB" | grep -q "matin $RUN"
}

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

echo "== 7. Plugin traceon_demo « Notes de contact »"
# État connu : les tests ne dépendent pas de ce qu'un scan ZAP a laissé en base
check "notes réinitialisées (4 notes de test)"       sh -c 'bash scripts/reset_notes.sh && [ "$(docker compose -f infra/docker-compose.yml --env-file .env exec -T db psql -U roundcube -d roundcube -tAc "SELECT count(*) FROM traceon_contact_notes" | tr -d "\r ")" = 4 ]'
check "alice et bob connectés au webmail"            both_logged_in
check "page Notes affichée"                          plugin_page
check "bouton Notes dans la barre de menu"           plugin_button
check "table créée par le plugin dans PostgreSQL"    plugin_table
check "ajout d'une note (enregistrée en base)"       plugin_add_note
check "recherche : la note est retrouvée"            plugin_search_finds
check "[P4] chacune ne voit que ses propres notes"   plugin_isolation
check "[P1] apostrophes enregistrées telles quelles" plugin_apostrophe
check "[P1] recherche ' OR '1'='1 sans effet"         plugin_sqli_or
check "[P1] recherche « DROP TABLE » sans effet"      plugin_sqli_drop
check "[P2] terme recherché réaffiché échappé"       plugin_xss_reflected
check "[P2] balises retirées d'une note à l'entrée"  plugin_xss_input_filter
check "[P2] HTML stocké en base affiché échappé"     plugin_xss_stored
check "[P3] formulaire avec jeton CSRF"              plugin_form_has_token
check "[P3] POST sans jeton refusé"                  plugin_csrf_no_token
check "[P3] POST avec faux jeton refusé"             plugin_csrf_bad_token
check "[P3] enregistrement par GET refusé (403)"     plugin_csrf_get

echo "== 8. Secrets"
check "aucun mot de passe en clair dans le compose" no_password_in_compose
check "aucun mot de passe dans les logs des conteneurs" no_password_in_logs
check ".env ignoré par git"                         git check-ignore -q .env

echo
echo "Résultat : $PASS OK, $FAIL ÉCHEC"
[ "$FAIL" -eq 0 ]
