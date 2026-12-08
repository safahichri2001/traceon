# Architecture de Traceon

Ce document décrit l'architecture technique de Traceon et justifie les choix faits. Il est complété à chaque phase.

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
| `nginx` | `nginx:1.27.3-alpine-otel` | Point d'entrée unique, publié sur `127.0.0.1:8080`. Variante `-otel` : contient le module OpenTelemetry pour les traces (Phase 4). |
| `roundcube` | `roundcube/roundcubemail:1.6.11-apache` | Le Webmail (interface web en PHP). Ne stocke pas les mails. |
| `db` | `postgres:16.6-alpine` | Base de Roundcube : sessions, préférences, carnet d'adresses. |
| `greenmail` | `greenmail/standalone:2.1.3` | Serveur mail de test : SMTP (envoi) et IMAP (lecture). |

Comptes de test : `alice@traceon.local` et `bob@traceon.local`. Leurs mots de passe sont dans `.env`, qui n'est jamais commité.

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
| (absence de `auth.disabled`) | Le mot de passe est vérifié : un mauvais mot de passe est refusé en IMAP, en SMTP et sur le formulaire web (HTTP 401). C'est nécessaire au scénario de brute force de la Phase 5. |
| `-Dgreenmail.api.hostname=127.0.0.1` | L'API REST d'administration de GreenMail, qui permet notamment de créer des comptes, n'écoute qu'à l'intérieur de son conteneur. |

### Limite connue de GreenMail et mesures qui la neutralisent

**La limite :** quand GreenMail 2.1.3 **reçoit** un mail pour une adresse inconnue, il crée automatiquement le compte correspondant, avec **l'adresse comme mot de passe**. Le log l'a confirmé :

```
Created user login intrus@traceon.local for address intrus@traceon.local with password ***
because it didn't exist before.
```

Ce comportement est codé en dur. Sur les 36 options reconnues par la version 2.1.3 (listées depuis le jar), aucune ne le désactive. De plus, GreenMail accepte l'envoi SMTP **sans** authentification : quiconque peut lui parler en SMTP peut donc créer un compte. Seul un mauvais mot de passe *présenté* est refusé.

**Les mesures qui la neutralisent :**

1. **Segmentation réseau.** GreenMail est sur un seul réseau, `mail-net`, déclaré `internal: true` (pas de sortie vers l'extérieur). Ce réseau ne contient que Roundcube et GreenMail. Nginx, la base et les futurs services de supervision ne peuvent pas le joindre, ni par son nom ni par son IP.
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
- il ne concerne pas les scénarios de Traceon (le brute force de la Phase 5 vise le formulaire de connexion avec le compte d'alice).

**Vérification automatique :** `scripts/verify_phase1.sh`, section 2 « Segmentation réseau ».
