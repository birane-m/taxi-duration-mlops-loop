# Commandes du projet taxi-duration-mlops-loop. À lancer depuis la racine du projet, sous Linux.
# `make help` affiche la liste des commandes.
#
# Ordre : `make up` ne demande aucune étape préalable. Le réseau docker `kind` est créé
# par `kind create cluster` : cluster-up passe donc toujours avant mlflow-up (enchaînés dans `up`).
# Les cibles s'exécutent l'une après l'autre, volontairement (.NOTPARALLEL).

SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c
.DEFAULT_GOAL := help
.NOTPARALLEL:

export PATH := $(HOME)/.local/bin:$(PATH)
export MLFLOW_DISABLE_AGENT_HINT := 1

KIND_CLUSTER := nyc-taxi
KUBE_CONTEXT := kind-$(KIND_CLUSTER)
KUBECTL := kubectl --context $(KUBE_CONTEXT)
HELM := helm --kube-context $(KUBE_CONTEXT)

IMAGE_LOCAL := localhost:5001/nyc-taxi-mlops:dev
MLFLOW_URI := http://127.0.0.1:5000
API_URL := http://127.0.0.1:30080
MONITOR_URL := http://127.0.0.1:30081
# Les commandes lancées sur l'hôte joignent MLflow en local ; ce préfixe le règle pour une commande.
TRACK := MLFLOW_TRACKING_URI=$(MLFLOW_URI)

MONTHS := 2020-01 2020-02 2020-03 2020-04 2020-05 2020-06 2020-07
TRAIN_MONTH ?= 2020-01
RETRAIN_MONTH ?= 2020-03
# Version facultative du chart kube-prometheus-stack, par exemple make monitoring-up KPS_CHART_VERSION=X.Y.Z
KPS_CHART_VERSION ?=

.PHONY: help install tools lint format test evaluate-ci \
	cluster-up cluster-down mlflow-up mlflow-down monitoring-up \
	build push-local deploy up down \
	data zones train replay replay-live retrain demo smoke clean

help: ## Affiche cette aide
	@grep -E '^[a-zA-Z_-]+:.*## ' $(MAKEFILE_LIST) | sed 's/:.*## /\t/' | awk -F'\t' '{printf "  %-14s %s\n", $$1, $$2}'

# ---------------------------------------------------------------- développement
install: ## Crée .venv et installe les dépendances verrouillées (uv sync)
	uv sync

tools: ## Installe kind, kubectl et helm (versions figées) dans ~/.local/bin
	scripts/install-tools.sh

lint: ## Vérifie le style et le formatage avec ruff
	uv run ruff check .
	uv run ruff format --check .

format: ## Applique les corrections et le formatage de ruff
	uv run ruff check --fix .
	uv run ruff format .

test: ## Lance pytest avec la couverture
	uv run pytest --cov=nyc_taxi --cov-report=xml --cov-report=term

evaluate-ci: ## Entraîne sur l'échantillon figé et le compare à la référence (écrit models/champion)
	uv run python -m nyc_taxi evaluate-ci --fixture tests/fixtures/sample.parquet

# ---------------------------------------------------------------- infrastructure
cluster-up: ## Cluster kind nyc-taxi et registre local sur localhost:5001
	scripts/kind-with-registry.sh

cluster-down: ## Supprime le cluster kind (le conteneur du registre est conservé)
	kind delete cluster --name $(KIND_CLUSTER)

mlflow-up: ## MLflow et Postgres (docker compose) ; demande cluster-up pour le réseau kind
	@docker network inspect kind >/dev/null 2>&1 || { echo "réseau docker 'kind' introuvable : lancer d'abord make cluster-up" >&2; exit 1; }
	docker compose up -d --build

mlflow-down: ## Arrête MLflow et Postgres (les volumes sont conservés)
	docker compose down

monitoring-up: ## kube-prometheus-stack (Prometheus, Alertmanager, Grafana) et tableau de bord
	$(HELM) repo add prometheus-community https://prometheus-community.github.io/helm-charts --force-update
	$(HELM) repo update prometheus-community
	$(HELM) upgrade --install kps prometheus-community/kube-prometheus-stack \
		--namespace monitoring --create-namespace \
		-f infra/helm/kube-prometheus-stack-values.yaml \
		$(if $(KPS_CHART_VERSION),--version $(KPS_CHART_VERSION),) \
		--wait --timeout 10m
	$(KUBECTL) apply -k infra/grafana

build: ## Construit l'image api/moniteur/réentraînement (crée models/ si besoin)
	mkdir -p models
	docker build -t $(IMAGE_LOCAL) .

push-local: ## Pousse l'image vers le registre local
	docker push $(IMAGE_LOCAL)

deploy: ## Applique overlays/local et les adresses MLflow dans le cluster kind
	$(KUBECTL) apply -k infra/k8s/overlays/local
	scripts/mlflow-endpoints.sh | $(KUBECTL) apply -f -

up: ## Plateforme locale complète : cluster, MLflow, supervision, image, déploiement
up: cluster-up mlflow-up monitoring-up build push-local deploy

down: ## Supprime le cluster et arrête MLflow
down: cluster-down mlflow-down

# ---------------------------------------------------------------- données et modèle
data: ## Télécharge les mois d'apprentissage et de rejeu (conservés dans data/raw)
	uv run python -m nyc_taxi download --months $(MONTHS)

zones: ## Régénère le CSV versionné des centres des zones
	uv run python -m nyc_taxi zones

train: data ## Entraîne le champion sur TRAIN_MONTH et l'enregistre dans MLflow
	$(TRACK) uv run python -m nyc_taxi train --month $(TRAIN_MONTH)

replay: ## Rejeu hors cluster avec le champion local
	$(TRACK) uv run python -m nyc_taxi replay

replay-live: ## Rejeu à travers l'api (30080) et le moniteur (30081) du cluster
	$(TRACK) uv run python -m nyc_taxi replay --api-url $(API_URL) --monitor-url $(MONITOR_URL)

retrain: ## Réentraîne un challenger sur RETRAIN_MONTH et le compare au champion
	$(TRACK) uv run python -m nyc_taxi retrain --month $(RETRAIN_MONTH)

smoke: ## Test de fumée de l'api du cluster
	scripts/smoke_test.sh $(API_URL)

demo: ## up, puis train, puis replay-live à travers le cluster
demo: up train replay-live

clean: ## Supprime données, modèles et résultats locaux (garde cluster, MLflow et READMEs)
	rm -rf data/raw models predictions mlruns mlartifacts
	rm -rf reports/drift reports/history.json reports/mae_by_month.png reports/promotions.jsonl reports/replay.md
