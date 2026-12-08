#!/usr/bin/env bash
# La pipeline de sécurité, exécutée en local sur la branche courante (mêmes outils et versions que
# .github/workflows/security.yml). Utilisée par scripts/demo.sh.
#
#   1. Gitleaks (secrets, commits de la branche)   2. Semgrep (SAST)   3. Trivy (app/ ; avec --images : build de
#      l'image Traceon app/Dockerfile, puis analyse de cette image et de nginx)
#   4. ZAP (si --zap : la stack doit tourner)      5. décision : security/aggregate.py + policy.yaml
# Sorties : reports/pipeline/ (rapports et security-report.md), reports/metrics/traceon_security.prom
# (lu par Prometheus via node-exporter), annotation dans Grafana si Grafana tourne.
# Code de sortie : 1 si la décision est « block ».
#
# Usage : scripts/pipeline_local.sh [--images] [--zap active|baseline]
set -u
cd "$(dirname "$0")/.."
export MSYS_NO_PATHCONV=1
IMAGES=0; ZAP=""
while [ $# -gt 0 ]; do case "$1" in --images) IMAGES=1 ;; --zap) ZAP="$2"; shift ;; esac; shift; done

W="$(pwd -W 2>/dev/null || pwd)"
OUT=reports/pipeline
rm -rf "$OUT"; mkdir -p "$OUT" reports/metrics
PY=$(command -v python3 >/dev/null 2>&1 && python3 -c 'import yaml' 2>/dev/null && echo python3 || echo python)
step() { printf '\n\033[1m== %s\033[0m\n' "$1"; }

step "1. Secrets : Gitleaks (commits de $(git branch --show-current))"
docker run --rm -v "$W:/repo" zricethezav/gitleaks:v8.30.1 git /repo --no-banner --redact --exit-code 0 \
  --log-opts=HEAD --gitleaks-ignore-path /repo/.gitleaksignore -f json -r "/repo/$OUT/gitleaks.json" 2>&1 | tail -1

step "2. SAST : Semgrep (plugin traceon_demo)"
docker run --rm -v "$W:/src" -w /src semgrep/semgrep:1.188.0 semgrep scan --metrics=off --quiet \
  --config security/semgrep/traceon.yml --config p/php --config p/owasp-top-ten \
  --json -o "$OUT/semgrep.json" app/plugins/traceon_demo >/dev/null 2>&1
$PY -c "import json;d=json.load(open('$OUT/semgrep.json'));print('Résultats :',len(d['results']));[print(' ',r['extra']['severity'],r['check_id'].split('.')[-1],r['path'],'ligne',r['start']['line']) for r in d['results']]"

step "3. SCA : Trivy (app/$( [ $IMAGES = 1 ] && echo ' et images de base'))"
T="docker run --rm -v trivy-cache:/root/.cache/trivy -v $W:/src -w /src aquasec/trivy:0.77.0"
$T fs --quiet --scanners vuln --format json -o "$OUT/trivy-app.json" app/
if [ $IMAGES = 1 ]; then
  docker build -q -t traceon-webmail:local app/ >/dev/null
  docker save traceon-webmail:local -o "$OUT/traceon-webmail.tar"
  $T image --quiet --scanners vuln --ignore-unfixed --format json -o "$OUT/trivy-image-traceon-webmail.json" --input "$OUT/traceon-webmail.tar"
  rm -f "$OUT/traceon-webmail.tar"
  $T image --quiet --scanners vuln --ignore-unfixed --image-src remote --format json -o "$OUT/trivy-image-nginx.json" nginx:1.30.8-alpine-otel
fi
$PY -c "
import json,glob
for f in sorted(glob.glob('$OUT/trivy-*.json')):
  v=[x for r in json.load(open(f)).get('Results',[]) or [] for x in r.get('Vulnerabilities') or []]
  print(' ',f.split('/')[-1],':',len(v),'vulnérabilités')"

if [ -n "$ZAP" ]; then
  step "4. DAST : ZAP ($ZAP)"
  bash security/zap/zap_scan.sh "$ZAP" | grep -E "Durée|page Notes|Alertes|High" || true
  cp "reports/zap/zap-$ZAP.json" "$OUT/zap-$ZAP.json"
fi

step "5. Décision (security/policy.yaml)"
PYTHONIOENCODING=utf-8 $PY security/aggregate.py "$OUT"
CODE=$?
cp "$OUT/traceon_security.prom" reports/metrics/traceon_security.prom
echo "Rapport : $OUT/security-report.md"
if curl -s -o /dev/null --max-time 3 http://127.0.0.1:3000/api/health; then
  PYTHONIOENCODING=utf-8 $PY scripts/pipeline_annotations.py --local "$OUT/decision.json" | tail -1
fi
exit $CODE
