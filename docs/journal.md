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
