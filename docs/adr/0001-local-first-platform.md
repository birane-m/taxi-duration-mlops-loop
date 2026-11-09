# ADR 0001 : une plateforme entièrement locale

Statut : acceptée. Date : 26 octobre 2026.

## Contexte

Ce projet de portfolio doit montrer une boucle MLOps fermée (servir, surveiller,
réentraîner, promouvoir) avec Kubernetes, MLflow et Prometheus. Il ne doit rien coûter
et doit se reproduire sans compte cloud.

## Décision

- Tout tourne en local : un cluster kind (`nyc-taxi`) pour l'API, le moniteur et les
  Jobs de réentraînement, et docker compose pour MLflow avec PostgreSQL et les
  artefacts (`make up`).
- kube-prometheus-stack (Helm) fournit Prometheus, Alertmanager et Grafana dans kind.
- GitHub Actions ne fait que l'intégration continue : style, tests, contrôle du modèle,
  publication de l'image sur GHCR depuis `main`, test de fumée sur kind.
- L'image parvient au cluster par le registre local `localhost:5001`.

## Conséquences

- Aucun coût récurrent. N'importe qui peut reproduire la boucle avec `make tools` et `make demo`.
- Les pannes propres à un seul nœud (adresse MLflow périmée, limites inotify) existent
  réellement et sont traitées dans le runbook.
- L'intégration continue ne lance pas le rejeu complet (réseau et plusieurs minutes de
  calcul). Le test de fumée vérifie que l'image sert des prédictions, pas que la boucle converge.
- Un passage dans le cloud demanderait de remplacer les NodePorts et les Endpoints MLflow
  par de vrais Services et un point d'entrée (ingress).
