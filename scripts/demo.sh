#!/usr/bin/env bash
# Démonstration de bout en bout : le scénario imposé par le professeur, dans l'ordre.
#   1. introduire une vulnérabilité   2. commit   3. la pipeline se déclenche   4. SAST
#   5. détection et classification    6. rapport et blocage   7. déploiement en test
#   8. scan DAST avec ZAP              9. charge avec k6       10. observer CPU, RAM et temps de réponse dans Grafana
#
# La faille de démonstration est celle de la branche vuln/xss (déjà commitée, jamais fusionnée sur main).
# Tout vise le conteneur local (127.0.0.1) ; rien n'est exposé sur Internet.
#
# Usage : scripts/demo.sh [--push]   (--push : pousse aussi la branche pour montrer la pipeline GitHub)
set -u
cd "$(dirname "$0")/.."
PUSH=0; [ "${1:-}" = "--push" ] && PUSH=1
BR="vuln/xss"
START_BRANCH=$(git branch --show-current)
pause() { printf '\n\033[1;36m>>> %s\033[0m  [Entrée pour continuer]' "$1"; read -r _ </dev/tty || true; }
title() { printf '\n\033[1;33m================ %s ================\033[0m\n' "$1"; }
[ -z "$(git status --porcelain --untracked-files=no)" ] || { echo "Copie de travail modifiée : committer ou ranger avant la démo."; exit 1; }

title "0. Démarrage de l'environnement (make up)"
docker compose -f infra/docker-compose.yml --env-file .env up -d >/dev/null 2>&1 && echo "12 conteneurs démarrés"
echo "Webmail : http://127.0.0.1:8080   Grafana : http://127.0.0.1:3000 (dashboard « Traceon »)"

pause "1-2. Introduire une vulnérabilité et la committer"
title "1. La vulnérabilité (XSS réfléchi) et 2. son commit"
git checkout -q "$BR"
git log -1 --format='commit %h  %s' "$BR"
git diff main "$BR" -- app/plugins/traceon_demo/traceon_demo.php | grep -E '^[+-] ' | grep -v '^+++\|^---'

pause "3. La pipeline se déclenche"
title "3. Pipeline"
if [ $PUSH = 1 ]; then
  git commit -q --allow-empty -m "test: declenchement de la pipeline pour la demonstration" && git push -q origin "$BR"
  echo "Branche poussée : la pipeline GitHub Actions démarre (onglet Actions du dépôt, environ 5 min 30)."
fi
echo "Exécution locale de la même pipeline (mêmes outils, mêmes versions, même politique) :"

pause "4-6. SAST, détection et classification, rapport et blocage"
title "4-6. SAST, classification, rapport et décision"
bash scripts/pipeline_local.sh
DEC=$?
echo; sed -n '1,25p' reports/pipeline/security-report.md
[ $DEC -ne 0 ] && echo -e "\n\033[1;31m=> Pipeline BLOQUÉE (code de sortie $DEC) : la faille ne part pas en production.\033[0m"

pause "Contre-épreuve : la version corrigée (main) passe"
git checkout -q main
bash scripts/pipeline_local.sh | tail -4

pause "7. Déploiement en test (version vulnérable, pour le DAST)"
title "7. Déploiement en test"
git checkout -q "$BR"
docker compose -f infra/docker-compose.yml --env-file .env up -d >/dev/null 2>&1
curl -s -o /dev/null -w 'Webmail : HTTP %{http_code}\n' http://127.0.0.1:8080/

pause "8. Scan DAST avec ZAP (les notes sont réinitialisées avant le scan)"
title "8. ZAP"
bash scripts/reset_notes.sh
bash security/zap/zap_scan.sh active | grep -E "Durée|page Notes|Rejets|Alertes|High"

pause "9. Charge avec k6 (40 utilisatrices simultanées, 2 min 30)"
title "9. k6"
git checkout -q main
set -a; . ./.env; set +a
k6 run -q -e PROFILE=forte -e ALICE_PASSWORD="$ALICE_PASSWORD" load-tests/k6-scenario.js 2>&1 | grep -E "checks_succeeded|http_req_duration|http_req_failed|http_reqs"

title "10. Observer dans Grafana"
q() { curl -s --data-urlencode "query=$1" http://127.0.0.1:9090/api/v1/query | python -c "import sys,json;r=json.load(sys.stdin)['data']['result'];print(round(float(r[0]['value'][1]),3) if r else '-')"; }
echo "CPU machine (%)          : $(q 'max_over_time((100 * (1 - avg(rate(node_cpu_seconds_total{mode="idle"}[1m]))))[5m:15s])') (max 5 min)"
echo "RAM machine (%)          : $(q '100 * (1 - node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes)')"
echo "Temps de réponse p95 (s) : $(q 'max_over_time(histogram_quantile(0.95, sum by (le) (rate(traceon_nginx_http_request_duration_seconds_bucket[1m])))[5m:15s])') (max 5 min)"
echo "Dashboard : http://127.0.0.1:3000/d/traceon  (alerte « CPU élevé » attendue, annotations de pipeline sur les graphes)"

pause "Bonus : brute force contrôlé (alerte par mail dans la boîte d'alice)"
bash load-tests/bruteforce.sh 40 0.5
echo "Dans 1 à 2 min : alerte « Rafale d'échecs de connexion » dans Grafana et mail dans la boîte d'alice (Webmail)."
git checkout -q "$START_BRANCH"
