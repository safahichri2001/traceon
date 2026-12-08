#!/usr/bin/env bash
# Vérification de la Phase 4 : supervision (EF-08 infrastructure, EF-09 applicatif, EF-10 logs).
# Prérequis : make up. Le script génère lui-même un peu de trafic et 5 échecs de connexion.
set -u
cd "$(dirname "$0")/.."
export MSYS_NO_PATHCONV=1
PASS=0; FAIL=0
ok() { printf "  [OK]     %s\n" "$1"; PASS=$((PASS + 1)); }
ko() { printf "  [ÉCHEC]  %s\n" "$1"; FAIL=$((FAIL + 1)); }
check() { local label="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$label"; else ko "$label"; fi; }
[ -f .env ] || { echo "Fichier .env absent : cp .env.example .env"; exit 1; }
set -a; . ./.env; set +a
P="${COMPOSE_PROJECT_NAME:-traceon}"
WEB="http://127.0.0.1:8080"
CURL_IMG="curlimages/curl:8.17.0"
incurl() { docker run --rm --network "${P}_mon-net" "$CURL_IMG" -s --max-time 10 "$@"; }

# Requête PromQL : vrai si le résultat contient au moins une série de valeur > 0
prom() {
  curl -s --max-time 10 --data-urlencode "query=$1" http://127.0.0.1:9090/api/v1/query \
  | python -c "import sys,json;r=json.load(sys.stdin)['data']['result'];sys.exit(0 if r and any(float(x['value'][1])>0 for x in r) else 1)"
}
loki_count() {
  incurl -G "http://loki:3100/loki/api/v1/query" --data-urlencode "query=$1" \
  | python -c "import sys,json;r=json.load(sys.stdin)['data']['result'];print(int(float(r[0]['value'][1])) if r else 0)"
}

echo "== Conteneurs de supervision"
for s in prometheus node-exporter cadvisor nginx-exporter loki tempo alloy grafana; do
  check "$s démarré" sh -c "[ \"\$(docker inspect -f '{{.State.Running}}' $P-$s-1)\" = true ]"
done
check "Grafana publié sur 127.0.0.1:3000 uniquement" sh -c "docker port $P-grafana-1 | grep -qx '3000/tcp -> 127.0.0.1:3000'"

echo "== Trafic de test"
for i in 1 2 3 4 5; do curl -s -o /dev/null "$WEB/?_task=login"; done
bash load-tests/bruteforce.sh 5 0 >/dev/null
sleep 35   # Alloy lit les logs, Prometheus collecte toutes les 15 s

echo "== Prometheus (EF-08, EF-09)"
check "toutes les cibles Prometheus sont « up »" sh -c "curl -s http://127.0.0.1:9090/api/v1/targets | python -c \"import sys,json;t=json.load(sys.stdin)['data']['activeTargets'];sys.exit(0 if t and all(x['health']=='up' for x in t) else 1)\""
check "CPU de la machine (node-exporter)"             prom 'sum(rate(node_cpu_seconds_total[1m]))'
check "RAM de la machine (node-exporter)"             prom 'node_memory_MemAvailable_bytes'
check "CPU et RAM par conteneur (cAdvisor)"           prom 'container_memory_usage_bytes{name="traceon-roundcube-1"}'
check "connexions Nginx (exporter stub_status)"       prom 'nginx_connections_accepted'
check "temps de réponse Nginx (histogramme)"          prom 'sum(traceon_nginx_http_request_duration_seconds_count)'
check "requêtes Nginx par code HTTP (dont 401)"       prom 'sum(traceon_nginx_http_requests_total{status="401"})'

echo "== Loki (EF-10)"
NNGX=$(loki_count 'sum(count_over_time({service="nginx"}[5m]))')
NRC=$(loki_count 'sum(count_over_time({service="roundcube"}[1h]))')
check "logs Nginx dans Loki ($NNGX lignes en 5 min)"        [ "$NNGX" -gt 0 ]
check "logs Roundcube dans Loki ($NRC lignes en 1 h)"       [ "$NRC" -gt 0 ]
# l'ingestion peut prendre quelques secondes : jusqu'à 60 s d'attente
for i in 1 2 3 4 5 6; do
  N401=$(loki_count 'sum(count_over_time({service="nginx"} |= "POST /?_task=login" |= "\" 401 " [3m]))')
  [ "$N401" -ge 5 ] && break; sleep 10
done
check "échecs de connexion (401) visibles dans Loki ($N401 en 3 min, ≥ 5 attendus)" [ "$N401" -ge 5 ]

echo "== Tempo (EF-09 : traces)"
TRACE=$(docker logs --tail 20 "$P-nginx-1" 2>&1 | grep -o 'trace=[0-9a-f]\{32\}' | tail -n1 | cut -d= -f2)
check "identifiant de trace dans les logs Nginx" [ -n "$TRACE" ]
# Tempo rend une trace consultable après quelques secondes : jusqu'à 30 s d'attente
trace_found() {
  for i in 1 2 3 4 5 6; do
    [ "$(incurl -o /dev/null -w '%{http_code}' "http://tempo:3200/api/traces/$TRACE")" = 200 ] && return 0; sleep 5
  done; return 1
}
check "trace $TRACE retrouvée dans Tempo" trace_found

echo "== Grafana"
check "sources de données Prometheus, Loki, Tempo provisionnées" sh -c "curl -s -u admin:\$GRAFANA_ADMIN_PASSWORD http://127.0.0.1:3000/api/datasources | python -c \"import sys,json;n={d['uid'] for d in json.load(sys.stdin)};sys.exit(0 if {'prometheus','loki','tempo'}<=n else 1)\""

echo
echo "Résultat : $PASS OK, $FAIL ÉCHEC"
[ "$FAIL" -eq 0 ]
