# Traceon

Plateforme qui **sécurise** et **supervise** un Webmail [Roundcube](https://roundcube.net/), dans une seule architecture :

| Bloc | Rôle | Outils |
|---|---|---|
| 1. Code et CI/CD | Analyser le code à chaque commit et bloquer si c'est dangereux | GitHub Actions, Semgrep, Trivy, Gitleaks, OWASP ZAP |
| 2. Application en test | Faire tourner le Webmail et produire métriques, logs et traces | Roundcube, Nginx, serveur mail de test, docker compose |
| 3. Analyse et alerting | Visualiser, détecter les anomalies par des règles d'alerte (latence, erreurs 5xx, CPU/RAM, brute force), alerter | Prometheus, Loki, Tempo, Grafana |

> Projet académique. Tout tourne en local : rien n'est exposé sur Internet.
> Les failles de démonstration vivent uniquement dans le plugin `traceon_demo`, sur des branches `vuln/*` jamais fusionnées sur `main`.

## Prérequis

Docker (avec Docker Compose), git, Python 3.11 ou plus, make, k6.

## Démarrage en 3 commandes

```bash
cp .env.example .env     # 1. puis remplacer chaque mot de passe (lettres, chiffres, tirets)
make up                  # 2. démarre les 12 conteneurs (Webmail + supervision)
bash scripts/demo.sh     # 3. déroule le scénario de démonstration, étape par étape
```

| Service | Adresse (PC uniquement) | Identifiants |
|---|---|---|
| Webmail Roundcube | http://127.0.0.1:8080 | `alice@traceon.local` / `ALICE_PASSWORD` (et bob) |
| Grafana (dashboard « Traceon ») | http://127.0.0.1:3000/d/traceon | `admin` / `GRAFANA_ADMIN_PASSWORD` |
| Prometheus | http://127.0.0.1:9090 | — |

Autres commandes : `make down`, `make load` (trafic normal k6), `make load-heavy` (charge forte),
`make bruteforce` (brute force contrôlé, local), `make verify PHASE=N` (N = 0 à 5),
`bash scripts/pipeline_local.sh` (pipeline de sécurité en local sur la branche courante).

## Démonstration (scénario du professeur)

`scripts/demo.sh` enchaîne : faille XSS de la branche `vuln/xss` → commit → pipeline → SAST →
classification → rapport et **blocage** (et contre-épreuve : `main` passe) → déploiement en test →
scan ZAP → charge k6 → CPU, RAM et temps de réponse dans Grafana, puis brute force contrôlé
(alerte reçue par mail dans le Webmail d'alice). Option `--push` : pousse la branche pour montrer
aussi la pipeline GitHub Actions.

## Structure

```
.github/workflows/   pipeline CI/CD
app/                 configuration Roundcube et PHP, plugin traceon_demo
infra/               docker-compose.yml, nginx, prometheus, loki, tempo, grafana
security/            policy.yaml, règles Semgrep, script de fusion des rapports, plans ZAP
load-tests/          scénarios k6, script de brute force contrôlé
scripts/             verify_phaseN.sh, demo.sh, pipeline_local.sh, pipeline_annotations.py
docs/                architecture.md, journal.md, rapport
```

## Avancement

- [x] Phase 0 : préparation
- [x] Phase 1 : le Webmail (http://127.0.0.1:8080, comptes `alice@traceon.local` et `bob@traceon.local`)
- [x] Phase 2 : pipeline de sécurité
- [x] Phase 3 : gestion des vulnérabilités et blocage
- [x] Phase 4 : monitoring
- [x] Phase 5 : dashboard et alertes (détection des anomalies par des règles)
- [x] Phase 6 : démonstration et livrables
