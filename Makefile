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

.PHONY: help up down ps logs verify

help:
	@echo "Cibles disponibles :"
	@echo "  make up              demarre tous les services (docker compose)"
	@echo "  make down            arrete tous les services"
	@echo "  make ps              liste les conteneurs et leur etat"
	@echo "  make logs            affiche les logs en continu"
	@echo "  make verify PHASE=N  lance scripts/verify_phaseN.sh"

up:
	$(COMPOSE) up -d

down:
	$(COMPOSE) down

ps:
	$(COMPOSE) ps

logs:
	$(COMPOSE) logs -f --tail=100

verify:
	$(BASH) scripts/verify_phase$(PHASE).sh
