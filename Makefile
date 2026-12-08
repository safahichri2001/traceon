# Makefile : raccourcis du projet Traceon.
# Usage : make <cible>      Exemple : make up, make down, make verify PHASE=0

# Commande docker compose commune : fichier de l'infra + variables du .env à la racine
COMPOSE := docker compose -f infra/docker-compose.yml --env-file .env

# Phase vérifiée par "make verify" (modifiable : make verify PHASE=1)
PHASE ?= 0

# Les scripts de vérification sont en bash.
# Sous Windows on utilise Git Bash ; sous Linux (runner GitHub) le bash du système.
ifeq ($(OS),Windows_NT)
  BASH := "C:/Program Files/Git/bin/bash.exe"
else
  BASH := bash
endif

.PHONY: help up down ps logs verify load load-heavy bruteforce

help:
	@echo "Cibles disponibles :"
	@echo "  make up              demarre tous les services (docker compose)"
	@echo "  make down            arrete tous les services"
	@echo "  make ps              liste les conteneurs et leur etat"
	@echo "  make logs            affiche les logs en continu"
	@echo "  make verify PHASE=N  lance scripts/verify_phaseN.sh"
	@echo "  make load            trafic normal k6 (2 min)"
	@echo "  make load-heavy      charge forte k6 (2 min 30)"
	@echo "  make bruteforce      brute force controle du formulaire de connexion (local)"

up:
	$(COMPOSE) up -d --build

down:
	$(COMPOSE) down

ps:
	$(COMPOSE) ps

logs:
	$(COMPOSE) logs -f --tail=100

verify:
	$(BASH) scripts/verify_phase$(PHASE).sh

# Tests de charge et brute force : uniquement vers le conteneur local (127.0.0.1:8080)
load:
	$(BASH) -c 'set -a; . ./.env; k6 run -e ALICE_PASSWORD="$$ALICE_PASSWORD" load-tests/k6-scenario.js'

load-heavy:
	$(BASH) -c 'set -a; . ./.env; k6 run -e PROFILE=forte -e ALICE_PASSWORD="$$ALICE_PASSWORD" load-tests/k6-scenario.js'

bruteforce:
	$(BASH) load-tests/bruteforce.sh 40 0.5
