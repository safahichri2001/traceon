#!/usr/bin/env bash
# Vérification de la Phase 5 : dashboard et alertes (EF-11, EF-12), corrélation sécurité <-> exécution.
# Prérequis : make up. Pour le dernier bloc, avoir lancé au moins une fois « make bruteforce » et
# « make load-heavy » (les mails d'alerte sont gardés en mémoire par GreenMail jusqu'à son redémarrage).
set -u
cd "$(dirname "$0")/.."
PASS=0; FAIL=0
ok() { printf "  [OK]     %s\n" "$1"; PASS=$((PASS + 1)); }
ko() { printf "  [ÉCHEC]  %s\n" "$1"; FAIL=$((FAIL + 1)); }
check() { local label="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$label"; else ko "$label"; fi; }
set -a; . ./.env; set +a
export PYTHONIOENCODING=utf-8   # lecture UTF-8 de stdin sous Windows
PY=$(command -v python3 >/dev/null 2>&1 && python3 -c 'import yaml' 2>/dev/null && echo python3 || echo python)
G="http://127.0.0.1:3000"; AUTH="admin:$GRAFANA_ADMIN_PASSWORD"
gj() { curl -s -u "$AUTH" "$G$1"; }

echo "== Dashboard (EF-11)"
DASH=$(gj /api/dashboards/uid/traceon)
has() { echo "$DASH" | $PY -c "import sys,json;d=json.load(sys.stdin)['dashboard'];sys.exit(0 if $1 else 1)"; }
check "dashboard « Traceon » provisionné"                          has "d['uid']=='traceon'"
check "rangées Sécurité, Disponibilité, Performance, Anomalies"  has "[p['title'][:4] for p in d['panels'] if p['type']=='row']==['S\u00e9cu','Disp','Perf','Anom']"
check "disponibilité : sonde du Webmail et état des services"     has "any('probe_success' in t.get('expr','') for p in d['panels'] for t in p.get('targets',[])) and any(t.get('expr')=='up' for p in d['panels'] for t in p.get('targets',[]))"
check "panneau de logs Loki filtré sur la page Notes"             has "any(p['type']=='logs' and '_task=notes' in p['targets'][0]['expr'] for p in d['panels'])"
check "graphes latence, erreurs 5xx, CPU et RAM"                  has "all(any(k in p['title'] for p in d['panels']) for k in ['Temps de r','5xx','CPU','RAM'])"
check "annotations « pipeline » affichées sur les graphes"        has "any(a.get('target',{}).get('tags')==['pipeline'] for a in d['annotations']['list'])"

echo "== Règles d'alerte (EF-12)"
RULES=$(gj /api/v1/provisioning/alert-rules)
for t in "Latence p95 élevée" "Taux d'erreurs 5xx" "CPU élevé" "RAM élevée" "Rafale d'échecs de connexion (brute force)" "Webmail indisponible"; do
  check "règle « $t »" sh -c "echo '$(echo "$RULES" | tr -d "'")' | grep -q \"$(echo "$t" | tr -d "'")\""
done
check "canal : mail à alice@traceon.local" sh -c "curl -s -u '$AUTH' '$G/api/v1/provisioning/contact-points' | grep -q 'alice@traceon.local'"

check "sonde de disponibilité : Webmail en marche" sh -c "curl -s --data-urlencode 'query=probe_success' http://127.0.0.1:9090/api/v1/query | grep -q '\"1\"\]'"

echo "== Corrélation sécurité <-> exécution"
NANN=$(gj "/api/annotations?tags=pipeline&limit=500" | $PY -c "import sys,json;print(len(json.load(sys.stdin)))")
check "annotations d'exécution de la pipeline dans Grafana ($NANN)" [ "$NANN" -gt 0 ]

echo "== Alertes reçues par mail (boîte d'alice, via GreenMail)"
SUBJ=$(docker compose -f infra/docker-compose.yml --env-file .env exec -T roundcube sh -c '
  for n in $(curl -s "imap://greenmail:3143/INBOX" -u "alice@traceon.local:$1" -X "SEARCH FROM alerts@traceon.local" | tr -dc "0-9 "); do
    curl -s "imap://greenmail:3143/INBOX;MAILINDEX=$n;SECTION=HEADER.FIELDS%20(SUBJECT)" -u "alice@traceon.local:$1"; done' _ "$ALICE_PASSWORD" | tr -d '\r\n')
check "mail d'alerte brute force reçu (FIRING)"   sh -c "echo \"\$0\" | grep -q 'FIRING.*brute' " "$SUBJ"
check "mail d'alerte de performance reçu (CPU)"   sh -c "echo \"\$0\" | grep -q 'FIRING.*CPU' " "$SUBJ"

echo
echo "Résultat : $PASS OK, $FAIL ÉCHEC"
[ "$FAIL" -eq 0 ]
