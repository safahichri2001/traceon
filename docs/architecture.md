# Architecture de Traceon

Ce document décrit l'architecture technique de Traceon et justifie les choix faits. Il est complété à chaque phase.

---

## 0. Choix de périmètre : détection des anomalies par des règles, sans IA

**Décision (2026-12-08) :** la partie IA prévue au départ est **retirée**. Il s'agissait d'un service Python qui calculait un score d'anomalie avec un modèle Isolation Forest, entraîné sur les métriques Prometheus.

**Pourquoi :**
- **Elle n'est pas exigée par le cahier des charges.** L'exigence est de *détecter les anomalies et générer des alertes* (EF-11, EF-12), sans imposer de méthode.
- **Simplicité.** Elle supprime un service, un modèle à entraîner et à évaluer, et une phase entière du projet. Le temps gagné va aux exigences obligatoires.
- **Explicabilité.** Une règle (« plus de N échecs de connexion par minute ») se justifie et se vérifie directement. Un score d'anomalie demande d'expliquer le modèle, ses données d'entraînement et son seuil.

**Comment l'exigence reste couverte :** par des **règles d'alerte Grafana** (Phase 5), provisionnées en fichiers dans le dépôt.

| Règle | Source | Anomalie détectée |
|---|---|---|
| Latence p95 élevée | Prometheus (métriques Nginx) | Application lente : surcharge, scan, attaque |
| Taux d'erreurs 5xx | Prometheus (métriques Nginx) | Application en erreur |
| CPU élevé | Prometheus (cAdvisor, node-exporter) | Saturation du processeur |
| RAM élevée | Prometheus (cAdvisor, node-exporter) | Saturation de la mémoire |
| Rafale d'échecs de connexion | Loki (logs Nginx : POST de connexion en HTTP 401) | Brute force sur le formulaire de connexion |

Les seuils seront calibrés à partir d'un trafic **normal** mesuré avec k6 (Phase 4), pour éviter les fausses alertes. Le dashboard Grafana regroupe ces signaux dans une rangée « **Anomalies et incidents** », à côté des rangées Sécurité et Performance.

La règle « brute force » s'appuie sur un comportement vérifié en Phase 1 : Roundcube répond **HTTP 401** à chaque connexion échouée (test « mauvais mot de passe refusé (401) » de `verify_phase1.sh`), et chaque réponse passe par Nginx, dont les logs iront dans Loki.

---

## 1. Application en test : le Webmail (Phase 1)

### Vue d'ensemble

```
                     PC (127.0.0.1 uniquement)
                               │ :8080
 ┌──────────────── app-net ────┼────────────────────────────┐
 │                       ┌─────▼─────┐                      │
 │                       │   Nginx   │  reverse proxy       │
 │                       └─────┬─────┘                      │
 │                             │ HTTP                       │
 │                       ┌─────▼─────┐    SQL   ┌────────┐  │
 │                       │ Roundcube ├─────────►│ Postgre│  │
 │                       │   (PHP)   │          │  SQL   │  │
 │                       └─────┬─────┘          └────────┘  │
 └─────────────────────────────┼────────────────────────────┘
 ┌──────── mail-net (interne) ─┼────────────────────────────┐
 │                             │ IMAP (lire) / SMTP authentifié (envoyer)
 │                       ┌─────▼─────┐                      │
 │                       │ GreenMail │  aucun port publié   │
 │                       └───────────┘                      │
 └──────────────────────────────────────────────────────────┘
```

| Service | Image (version figée) | Rôle |
|---|---|---|
| `nginx` | `nginx:1.30.8-alpine-otel` | Point d'entrée unique, publié sur `127.0.0.1:8080`. Variante `-otel` : contient le module OpenTelemetry pour les traces (Phase 4). |
| `roundcube` | `traceon-webmail:local`, construite par `app/Dockerfile` depuis `roundcube/roundcubemail:1.6.22-apache` | Le Webmail (interface web en PHP), avec notre plugin et notre configuration intégrés à l'image. Ne stocke pas les mails. |
| `db` | `postgres:16.16-alpine` | Base de Roundcube : sessions, préférences, carnet d'adresses. |
| `greenmail` | `greenmail/standalone:2.1.17` | Serveur mail de test : SMTP (envoi) et IMAP (lecture). |

Comptes de test : `alice@traceon.local` et `bob@traceon.local`. Leurs mots de passe sont dans `.env`, qui n'est jamais commité.

### Versions des images : derniers correctifs et versions masquées

Chaque image reste figée (jamais `latest`), mais sur le **dernier correctif de sa branche** (même version majeure et mineure, donc pas de changement de comportement attendu). Raison : le scan ZAP a levé 2 alertes **High, règle 20020** (« composant dans une version vulnérable ») sur PHP et nginx, d'après les en-têtes `X-Powered-By` et `Server`. Ces versions avaient réellement des CVE corrigées depuis : la vraie correction est la mise à jour.

**Défense en profondeur :** les versions ne sont plus annoncées.

| Fichier | Réglage | Effet |
|---|---|---|
| `infra/nginx/default.conf` | `server_tokens off;` | L'en-tête `Server` vaut `nginx`, sans numéro. |
| `app/config/php-traceon.ini` (monté dans `conf.d/zz-traceon.ini`) | `expose_php = Off` | Plus d'en-tête `X-Powered-By: PHP/…`. |

Le masquage seul ne corrige rien : il retire seulement une information utile à un attaquant. C'est pourquoi la preuve a été faite en deux mesures (journal, Phase 2 étape 2) : d'abord versions visibles après mise à jour (0 High), puis masquage.

### Mots de passe hors des logs

L'image GreenMail affiche au démarrage sa ligne de commande complète, qui contient `-Dgreenmail.users=alice:<mot de passe>,…`. Traceon remplace donc son point d'entrée :

```yaml
entrypoint: ["sh", "-c", "exec java $$JAVA_OPTS $$GREENMAIL_OPTS -jar /home/greenmail/greenmail-standalone.jar"]
```

Même démarrage, sans l'`echo`. `verify_phase1.sh` vérifie qu'aucun mot de passe de `.env` n'apparaît dans les logs des conteneurs.

### Choix 1 : GreenMail comme serveur mail de test

| Option | Pour | Contre |
|---|---|---|
| **GreenMail** (retenu) | Un seul conteneur SMTP + IMAP, comptes déclarés en une ligne, pas de certificat ni de DNS. Conçu pour les tests. | Mails gardés en mémoire ; création automatique de comptes (voir § Limite connue). |
| docker-mailserver (Postfix + Dovecot) | Vrai serveur, refuse strictement les adresses inconnues. | Configuration lourde (comptes, DNS, antispam à désactiver), environ 500 Mo de RAM de plus. Complexité inutile pour l'objectif. |
| Mailpit, MailHog | Très légers. | SMTP seulement, pas d'IMAP : Roundcube ne pourrait pas lire les mails. **Écartés.** |

**Justification :** Traceon a besoin d'un serveur mail pour faire fonctionner le Webmail, pas de tester un serveur mail. GreenMail donne un Webmail fonctionnel avec un minimum de configuration.

**Conséquence :** GreenMail garde les mails **en mémoire**. Ils sont perdus à chaque redémarrage du conteneur. Les comptes, déclarés dans la configuration, sont recréés à chaque démarrage. Ce n'est pas un problème pour un environnement de test : les scripts de vérification et de démonstration créent les mails dont ils ont besoin.

### Choix 2 : PostgreSQL comme base de Roundcube

| Option | Pour | Contre |
|---|---|---|
| **PostgreSQL dans un conteneur séparé** (retenu) | Architecture réaliste (application et base séparées), base supervisable en CPU et RAM (cAdvisor, Phase 4). Environ 50 Mo de RAM. | Un conteneur de plus. |
| SQLite (fichier dans le conteneur Roundcube) | Le plus simple. | Pas de vraie base visible dans l'architecture, moins représentatif d'un déploiement réel. |

Les données sont conservées dans le volume Docker `db-data`. Roundcube crée lui-même ses tables au premier démarrage.

### Sécurisation de GreenMail

**Configuration par défaut de l'image :** `GREENMAIL_OPTS` contient `-Dgreenmail.auth.disabled`. N'importe quel mot de passe est alors accepté, et un compte est créé à la première connexion. Traceon remplace **toutes** ces options :

| Option | Effet |
|---|---|
| `-Dgreenmail.setup.test.smtp` / `.imap` | Uniquement SMTP (3025) et IMAP (3143), pas de POP3 ni de variantes TLS inutiles. |
| `-Dgreenmail.users=alice:…,bob:…` | Seuls ces deux comptes existent. |
| `-Dgreenmail.users.login=email` | L'identifiant est l'adresse complète (`alice@traceon.local`). |
| (absence de `auth.disabled`) | Le mot de passe est vérifié : un mauvais mot de passe est refusé en IMAP, en SMTP et sur le formulaire web (HTTP 401). C'est nécessaire au scénario de brute force (Phases 4 et 5). |
| `-Dgreenmail.api.hostname=127.0.0.1` | L'API REST d'administration de GreenMail, qui permet notamment de créer des comptes, n'écoute qu'à l'intérieur de son conteneur. |

### Limite connue de GreenMail et mesures qui la neutralisent

**La limite :** quand GreenMail **reçoit** un mail pour une adresse inconnue, il crée automatiquement le compte correspondant, avec **l'adresse comme mot de passe**. Le log l'a confirmé :

```
Created user login intrus@traceon.local for address intrus@traceon.local with password ***
because it didn't exist before.
```

Ce comportement est codé en dur. Sur les 36 options reconnues par la version 2.1.3 (listées depuis le jar), aucune ne le désactive ; la version 2.1.17 n'en ajoute pas non plus. De plus, GreenMail accepte l'envoi SMTP **sans** authentification : quiconque peut lui parler en SMTP peut donc créer un compte. Seul un mauvais mot de passe *présenté* est refusé.

**Les mesures qui la neutralisent :**

1. **Segmentation réseau.** GreenMail est sur un seul réseau, `mail-net`, déclaré `internal: true` (pas de sortie vers l'extérieur). Ce réseau ne contient que Roundcube, GreenMail et Grafana (envoi des alertes en SMTPS authentifié, § 6). Nginx, la base et les autres services de supervision ne peuvent pas le joindre, ni par son nom ni par son IP.
2. **Aucun port publié.** SMTP et IMAP ne sont pas accessibles depuis le PC.
3. **SMTP toujours authentifié par Roundcube.** Le seul client restant, Roundcube, envoie en s'authentifiant avec l'identifiant (`%u`) et le mot de passe (`%p`) de l'utilisatrice connectée. Ce réglage est écrit explicitement dans `app/config/traceon.inc.php`. Preuve, obtenue avec le journal SMTP de Roundcube activé ponctuellement (mot de passe masqué par Roundcube) :
   ```
   Send: AUTH LOGIN
   Send: ****** [28]
   Recv: 235 2.7.0  Authentication Succeeded
   Send: MAIL FROM:<alice@traceon.local>
   ```
4. **API d'administration fermée**, y compris depuis Roundcube.

**Risque résiduel :** une utilisatrice **déjà authentifiée** sur le Webmail peut envoyer un mail à une adresse `@traceon.local` inexistante et provoquer la création de ce compte. Ce risque est accepté :
- il exige un compte valide ;
- il est propre au serveur de **test** : un vrai serveur (Postfix + Dovecot) refuserait l'adresse inconnue ;
- il ne concerne pas les scénarios de Traceon (le brute force contrôlé (Phases 4 et 5) vise le formulaire de connexion avec le compte d'alice).

**Vérification automatique :** `scripts/verify_phase1.sh`, section 2 « Segmentation réseau ».

---

## 2. Le plugin `traceon_demo` : « Notes de contact »

### Fonctionnalité

Le plugin ajoute un bouton **Notes** dans la barre de menu de Roundcube (`./?_task=notes`). L'utilisatrice connectée peut :
- ajouter une note sur un contact (adresse e-mail et texte) ;
- rechercher dans ses notes (dans l'adresse ou dans le texte). Le terme recherché est réaffiché (« Résultats pour « … » : n »).

Le code est dans `app/plugins/traceon_demo/`. Il est monté dans le conteneur Roundcube et activé par `ROUNDCUBEMAIL_PLUGINS`. **Le code de Roundcube lui-même n'est pas modifié.**

| Fichier | Rôle |
|---|---|
| `traceon_demo.php` | La logique : actions `index` (page) et `save` (enregistrement), requêtes SQL, rendu HTML |
| `skins/elastic/templates/notes.html` | Le gabarit de page (thème Elastic) |
| `skins/elastic/traceon_demo.css` | L'icône du bouton et la mise en page |
| `localization/fr_FR.inc`, `en_US.inc` | Les textes de l'interface |

### Stockage

Table `traceon_contact_notes` dans la base PostgreSQL de Roundcube. Le plugin la **crée lui-même** (`CREATE TABLE IF NOT EXISTS`) au premier affichage :

| Colonne | Type | Rôle |
|---|---|---|
| `note_id` | `SERIAL` (clé primaire) | Identifiant |
| `user_id` | `INTEGER`, clé étrangère vers `users` (`ON DELETE CASCADE`) | Propriétaire de la note |
| `contact_email` | `VARCHAR(255)` | Le contact |
| `note` | `TEXT`, `CHECK (char_length(note) <= 1000)` | Le texte |
| `created` | `TIMESTAMP WITH TIME ZONE` | Date de création |

### Les protections (version de la branche `main`)

Elles sont repérées dans le code par `[P1]` à `[P4]`. En Phase 2, les branches `vuln/sqli`, `vuln/xss` et `vuln/csrf` retireront volontairement P1, P2 et P3. Le pipeline devra alors les détecter.

| | Attaque visée | Protection | Ce que la branche `vuln/*` retirera |
|---|---|---|---|
| **P1** | Injection SQL | Requêtes **paramétrées** : `$db->query('... WHERE user_id = ? AND note ILIKE ?', $uid, $like)`. L'API `rcube_db` remplace chaque `?` par la valeur échappée (`PDO::quote`). Les jokers `%` et `_` tapés par l'utilisatrice sont neutralisés. | Le terme est collé directement dans la chaîne SQL. |
| **P2** | XSS (Cross-Site Scripting) | Deux couches. **Entrée** : `get_input_string(..., $allow_html = false)` retire les balises (`strip_tags`). **Sortie**, la couche principale : chaque texte affiché passe par `rcube::Q()` (`htmlspecialchars`), et la valeur du champ de recherche par `html_inputfield`, qui échappe aussi. | `$allow_html = true` et affichage sans `rcube::Q()`. |
| **P3** | CSRF (Cross-Site Request Forgery) | L'enregistrement n'accepte que **POST**, avec le **jeton de session** `_token` placé en champ caché du formulaire et vérifié par `check_request()`. Un GET (lien ou image piégés) est refusé avec un code 403. Le cœur de Roundcube vérifie lui aussi le jeton de tout POST. | Enregistrement accepté en GET, sans vérification du jeton. |
| **P4** | Accès aux données d'autrui (IDOR) | Chaque requête filtre sur `user_id`, lu **dans la session** et jamais dans le formulaire. | (conservée) |

Mesures complémentaires :
- validation de l'adresse e-mail (`rcube_utils::check_email`) ;
- longueur des notes (1000) et de la recherche (100) limitées ;
- schéma *Post/Redirect/Get* après l'enregistrement ;
- message de confirmation choisi dans une liste blanche (aucun texte venant de l'URL n'est affiché).

**À noter (constaté pendant les tests) :** la page d'erreur de Roundcube après un échec de jeton répond `200`, et non `403`. Le refus est réel : la page « Échec de vérification de la demande » s'affiche, rien n'est enregistré et le log indique `Request security check failed`. Quand c'est le plugin qui refuse, il force un vrai `403`.

**Vérification automatique :** `scripts/verify_phase1.sh`, section 7, avec 16 tests dont 11 ciblent P1 à P4 :
- P1 : apostrophes, `' OR '1'='1`, `DROP TABLE` ;
- P2 : XSS réfléchi, filtre d'entrée, HTML stocké ;
- P3 : jeton présent, POST sans jeton, faux jeton, GET ;
- P4 : cloisonnement entre alice et bob.

---

## 3. DAST : le scan ZAP authentifié (Phase 2)

**Outil :** OWASP ZAP (`zaproxy/zap-stable:2.17.1`), lancé par `security/zap/zap_scan.sh active|baseline`, dans le réseau `traceon_app-net` : il vise `http://nginx`, jamais Internet.

**Déroulement :**
1. le script se connecte en tant qu'alice avec `curl` et récupère le cookie de session Roundcube et le jeton `request_token` ;
2. `scripts/reset_notes.sh` remet les notes dans un état connu (3 notes d'alice, 1 de bob) ;
3. ZAP reçoit le cookie par `ZAP_AUTH_HEADER` / `ZAP_AUTH_HEADER_VALUE` (ajouté à chaque requête vers `nginx`) et le jeton par la variable `TRACEON_TOKEN`, substituée dans le plan ;
4. ZAP suit un plan *Automation Framework* (`plan-active.yaml` ou `plan-baseline.yaml`).

**Choix : pas de spider, un job `requestor`.** Toute l'application Roundcube passe par `/?_task=...`. Un contexte ZAP se définit par des expressions régulières sur l'URL **sans ses paramètres** : impossible de le limiter à la page Notes, et le spider explorait soit tout le Webmail, soit rien (0 URL). Le job `requestor` envoie exactement les 3 requêtes de la page Notes (affichage, recherche `_search`, enregistrement en POST avec `_token`), puis le scan actif attaque leurs paramètres. Résultat : environ 3 minutes au lieu d'un scan de tout Roundcube.

**Jeton anti-CSRF :** `_token` fait partie de la liste anti-CSRF par défaut de ZAP. Le POST envoie `Content-Type: application/x-www-form-urlencoded` (sans lui, PHP ne remplit pas `$_POST` et la vérification du jeton serait contournée sans que ce soit une vraie attaque).

| Mode | Utilisé pour | Contenu |
|---|---|---|
| `baseline` | autres PR | requêtes + analyse passive (en-têtes, cookies), environ 20 s |
| `active` | `main` et `vuln/*` | requêtes + scan actif (XSS, SQLi…), seuil `medium`, 20 min maximum, environ 3 min mesurées |


---

## 4. Pipeline de sécurité et décision (Phases 2 et 3)

```
 push / pull request
        │
 1. Gitleaks ──► 2. Semgrep ──► 3. build + Trivy ──► 4. docker compose + ZAP ──► 5. aggregate.py + policy.yaml
   secrets        SAST          image Traceon,      DAST authentifié           rapport, décision
                  (règles       app/ et images      (page Notes)               block → la pipeline échoue
                  maison)
```

- **Règles Semgrep maison** (`security/semgrep/traceon.yml`) : les règles du registre ne connaissent pas l'API de Roundcube (0 résultat mesuré, même sur les failles).
- **Politique** (`security/policy.yaml`) : block si critique ou haute, ou si secret ; warn si moyenne ; images de base en warn seulement.
- **Sorties** : `security-report.md` (résumé de l'exécution GitHub), `decision.json`, `traceon_security.prom` (métriques lues par Prometheus via node-exporter), annotation `traceon-decision` (lue par `scripts/pipeline_annotations.py`).
- **Même pipeline en local** : `scripts/pipeline_local.sh` (mêmes images et versions), utilisée par `demo.sh`.

## 5. Supervision (Phase 4)

```
 Nginx ──traces OTLP──────────────────────────► Tempo ─┐
   │  logs (rt=, trace=)                                │
   ▼                                                    │
 Alloy ──logs──► Loki ─────────────────────────────────┤
   └──métriques tirées des logs (latence, codes HTTP)─┐ ├──► Grafana (dashboard, alertes)
 node-exporter (CPU, RAM, résultat pipeline) ────────►│ │
 cAdvisor (CPU, RAM par conteneur) ──────────────────►│ │
 nginx-exporter (connexions) ────────────────────────►Prometheus ┘
```

| Choix | Pourquoi |
|---|---|
| Traces par le module OpenTelemetry de Nginx | Aucune instrumentation de Roundcube (PHP) ; image officielle `nginx:*-alpine-otel` |
| Latence et codes HTTP tirés des logs par Alloy | `stub_status` de Nginx ne donne ni temps de réponse ni codes ; aucun module supplémentaire à compiler |
| Alloy (et non Promtail) | Promtail est en fin de vie ; Alloy est l'agent actuel de Grafana |
| Tempo 2.10 | Configuration monolithique simple ; la 3.x a changé d'architecture |
| Réseau `mon-net` | La supervision ne voit ni la base ni GreenMail ; seul Nginx y est relié |
| Sonde blackbox-exporter | Mesure la **disponibilité** vue de l'extérieur (le Webmail répond-il ?), ce que les métriques internes ne disent pas |

**Point d'attention :** Alloy lit le socket Docker (`/var/run/docker.sock`), qui donne beaucoup de droits. Conteneur non publié, accès en lecture seule, environnement de test local.

## 6. Dashboard et alertes (Phase 5)

- **Dashboard** « Traceon » : rangées Sécurité (décision, vulnérabilités, 401, logs de la page Notes), Disponibilité (sonde du Webmail, % de disponibilité, état des services), Performance (p50/p95, codes HTTP, CPU, RAM), Anomalies et incidents (alertes, 5xx, connexions). Annotations « pipeline » sur tous les graphes.
- **6 règles** : 5 calibrées sur des mesures k6 (journal, Phase 5) — latence p95 > 1 s, 5xx > 5 %, CPU > 30 %, RAM > 80 %, plus de 10 échecs de connexion (401) par minute — et « Webmail indisponible » (sonde en échec pendant 1 min).
- **Canal** : mail à alice, envoyé par Grafana via GreenMail.
  - Grafana rejoint `mail-net` uniquement pour cela.
  - L'envoi passe par **SMTPS (port 465)** avec un compte dédié `alerts@traceon.local`, car Grafana refuse d'envoyer un mot de passe SMTP sans chiffrement.
  - `mail-net` contient donc trois services : Roundcube, GreenMail et Grafana.
