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

## Démarrage

```bash
cp .env.example .env     # puis changer les mots de passe
make up                  # démarre tous les services
make down                # arrête tout
```

## Structure

```
.github/workflows/   pipeline CI/CD
app/                 Dockerfile Roundcube, configuration, plugin traceon_demo
infra/               docker-compose.yml, nginx, prometheus, loki, tempo, grafana
security/            policy.yaml, règles Semgrep, script de fusion des rapports, plans ZAP
load-tests/          scénarios k6, script de brute force contrôlé
scripts/             verify_phaseN.sh, demo.sh
docs/                architecture.md, journal.md, rapport
```

## Avancement

- [x] Phase 0 : préparation
- [x] Phase 1 : le Webmail (http://127.0.0.1:8080, comptes `alice@traceon.local` et `bob@traceon.local`)
- [ ] Phase 2 : pipeline de sécurité
- [ ] Phase 3 : gestion des vulnérabilités et blocage
- [ ] Phase 4 : monitoring
- [ ] Phase 5 : dashboard et alertes (détection des anomalies par des règles)
- [ ] Phase 6 : démonstration et livrables
