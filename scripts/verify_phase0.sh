#!/usr/bin/env bash
# Vérification de la Phase 0 : outils, structure du dépôt, git et GitHub.
# Usage : make verify PHASE=0     (ou : bash scripts/verify_phase0.sh)
# Le script peut être relancé à tout moment. Il affiche OK ou ÉCHEC pour chaque point.

set -u
cd "$(dirname "$0")/.." || exit 1   # on se place à la racine du dépôt

PASS=0
FAIL=0
ok() { printf "  [OK]     %s\n" "$1"; PASS=$((PASS + 1)); }
ko() { printf "  [ÉCHEC]  %s\n" "$1"; FAIL=$((FAIL + 1)); }

# check "<description>" <commande...> : OK si la commande réussit, ÉCHEC sinon
check() {
  local label="$1"; shift
  if "$@" >/dev/null 2>&1; then ok "$label"; else ko "$label"; fi
}

# Python 3.11 ou plus, quel que soit son nom selon le système (python3, python, py)
python_ok() {
  local p
  for p in python3 python "py -3.11"; do
    $p -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null && return 0
  done
  return 1
}

# Vrai si .env n'apparaît dans aucun commit de l'historique
env_never_committed() {
  ! git log --all --name-only --format= | grep -qx ".env"
}

echo "== 1. Outils"
check "docker installé"            docker --version
check "docker compose installé"    docker compose version
check "moteur Docker démarré"      docker info
check "git installé"               git --version
check "make installé"              make --version
check "k6 installé"                k6 version
check "Python >= 3.11"             python_ok

echo "== 2. Structure du dépôt"
for d in .github/workflows app infra security ai load-tests scripts docs; do
  check "dossier $d/" test -d "$d"
done
for f in Makefile README.md .gitignore .gitattributes .env.example docs/journal.md; do
  check "fichier $f" test -f "$f"
done

echo "== 3. Git et secrets"
check "dépôt git initialisé"       git rev-parse --git-dir
check "branche courante = main"    test "$(git branch --show-current)" = "main"
check "au moins un commit"         git rev-parse --verify HEAD
check ".env ignoré par git"        git check-ignore -q .env
check ".env jamais commité"        env_never_committed

echo "== 4. GitHub"
check "remote origin configuré"    git remote get-url origin
check "main poussée sur GitHub"    git ls-remote --exit-code --heads origin main

echo
echo "Résultat : $PASS OK, $FAIL ÉCHEC"
[ "$FAIL" -eq 0 ]
