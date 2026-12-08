#!/usr/bin/env bash
# Vérification de la Phase 3 : gestion des vulnérabilités et blocage (EF-06, EF-07).
set -u
cd "$(dirname "$0")/.."
PASS=0; FAIL=0
ok() { printf "  [OK]     %s\n" "$1"; PASS=$((PASS + 1)); }
ko() { printf "  [ÉCHEC]  %s\n" "$1"; FAIL=$((FAIL + 1)); }
check() { local label="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$label"; else ko "$label"; fi; }
PY=$(command -v python3 >/dev/null 2>&1 && python3 -c 'import yaml' 2>/dev/null && echo python3 || echo python)

echo "== Script de fusion et politique"
check "security/policy.yaml (block critical/high, secret ; warn medium)" sh -c "grep -q 'block_on: \[critical, high\]' security/policy.yaml && grep -q 'block_on_secret: true' security/policy.yaml && grep -q 'warn_on: \[medium\]' security/policy.yaml"
check "tests pytest de aggregate.py" $PY -m pytest -q security/tests

echo "== Décision sur des rapports réels (exécutions GitHub Actions)"
# Décisions lues dans les annotations Grafana « pipeline », créées par scripts/pipeline_annotations.py
# à partir de l'API GitHub (évite la limite de 60 appels par heure de l'API GitHub sans jeton).
[ -f .env ] && { set -a; . ./.env; set +a; }
$PY scripts/pipeline_annotations.py --max 15 >/dev/null 2>&1 || true
AUTH="admin:${GRAFANA_ADMIN_PASSWORD:-}"
ANN=$(curl -s -u "$AUTH" "http://127.0.0.1:3000/api/annotations?tags=pipeline&limit=200")
decision() {   # branche -> décision de sa dernière exécution GitHub (tags : pipeline, branche, décision, run-<id>)
  echo "$ANN" | $PY -c "
import sys,json
a=[x for x in json.load(sys.stdin) if len(x['tags'])>=4 and x['tags'][1]=='$1' and not x['tags'][3].startswith('run-local')]
a.sort(key=lambda x:x['time'])
print(a[-1]['tags'][2] if a else '')"
}
for spec in main:warn vuln/xss:block vuln/sqli:block vuln/secret:block vuln/dependency:block vuln/csrf:warn; do
  br=${spec%%:*}; want=${spec##*:}
  got=$(decision "$br")
  check "$br : décision « $want » (obtenu : ${got:-?})" [ "${got%% *}" = "$want" ]
done

echo "== Métriques pour Prometheus"
check "reports/metrics/traceon_security.prom présent" test -f reports/metrics/traceon_security.prom
check "métrique traceon_pipeline_decision lue par Prometheus" sh -c "curl -s --data-urlencode 'query=traceon_pipeline_decision' http://127.0.0.1:9090/api/v1/query | grep -q decision"

echo
echo "Résultat : $PASS OK, $FAIL ÉCHEC"
[ "$FAIL" -eq 0 ]
