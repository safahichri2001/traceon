# Journal de bord — Traceon

Ce journal note, au fil du projet, ce qui a été fait, les problèmes rencontrés et leurs solutions. Il sert de base au rapport final.

---

## 2026-12-07 — Phase 0 : préparation

### Étape 1 : vérification de l'environnement

**Fait :** vérification des outils nécessaires.

| Outil | Version |
|---|---|
| Docker / Docker Compose | 29.1.2 / v2.40.3 |
| git | 2.52.0 |
| Python | 3.11.6 |
| make | GNU Make 4.4.1 |
| k6 | v2.4.0 |
| GitHub CLI (gh) | 2.106.1 |

Machine : 32 Go de RAM (Docker Desktop en utilise jusqu'à 15,5 Go), environ 42 Go libres sur le disque.

**Problèmes et solutions :**
- Espace disque insuffisant au départ (12,8 Go libres). Solution : suppression de caches, de fichiers en double et d'applications inutiles.
- Docker Desktop n'était pas lancé : la commande `docker` répondait, mais pas le moteur. Solution : démarrer Docker Desktop, puis valider avec `docker run hello-world`.
- `winget install k6` est resté bloqué plus de 10 minutes sans lancer l'installateur. Solution : installation de k6 et de gh avec Chocolatey (`choco install k6 gh -y`).

### Étape 2 : création du dépôt

**Fait :** initialisation du dépôt git (branche `main`), création de la structure des dossiers, du `Makefile`, du `.gitignore`, du `.gitattributes`, du `.env.example`, du `README.md`, de ce journal et du script `scripts/verify_phase0.sh`.

**Décisions :**
- Fins de ligne forcées en LF (`.gitattributes`) : les scripts et configurations seront lus par des conteneurs Linux et par le runner GitHub (Ubuntu).
- `.env` ignoré par git ; seul `.env.example`, avec des valeurs factices, est versionné.
- Le cahier des charges reste en local et n'est pas publié sur le dépôt public.

### Étape 3 : publication sur GitHub

**Fait :** création du dépôt public `safahichri2001/traceon` (vide, sans README ni licence, pour éviter un conflit avec le premier commit local), ajout du remote `origin`, puis `git push -u origin main`. L'authentification passe par le Git Credential Manager, installé avec Git pour Windows.

**Résultat :** `scripts/verify_phase0.sh` donne **28 OK, 0 ÉCHEC**. La Phase 0 est terminée.

---

## 2026-12-08 — Phase 1 : le Webmail

### Étape 1 : comprendre Roundcube, choisir les composants

**Fait :** explication du fonctionnement de Roundcube. C'est une interface web en PHP : elle lit les mails en IMAP, les envoie en SMTP et garde ses sessions dans une base de données.

**Décisions** (justifiées dans `docs/architecture.md`) :
- serveur mail de test : **GreenMail** (SMTP + IMAP en un conteneur) ;
- base de données : **PostgreSQL** dans un conteneur séparé.

### Étape 2 : docker compose du Webmail

**Fait :**
- `infra/docker-compose.yml` avec 4 services : `greenmail`, `db`, `roundcube` et `nginx` (en image `-otel`, déjà prête pour les traces de la Phase 4) ;
- `infra/nginx/default.conf` pour le reverse proxy ;
- `app/config/traceon.inc.php` pour forcer le SMTP authentifié ;
- 3 variables ajoutées à `.env.example` ;
- `scripts/verify_phase1.sh`.

**À savoir :** GreenMail garde les mails **en mémoire**. Ils sont **perdus à chaque redémarrage** du conteneur (les comptes, eux, sont recréés depuis la configuration).

**Problèmes et solutions :**
- **Impossible de télécharger les images** (`TLS handshake timeout` vers Docker Hub), alors que Docker Hub répondait depuis Windows. Cause : le routeur Wi-Fi distribue des adresses IPv6, mais l'IPv6 ne fonctionne pas vers Internet (Docker Hub répond en 0,4 s en IPv4, aucune réponse en IPv6). Le proxy de Docker Desktop tentait l'IPv6 et restait bloqué.
  - Solution : désactivation de l'IPv6 sur la carte Wi-Fi (`Disable-NetAdapterBinding -Name "Wi-Fi" -ComponentID ms_tcpip6`, en administrateur, réversible avec `Enable-NetAdapterBinding`).
- **L'image GreenMail désactive l'authentification par défaut** (`-Dgreenmail.auth.disabled`). Solution : redéfinir toutes les options (`GREENMAIL_OPTS`) pour ne déclarer qu'alice et bob, avec vérification des mots de passe.
- **GreenMail crée un compte à la réception d'un mail pour une adresse inconnue** (mot de passe = l'adresse). Aucune option ne le désactive en 2.1.3. Découvert par un test de `verify_phase1.sh` (17 OK, 1 ÉCHEC), puis confirmé dans les logs. On a aussi constaté que le SMTP sans authentification était accepté et que l'API d'administration était joignable depuis les autres conteneurs.
  - Solution :
    - réseau interne `mail-net` réservé à Roundcube et GreenMail ;
    - aucun port GreenMail publié ;
    - API limitée à 127.0.0.1 ;
    - SMTP authentifié par Roundcube.

    Détails et risque résiduel dans `docs/architecture.md`.
- **Envoi SMTP authentifié par Roundcube** : prouvé en activant ponctuellement `smtp_debug`. Le journal montre `AUTH LOGIN`, puis `235 Authentication Succeeded`, puis `MAIL FROM:<alice@traceon.local>`, avec le mot de passe masqué. `smtp_debug` a été remis à `false`.
- **Git Bash convertit les chemins `/var/...`** en chemins Windows avant de les passer à `docker exec`. Solution : `export MSYS_NO_PATHCONV=1` dans le script (sans effet sous Linux).
- Le mot de passe PostgreSQL du `.env` local s'est affiché dans une sortie de diagnostic. Il a été régénéré et la base recréée (`down -v`). Il n'avait jamais été commité.

**Résultat :** `scripts/verify_phase1.sh` donne **29 OK, 0 ÉCHEC**. Une contre-épreuve confirme que les tests de blocage sont fiables : depuis Nginx, la même commande `nc` réussit vers Roundcube et échoue vers GreenMail.

### Étape 3 : le plugin `traceon_demo` (« Notes de contact »)

**Contrôles avant publication** (sortie réelle) :
- `git log --all -- .env` ne renvoie rien ;
- aucun des mots de passe du `.env` n'apparaît dans `git log --all -p`.

Le mot de passe Grafana du `.env`, encore à la valeur factice `change-me`, a été remplacé par une valeur aléatoire. Les 3 commits de l'étape 2 ont ensuite été poussés.

**Fait :**
- plugin dans `app/plugins/traceon_demo/` : ajout d'une note sur un contact et recherche dans ses notes ;
- table `traceon_contact_notes` créée par le plugin ;
- interface passée en français (`language = fr_FR`) ;
- 16 tests ajoutés à `verify_phase1.sh`.

**Protections** (détail dans `docs/architecture.md` § 2) :
- P1 : requêtes paramétrées ;
- P2 : filtrage à l'entrée et échappement `rcube::Q()` à la sortie ;
- P3 : POST et jeton CSRF ;
- P4 : filtrage sur `user_id`.

**Problèmes et solutions :**
- `rcube_db::limitquery()` ne « déplie » pas un tableau de paramètres, contrairement à `query()`. Solution : l'appeler avec `...$params`. Repéré en lisant le code de Roundcube avant d'écrire le plugin.
- Premier passage des tests : **39 OK, 6 ÉCHEC**. Il s'agissait de suppositions fausses dans les tests, pas de failles :
  - **XSS** : Roundcube retire les balises dès la lecture (`get_input_string` applique `strip_tags`), donc `<script>` n'atteignait jamais l'affichage. Les deux couches (entrée et sortie) sont désormais testées séparément ; pour la sortie, une note HTML est insérée directement en base.
  - **CSRF** : les requêtes étaient bien refusées (page « Échec de vérification de la demande », 0 ligne en base, log `Request security check failed`), mais la page d'erreur de Roundcube répond `200`. Les tests vérifient maintenant le refus et l'absence d'enregistrement, et le plugin renvoie un vrai `403` quand c'est lui qui refuse.
  - Le formulaire contenait bien le jeton, mais un saut de ligne coupait la détection par `grep`.
- Les notes de test s'accumulent dans les comptes d'alice et de bob à chaque exécution du script (marqueur horodaté). C'est sans conséquence, et la commande `down -v` remet la base à zéro.

**Résultat :** base recréée à vide, puis `scripts/verify_phase1.sh` donne **46 OK, 0 ÉCHEC**. **La Phase 1 est terminée.**

---

## 2026-12-08 — Phase 2 : pipeline de sécurité

### Décisions préalables
- **DAST authentifié** avec l'option « cookie de session ». Un script se connecte en tant qu'alice, puis transmet les cookies Roundcube à ZAP (`ZAP_AUTH_HEADER` et `ZAP_AUTH_HEADER_VALUE`).
- **Scans** : scan **actif** limité à la page Notes sur `main` et `vuln/*`, **baseline** sur les autres PR.
- **ZAP** doit reconnaître `_token` comme jeton anti-CSRF.
- **Trivy** : rapports séparés pour « notre code et nos dépendances (`app/`) » et pour « l'image de base » (`--ignore-unfixed`).
- **5 branches vulnérables** : `vuln/xss`, `vuln/sqli`, `vuln/csrf`, `vuln/secret` et `vuln/dependency`.

### Étape 1 : les branches vulnérables

**Fait :** chaque branche correspond à `main` plus **un seul commit** de faille, dans le plugin uniquement, commenté `TRACEON-DEMO: faille volontaire`.

| Branche | Faille | Protection retirée |
|---|---|---|
| `vuln/xss` | Terme recherché réaffiché sans `rcube::Q()`, filtre d'entrée désactivé (`$allow_html = true`) | P2 |
| `vuln/sqli` | Terme collé dans la requête SQL au lieu d'un paramètre `?` | P1 |
| `vuln/csrf` | Enregistrement accepté en GET, sans vérification du jeton ; formulaire en GET sans `_token` | P3 |
| `vuln/secret` | Clé d'API (fictive) écrite en dur dans le code | (secret) |
| `vuln/dependency` | `composer.json` et `composer.lock` avec `phpmailer/phpmailer` 6.4.0 : CVE-2020-36326 (critique), CVE-2021-34551 et CVE-2021-3603 (hautes), vérifiées dans la base OSV | (dépendance) |

**Contre-épreuve** (`verify_phase1.sh` exécuté sur chaque branche) :

| Branche | Résultat | Tests en échec |
|---|---|---|
| `main` | 46 OK, 0 ÉCHEC | aucun |
| `vuln/xss` | 45 OK, 1 ÉCHEC | [P2] terme réaffiché échappé |
| `vuln/sqli` | 45 OK, 1 ÉCHEC | [P1] `' OR '1'='1` sans effet |
| `vuln/csrf` | 44 OK, 2 ÉCHEC | [P3] formulaire avec jeton, [P3] GET refusé |
| `vuln/secret` | 46 OK, 0 ÉCHEC | aucun (invisible au fonctionnement : c'est le rôle de Gitleaks) |

Impact démontré sur `vuln/sqli` : la recherche `x') OR 1=1 --` affiche à alice les notes de bob. Sur `main`, la même recherche ne donne aucun résultat.

**Problèmes et solutions :**
- Sur `vuln/csrf`, la contre-épreuve donnait d'abord 7 échecs. Le script lisait le jeton dans le formulaire du plugin, qui n'en contient plus ; ses POST étaient alors rejetés par le cœur de Roundcube. Correction : le jeton est lu dans la configuration JavaScript de la page (`request_token`). Les branches ont été rebasées sur ce correctif.
- **Le cœur de Roundcube vérifie le jeton de tout POST, mais pas des GET.** `vuln/csrf` reproduit donc l'erreur classique : une action qui modifie des données en GET.
- **Avast intercepte le HTTPS** (Web Shield, certificats re-signés par « Avast Web/Mail Shield Root »). Windows fait confiance à cette autorité, mais pas les conteneurs : `composer` échoue avec `unable to get local issuer certificate`. GitHub Actions n'est pas concerné.
  - Solution : désactivation de « l'analyse HTTPS » dans l'Agent Web d'Avast.
  - Vérification : depuis un conteneur, le certificat de packagist.org est désormais émis par Let's Encrypt (CN=YR1, racine ISRG), et `curl` le valide (`ssl_verify=0`, HTTP 200). L'option « Analyser le trafic web des applications peu communes » n'a pas eu besoin d'être décochée.
- **Composer 2.9 refuse d'installer une version vulnérable** (`audit.block-insecure`, 10 avis de sécurité sur PHPMailer 6.4.0). C'est une protection de la chaîne d'approvisionnement. Pour la démonstration, elle est désactivée dans le `composer.json` de `vuln/dependency` ; ce choix fait partie de la faille et il est documenté dans le fichier.
- `composer update --no-install` génère seulement le `composer.lock`, sans dossier `vendor/` : Trivy n'a besoin que du lock.

**Vérification de `vuln/dependency`** avec Trivy 0.77.0 (`trivy fs app/`, sortie réelle) :

| Fichier | Paquet | CVE | Sévérité | Corrigée en |
|---|---|---|---|---|
| `plugins/traceon_demo/composer.lock` | phpmailer/phpmailer v6.4.0 | CVE-2020-36326 | CRITICAL | 6.4.1 |
| idem | idem | CVE-2021-34551 | HIGH | 6.5.0 |
| idem | idem | CVE-2021-3603 | HIGH | 6.5.0 |

`verify_phase1.sh` sur `vuln/dependency` donne 46 OK, 0 ÉCHEC : la dépendance déclarée ne change pas le fonctionnement. **Les 5 branches sont prêtes.**

### Décision de périmètre : retrait de la partie IA

**Décidé :** la partie IA (Isolation Forest et score `traceon_anomaly_score`) est retirée du projet.

**Pourquoi :**
- elle n'est pas exigée par le cahier des charges ;
- elle ajoutait un service, un modèle à entraîner et une phase entière ;
- une règle d'alerte est plus simple à expliquer et à vérifier qu'un score d'anomalie.

**Exigence couverte autrement :** « détecter les anomalies et générer des alertes » passe par des **règles d'alerte Grafana** (Phase 5) :
- latence p95 élevée ;
- taux d'erreurs 5xx ;
- CPU élevé, RAM élevée ;
- rafale d'échecs de connexion (HTTP 401 dans les logs Nginx, dans Loki) pour le brute force.

Seuils calibrés sur un trafic normal mesuré avec k6. Le dashboard aura une rangée « Anomalies et incidents » à la place de la rangée « IA ». Détails dans `docs/architecture.md` § 0.

**Conséquences :**
- les phases passent de 0-7 à **0-6** (l'ancienne Phase 5 « IA » disparaît, les suivantes sont renumérotées) ;
- le script de brute force contrôlé est rattaché à la Phase 4 (monitoring) ;
- le dossier `ai/` est supprimé, et `verify_phase0.sh` ne le vérifie plus.

### Étape 2 : le scan DAST ZAP en local

**Fait :** `security/zap/zap_scan.sh active|baseline` (connexion d'alice, réinitialisation des notes, ZAP 2.17.1 dans `traceon_app-net`, résumé par niveau de risque). Détails du fonctionnement : `docs/architecture.md` § 3.

**Mesures réelles** (images à jour, notes réinitialisées avant chaque scan) :

| Scan | Durée | Requêtes vers Notes | POST d'enregistrement | Alertes High |
|---|---|---|---|---|
| Baseline `main` | 16-17 s | 3 | — | 0 |
| Actif `main` | 3 min 13 s | 2 314 | 441 acceptés (302), 9 rejets CSRF | 0 (2 Medium, 2 Low) |
| Actif `vuln/xss` | 3 min 10 s | 2 250 | 441 acceptés (302), 9 rejets CSRF | **XSS Reflected (40012)** sur `_search`, **XSS DOM (40026)** |
| Actif `vuln/sqli` (première version) | 3 min 25 s | 2 300 | — | **0 : faux négatif** |
| Actif `vuln/sqli` (avec affichage des erreurs SQL) | 3 min 23 s | 2 301 | 441 acceptés (302), 9 rejets CSRF | **SQL Injection - PostgreSQL (40018)**, attaque `'(`, preuve `syntax error at or near` |

**Preuve que ZAP reconnaît `_token` :** pendant le scan actif, 441 POST sont acceptés (302, donc jeton valide) contre 9 rejetés. Si ZAP ne gérait pas le jeton, presque tous les POST seraient rejetés.

**Faux négatif SQLi (gardé pour le tableau « faille × outil ») :**
- la première version de `vuln/sqli` colle bien le terme dans le SQL, mais l'erreur PostgreSQL n'est jamais affichée et la condition `ILIKE` est entre parenthèses : les charges de ZAP (`' OR '1'='1`, `AND 1=1`/`AND 1=2`, attente) ne produisent ni message d'erreur ni différence de réponse exploitable ;
- ZAP n'a donc rien trouvé, alors que l'injection existe (prouvée à l'étape 1 par `x') OR 1=1 --`) ;
- décision : la branche affiche désormais aussi les erreurs SQL (seconde faille, CWE-209, commentée « erreur 2/2 »). ZAP la détecte alors par message d'erreur (40018) ;
- **leçon :** un DAST ne voit que ce que l'application laisse paraître ; le SAST (Semgrep) voit le code. Les deux sont complémentaires.

**Alertes High 20020 et mise à jour des images :**
- le premier scan actif sur `main` a levé 2 alertes High, règle 20020 (« composant vulnérable ») : PHP 8.4.15 (`X-Powered-By`) et nginx 1.27.3 (`Server`). C'étaient de vraies versions avec des CVE corrigées depuis : mes images n'étaient pas à jour ;
- correction : dernier correctif de chaque branche (Roundcube 1.6.22, nginx 1.30.8, PostgreSQL 16.16, GreenMail 2.1.17) ;
- mesure 1, versions encore visibles : **0 High** (la mise à jour seule corrige) ;
- mesure 2, avec `server_tokens off` et `expose_php = Off` : 0 High, et les alertes « fuite de version » (10036, 10037) disparaissent aussi ;
- `verify_phase1.sh` : **48 OK, 0 ÉCHEC** après la mise à jour.

**Problèmes et solutions :**
- **Spider à 0 URL** : un contexte ZAP ignore les paramètres de l'URL (`?_task=notes`). Remplacé par un job `requestor` qui envoie les 3 requêtes de la page Notes.
- **POST sans `Content-Type`** : PHP laissait `$_POST` vide, donc la vérification du jeton était sautée. En-tête ajouté dans le plan.
- **`MSYS_NO_PATHCONV` global** : cassait `curl -o /dev/null` sous Git Bash (code 23). Limité à la commande `docker run`.
- **Mots de passe dans les logs GreenMail** : l'image affichait sa ligne de commande (`-Dgreenmail.users=alice:<mot de passe>`). Corrigé par un `entrypoint` sans `echo`, et un test vérifie qu'aucun mot de passe n'apparaît dans les logs. Un affichage de débogage de ma part (`bash -x`) a aussi montré le mot de passe d'alice : **rotation** faite, et vérification que l'ancien n'apparaît plus ni dans le dépôt, ni dans l'historique git, ni dans les rapports, ni dans les logs.
- **Tests dépendants de ce que ZAP laisse en base** (≈ 440 notes créées par scan) : `scripts/reset_notes.sh` vide la table et recrée 4 notes de test (3 pour alice, 1 pour bob). Il est appelé par `zap_scan.sh` avant chaque scan et par `verify_phase1.sh` ; il le sera aussi par `demo.sh` (Phase 6).

**Ajout au plan (Phase 5) :** annotation Grafana à chaque exécution de la pipeline (commit, branche, décision, nombre de vulnérabilités) sur les graphes de latence, d'erreurs, de CPU et de RAM ; panneau de logs Loki filtré sur la page Notes.

### Étape 3 : Gitleaks, Semgrep et Trivy en local

**Gitleaks 8.30.1** (`zricethezav/gitleaks:v8.30.1`) :
- `vuln/secret` : **1 fuite**, règle **`generic-api-key`** (« Detected a Generic API Key »), `traceon_demo.php` ligne 29, entropie 5,13, code de sortie 1. Même résultat en mode historique git (`main..vuln/secret`). Sur `main` : 0 fuite ;
- **faux positif trouvé dans l'historique de `main`** : règle `curl-auth-user` sur le test « mauvais mot de passe refusé » de `verify_phase1.sh` (`curl -u "$ALICE:mauvais-mot-de-passe"`, valeur volontairement fausse). Correction : la valeur passe par une variable (`$wrong`), le fichier actuel n'est plus signalé ; l'ancienne version (commit `b877f4e`) est listée dans `.gitleaksignore` avec sa justification. Historique complet de `main` ensuite : 0 fuite ;
- `.env` et `reports/` sont signalés en mode « dossier », mais ils sont ignorés par git : jamais commités, jamais analysés en CI.

**Push protection de GitHub** (documentation officielle lue) : le dépôt est public, la « push protection for users » est donc active par défaut. Elle bloque les jetons des fournisseurs partenaires (Stripe, Shippo…). Aucun modèle de fournisseur n'utilise le préfixe `tr_live_`. Les modèles génériques et la détection par IA ne bloquent que s'ils sont activés au niveau du dépôt (désactivés par défaut). La clé est de toute façon fictive. Si GitHub refusait quand même le push, rien ne serait publié (le refus a lieu avant l'écriture).

**Semgrep 1.188.0** :
- règles du registre (`p/php`, `p/owasp-top-ten`) : **0 résultat sur toutes les branches, failles comprises**. Elles cherchent du PHP brut (`$_GET`, `echo`, `mysqli_query`) ; le plugin utilise l'API Roundcube ;
- règles maison `security/semgrep/traceon.yml` (4 règles, CWE-89, CWE-209, CWE-79, CWE-352) :

| Branche | Résultat |
|---|---|
| `main` | 0 |
| `vuln/xss` | ERROR `traceon-xss-input-html-allowed` (ligne 231, `$allow_html = true`) |
| `vuln/sqli` | ERROR `traceon-sql-injection` (ligne 181) + WARNING `traceon-sql-error-disclosure` (ligne 206) |
| `vuln/csrf` | WARNING `traceon-csrf-write-without-token-check` (ligne 107) |
| `vuln/secret`, `vuln/dependency` | 0 (pas le rôle de Semgrep) |

- limite : pour `vuln/xss`, Semgrep détecte le filtre d'entrée désactivé, pas l'oubli de `rcube::Q()` à l'affichage (le terme passe d'une méthode à l'autre ; l'analyse de flux de la version gratuite reste dans une seule fonction).

**Trivy 0.77.0**, deux rapports séparés :

| Rapport | `main` | `vuln/dependency` |
|---|---|---|
| `app/` (notre code et nos dépendances) | 0 | CRITICAL CVE-2020-36326, HIGH CVE-2021-34551, HIGH CVE-2021-3603 (phpmailer 6.4.0) |

| Image de base (`--ignore-unfixed`) | CRITICAL | HIGH | MEDIUM | LOW |
|---|---|---|---|---|
| `roundcube/roundcubemail:1.6.22-apache` (Debian 13.8) | 2 | 159 | 839 | 158 |
| `nginx:1.30.8-alpine-otel` (Alpine 3.24.4) | 0 | 13 | 11 | 9 |

- Roundcube : les 161 CRITICAL/HIGH concernent **toutes** `linux-libc-dev`, les en-têtes du noyau Linux. Un conteneur utilise le noyau de l'hôte : ce paquet n'est pas exécuté ;
- nginx : busybox, OpenSSL (`libssl3`, `libcrypto3`) et libxml2, avec un correctif Alpine disponible ;
- la politique pour l'image (bloquer, avertir, exceptions justifiées) sera décidée en Phase 3.

### Étape 4 : workflow GitHub Actions

**Fait :** `.github/workflows/security.yml`, déclenché sur chaque push et chaque Pull Request (EF-01).
Jobs en chaîne : `1. Gitleaks` → `2. Semgrep` → `3. Trivy (app/ et images)` → `4. Build, déploiement en test et ZAP` → `5. Rapport et décision`.
Les scanners produisent leurs rapports JSON (artefacts) sans échouer ; le job 5 fusionne et décide (Phase 3). Le `.env` de la CI est généré avec des mots de passe aléatoires (`openssl rand`) : aucun secret GitHub n'est nécessaire. ZAP : actif sur `main` et `vuln/*`, baseline sur les PR.

**Problèmes et solutions :**
- première exécution : `main` bloquée par un secret. Avec `fetch-depth: 0`, le checkout récupère toutes les branches et Gitleaks lit par défaut tout (`--all`) : il voyait le commit de `vuln/secret`. Correction : `--log-opts=HEAD` (seulement la branche testée) ;
- actions passées en dernière version (`checkout@v7`, `upload-artifact@v7`, `download-artifact@v8`, `setup-python@v7`) : avertissement « Node.js 20 obsolète » supprimé ;
- push de `vuln/secret` : non bloqué par la push protection de GitHub, comme prévu.

### Étape 5 : résultats sur GitHub et tableau « faille × outil »

Exécutions réelles (durée d'une exécution complète : **environ 5 min 30**) :

| Branche | Conclusion GitHub | Décision | Constats (hors images de base) |
|---|---|---|---|
| `main` | ✅ succès | warn | 8 (alertes ZAP moyennes ou basses : CSP, en-têtes) |
| `vuln/xss` | ❌ échec | **block** | 11 |
| `vuln/sqli` | ❌ échec | **block** | 11 |
| `vuln/secret` | ❌ échec | **block** | 9 |
| `vuln/dependency` | ❌ échec | **block** | 11 |
| `vuln/csrf` | ✅ succès | warn | 9 |

**Tableau « faille × outil »** (sévérité normalisée ; mesures locales, confirmées par les décomptes de la CI) :

| Faille (branche) | Semgrep (SAST) | Trivy (SCA) | Gitleaks (secrets) | ZAP (DAST) | Décision |
|---|---|---|---|---|---|
| XSS réfléchi (`vuln/xss`) | **haute** : `traceon-xss-input-html-allowed` | — (1) | — (1) | **haute** : XSS Reflected 40012 et XSS DOM 40026 | block |
| Injection SQL (`vuln/sqli`) | **haute** : `traceon-sql-injection` ; moyenne : `traceon-sql-error-disclosure` | — (1) | — (1) | **haute** : SQL Injection PostgreSQL 40018 (2) | block |
| CSRF (`vuln/csrf`) | moyenne : `traceon-csrf-write-without-token-check` | — (1) | — (1) | — (3) | warn |
| Secret en dur (`vuln/secret`) | — (4) | — (1) | **secret** : `generic-api-key` | — (5) | block |
| Dépendance vulnérable (`vuln/dependency`) | — (4) | **critique** CVE-2020-36326, **hautes** CVE-2021-34551, CVE-2021-3603 | — (1) | — (5) | block |

Explication des cases vides :
1. hors du périmètre de l'outil : Trivy cherche des CVE dans des dépendances, Gitleaks des secrets ;
2. **faux négatif d'abord** : tant que la page n'affichait pas l'erreur SQL, ZAP ne trouvait pas l'injection (aucun message d'erreur, aucune différence de réponse exploitable). Il l'a trouvée une fois l'erreur affichée ;
3. **CSRF mal détecté par le DAST** : sur `vuln/csrf`, ZAP n'a levé aucune alerte de plus que sur `main` (9 constats = 8 de `main` + 1 Semgrep). Son scan actif n'attaque pas le CSRF (il faudrait une page piégée sur un autre site), et sa règle passive n'a rien signalé ici. Pour un outil extérieur, une requête GET qui modifie des données ressemble à une simple lecture. Faille détectée seulement par Semgrep, qui lit le code ;
4. les règles Semgrep du projet visent les failles de code (injection, XSS, CSRF), pas les secrets ni les versions ;
5. invisible depuis l'extérieur : une clé dans le code PHP ou une bibliothèque déclarée n'apparaît pas dans les réponses HTTP.

**Leçon :** aucun outil ne voit tout ; c'est leur combinaison qui couvre les 5 failles.

## 2026-12-08 — Phase 3 : gestion des vulnérabilités et blocage

**Fait :**
- `security/policy.yaml` : bloquer si critique ou haute, ou si secret ; avertir si moyenne ; les images de base (`trivy-image`) ne peuvent qu'avertir ;
- `security/aggregate.py` : lit les 5 formats (Gitleaks, Semgrep, Trivy app/ et image, ZAP), normalise (outil, source, sévérité, règle, emplacement), décide, écrit `security-report.md`, `decision.json` et `traceon_security.prom` (métriques Prometheus) ; code de sortie 1 si « block » ;
- `security/tests/test_aggregate.py` : **8 tests pytest, tous réussis** (un par cas : rien, SAST haute, SAST moyenne, secret, dépendance critique, image de base, ZAP haute et moyenne, sorties).

**Décision sur l'image de base (choix de l'utilisatrice, recommandation suivie) :** avertir seulement. Les 161 CRITICAL/HIGH de l'image Roundcube concernent toutes `linux-libc-dev`, jamais exécuté ; ce ne sont pas nos images ; bloquer rendrait `main` toujours rouge.

**Résultat :** `vuln/xss` bloquée, `main` (version corrigée) passe. `verify_phase3.sh` : 10 OK.

**Problème :** sous Windows, Python écrivait le `.prom` avec des fins de ligne CRLF, refusées par node-exporter (« unknown metric type »). Correction : écriture forcée en LF.

## 2026-12-08 — Phase 4 : monitoring

**Fait :** 8 services de supervision ajoutés au compose, sur un réseau `mon-net` :

| Service | Image | Rôle |
|---|---|---|
| Prometheus | `prom/prometheus:v3.16.0` | base de métriques (EF-08, EF-09) |
| node-exporter | `prom/node-exporter:v1.13.1` | CPU, RAM de la machine ; lit aussi `reports/metrics/*.prom` (résultat de la pipeline) |
| cAdvisor | `ghcr.io/google/cadvisor:0.61.1` | CPU, RAM par conteneur |
| nginx-prometheus-exporter | `nginx/nginx-prometheus-exporter:1.5.4` | connexions Nginx (`stub_status`) |
| Loki | `grafana/loki:3.7.11` | base de logs (EF-10) |
| Alloy | `grafana/alloy:v1.22.0` | agent : logs des conteneurs vers Loki, et métriques tirées des logs Nginx |
| Tempo | `grafana/tempo:2.10.10` | base de traces (EF-09) ; 2.10 plutôt que 3.x, dont l'architecture a changé |
| Grafana | `grafana/grafana:13.3.3` | sources de données provisionnées |

- **Traces sans instrumentation PHP :** le module OpenTelemetry de l'image `nginx:1.30.8-alpine-otel` (chargé par `infra/nginx/nginx.conf`) crée une trace par requête et l'envoie à Tempo.
- **Temps de réponse et codes HTTP :** les logs Nginx gardent le format habituel, avec deux champs en plus (`rt=` temps de réponse, `trace=` identifiant de trace). Alloy en tire un histogramme `traceon_nginx_http_request_duration_seconds` et un compteur par code HTTP, lus par Prometheus. Dans Grafana, `trace=` d'un log ouvre la trace.
- **k6** (`load-tests/k6-scenario.js`) : connexion, lecture de la boîte, page Notes, envoi d'un mail ; profils « normale » (5 utilisatrices) et « forte » (40).
- **Brute force contrôlé** (`load-tests/bruteforce.sh`) : cible codée en dur sur `127.0.0.1:8080`, mots de passe faux par construction.

**Mesures réelles :**
- trafic normal : 100 % des vérifications réussies, p95 côté client 314 ms, 0 % d'erreurs ;
- charge forte : 13 121 vérifications sur 13 121 réussies, 0 % d'erreurs ;
- brute force : 30 essais → 30 HTTP 401, et 30 lignes trouvées dans Loki.

**Problèmes et solutions :**
- k6 vidait les cookies à chaque itération : alice était déconnectée et la moitié des requêtes tombaient sur la page de connexion, **tout en répondant 200**. Correction : `noCookiesReset`, et une vérification sur le contenu de la page Notes (pas seulement le code 200) ;
- **le brute force bloque aussi la vraie alice** : pendant la minute qui suit, Roundcube refuse même ses bons mots de passe (protection `login_rate_limit`). k6 et le brute force doivent donc être lancés l'un après l'autre (c'est l'ordre de `demo.sh`).

`verify_phase4.sh` : **22 OK**.

## 2026-12-08 — Phase 5 : dashboard et alertes

**Fait :**
- dashboard `infra/grafana/dashboards/traceon.json` (provisionné, non modifiable dans l'interface) :
  - **Sécurité** : décision de la dernière pipeline, vulnérabilités par sévérité et par outil, échecs de connexion (401) par minute, **logs de la page Notes** (Loki, `_task=notes`) ;
  - **Performance** : temps de réponse p50/p95, requêtes par code HTTP, CPU et RAM de la machine, CPU et RAM par conteneur ;
  - **Anomalies et incidents** : liste des alertes, taux de 5xx, connexions actives ;
- **corrélation sécurité ↔ exécution** : `scripts/pipeline_annotations.py` crée une annotation par exécution de la pipeline (commit, branche, décision, nombre de vulnérabilités), lue dans l'API GitHub ; `pipeline_local.sh` annote aussi les exécutions locales. Le dashboard les affiche sur tous les graphes ;
- 5 règles provisionnées (`infra/grafana/provisioning/alerting/alerting.yml`), **seuils calibrés sur les mesures** :

| Règle | Mesure normale | Mesure en charge forte | Seuil |
|---|---|---|---|
| CPU élevé | 5 à 7 % | 36 à 45 % | > 30 % pendant 1 min |
| Latence p95 | 0,05 à 0,45 s | 0,47 s | > 1 s pendant 1 min |
| Erreurs 5xx | 0 % | 0 % | > 5 % pendant 1 min |
| RAM élevée | ~40 % | ~42 % | > 80 % pendant 2 min |
| Brute force | 0 | 30 à 40 par minute | > 10 échecs (401) par minute |

- **canal :** mail à `alice@traceon.local`, envoyé par Grafana via GreenMail ; l'alerte se lit dans le Webmail.

**Preuve :** boîte d'alice après `make bruteforce` puis `make load-heavy` : `[FIRING:1] Rafale d'échecs de connexion (brute force)`, `[RESOLVED] …`, `[FIRING:1] CPU élevé`, `[RESOLVED] …`.

**Problèmes et solutions :**
- `unencrypted connection` : Grafana refuse d'envoyer un mot de passe SMTP en clair. Plutôt que de supprimer l'authentification, GreenMail ouvre un port **SMTPS (465)**, sur `mail-net` uniquement ; Grafana s'authentifie avec un compte dédié `alerts@traceon.local` ;
- sur le port 3465, Grafana parlait en clair à un port chiffré (`short response`) : il n'utilise le TLS direct que sur le port 465 ;
- la limite de l'API GitHub sans jeton (60 appels par heure) a été atteinte pendant les tests : `verify_phase3.sh` lit désormais les décisions dans les annotations Grafana déjà synchronisées.

`verify_phase5.sh` : **14 OK**.

## 2026-12-08 — Phase 6 : démonstration et livrables

**Fait :**
- `scripts/demo.sh` : le scénario du professeur en 10 étapes, avec une pause entre chaque, une contre-épreuve sur `main`, et `reset_notes.sh` avant le scan ZAP ;
- `scripts/pipeline_local.sh` : la même pipeline qu'en CI, exécutable en local (démo possible sans attendre GitHub) ;
- README (démarrage en 3 commandes), `docs/architecture.md` (§ 4 à 6).

**Récapitulatif des vérifications :** Phase 1 : 48 OK ; Phase 2 : 29 OK ; Phase 3 : 10 OK ; Phase 4 : 22 OK ; Phase 5 : 14 OK.

## 2026-12-08 — Compléments après relecture du cahier des charges

Relecture point par point du cahier des charges : trois écarts trouvés et corrigés.

1. **Containerisation (bloc 1, « déployer l'application »)**
   - Avant : l'image officielle de Roundcube, avec notre plugin **monté** comme un dossier.
   - Maintenant : `app/Dockerfile` construit l'image `traceon-webmail` (Roundcube 1.6.22 + plugin `traceon_demo` + configuration Traceon), et Roundcube tourne sans aucun montage.
   - En CI, le job 3 construit cette image et Trivy l'analyse (`trivy-image-traceon-webmail.json`) ; le job 4 la déploie.
   - `make up` reconstruit l'image (`--build`).
2. **Disponibilité (livrable 5 : tableaux de bord de sécurité, disponibilité et performances)**
   - `blackbox-exporter` (`prom/blackbox-exporter:v0.30.0`) interroge la page de connexion toutes les 15 s : HTTP 200 et formulaire de connexion attendus.
   - Nouvelle rangée « Disponibilité » : état du Webmail, disponibilité en % sur la période affichée, état de chaque service collecté, temps de réponse de la sonde.
   - 6e règle « Webmail indisponible ». Test réel : Roundcube arrêté → sonde à 0 → alerte en attente après 15 s, déclenchée après 1 min → mail reçu par alice.
3. **Pull Requests (déclenchement « commits, Pull Requests et main »)**
   - Branche `fix/xss` = `vuln/xss` + commit de correction : ❌ sur la faille, ✅ après la correction.
   - Une Pull Request `fix/xss` → `main` permet de vérifier le déclenchement sur PR (ZAP en mode baseline).
   - **Cette PR ne doit pas être fusionnée** : elle ferait entrer le commit de la faille dans l'historique de `main`.
   - **Résultat (PR #1)** : commit de la faille `954880f` ❌, commit de correction `abafab6` ✅, « All checks have passed, 10 successful checks » (5 jobs déclenchés par le push + 5 par la Pull Request), « Files changed 0 » (la correction ramène exactement au code de `main`).

Vérifications après ces ajouts : Phase 1 : 48 OK ; Phase 5 : 17 OK.

## 2026-12-09 — Correctif : sessions Roundcube après recréation du conteneur

**Problème constaté :** après la recréation du conteneur `roundcube` (passage temporaire sur les branches `vuln/*` pour montrer les attaques en direct), le Webmail ouvert affichait « Erreur de serveur : Empty password » et la boîte de réception restait vide.

**Cause :** Roundcube garde le mot de passe IMAP dans la session, chiffré avec la clé `des_key`. L'image officielle génère cette clé **au hasard à chaque création du conteneur** si elle n'est pas fournie : l'ancienne session ne pouvait plus être déchiffrée.

**Correction :**
- `infra/docker-compose.yml` : `ROUNDCUBEMAIL_DES_KEY: ${ROUNDCUBE_DES_KEY:?}` (variable lue par le script de démarrage de l'image) ;
- `.env.example` : `ROUNDCUBE_DES_KEY` (24 caractères) ; le vrai `.env` reçoit une clé aléatoire (`openssl rand -hex 12`), jamais commitée ;
- `.github/workflows/security.yml` : le `.env` de test de la CI génère aussi cette clé.

**Test :** connexion d'alice, liste de la boîte (2 mails) → recréation forcée du conteneur → **même session**, liste toujours OK (2 mails, aucune erreur « Empty password »). `verify_phase1.sh` : 48 OK, 0 ÉCHEC.
