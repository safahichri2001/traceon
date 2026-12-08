#!/usr/bin/env bash
# Vérification de la Phase 2 : pipeline de sécurité (EF-01 à EF-05).
# Contrôles locaux (fichiers, scanners sur main) + résultat des dernières exécutions GitHub Actions
# (dépôt public : API GitHub lue sans jeton).
set -u
cd "$(dirname "$0")/.."
export MSYS_NO_PATHCONV=1
PASS=0; FAIL=0
ok() { printf "  [OK]     %s\n" "$1"; PASS=$((PASS + 1)); }
ko() { printf "  [ÉCHEC]  %s\n" "$1"; FAIL=$((FAIL + 1)); }
check() { local label="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$label"; else ko "$label"; fi; }
W="$(pwd -W 2>/dev/null || pwd)"
PY=$(command -v python3 >/dev/null 2>&1 && python3 -c 'import yaml' 2>/dev/null && echo python3 || echo python)

echo "== Fichiers de la pipeline"
check "workflow .github/workflows/security.yml"        test -f .github/workflows/security.yml
check "déclenché sur push et pull_request (EF-01)"     sh -c "grep -q '^  push:' .github/workflows/security.yml && grep -q '^  pull_request:' .github/workflows/security.yml"
for j in gitleaks semgrep trivy deploy-dast decision; do check "job $j" grep -q "^  $j:" .github/workflows/security.yml; done
check "règles Semgrep maison (4 règles)"               sh -c "[ \$(grep -c '^  - id: traceon-' security/semgrep/traceon.yml) = 4 ]"
check "plans ZAP actif et baseline"                    sh -c "test -f security/zap/plan-active.yaml && test -f security/zap/plan-baseline.yaml"
check "images des scanners en version figée"           sh -c "! grep -E 'image|IMAGE' .github/workflows/security.yml | grep -q ':latest'"

echo "== Branches vulnérables (jamais fusionnées sur main)"
for b in xss sqli csrf secret dependency; do
  check "vuln/$b existe et contient TRACEON-DEMO"      sh -c "git grep -q 'TRACEON-DEMO' vuln/$b -- app/"
  check "vuln/$b n'est pas fusionnée dans main"        sh -c "! git merge-base --is-ancestor vuln/$b main"
done

echo "== Scanners en local sur main (aucun problème attendu)"
check "Gitleaks : 0 secret sur main (EF-04)" docker run --rm -v "$W:/repo" zricethezav/gitleaks:v8.30.1 git /repo --no-banner --log-opts=main --gitleaks-ignore-path /repo/.gitleaksignore --exit-code 1
check "Semgrep : 0 résultat sur main (EF-02)" sh -c "docker run --rm -v '$W:/src' -w /src semgrep/semgrep:1.188.0 semgrep scan --metrics=off --quiet --config security/semgrep/traceon.yml --error app/plugins/traceon_demo"
check "Trivy : 0 vulnérabilité dans app/ sur main (EF-03)" docker run --rm -v trivy-cache:/root/.cache/trivy -v "$W:/src" -w /src aquasec/trivy:0.77.0 fs --quiet --scanners vuln --exit-code 1 app/

echo "== Dernières exécutions GitHub Actions (EF-01 à EF-05)"
REPO=$(git remote get-url origin | sed 's#.*github.com[:/]##; s#\.git$##')
RUNS=$(curl -s "https://api.github.com/repos/$REPO/actions/runs?per_page=40")
expect() {   # branche, conclusion attendue
  echo "$RUNS" | $PY -c "
import sys,json
r=[x for x in json.load(sys.stdin)['workflow_runs'] if x['head_branch']=='$1' and x['status']=='completed']
sys.exit(0 if r and r[0]['conclusion']=='$2' else 1)"
}
check "main : pipeline réussie (décision pass ou warn)" expect main success
for b in xss sqli secret dependency; do check "vuln/$b : pipeline bloquée"  expect "vuln/$b" failure; done
check "vuln/csrf : pipeline réussie avec avertissement (CSRF = sévérité moyenne)" expect vuln/csrf success

echo
echo "Résultat : $PASS OK, $FAIL ÉCHEC"
[ "$FAIL" -eq 0 ]
