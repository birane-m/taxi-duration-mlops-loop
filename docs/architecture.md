# Architecture

Le projet est une boucle fermée : servir un modèle de durée, rejouer des mois de
production contre lui, mesurer son erreur grâce aux durées réelles, le réentraîner
quand l'erreur se dégrade, puis promouvoir le meilleur modèle par un alias MLflow
que l'API consulte régulièrement.

## La boucle

```mermaid
flowchart LR
    TLC[("Parquet TLC<br/>data/raw")] --> REPLAY["script de rejeu<br/>python -m nyc_taxi replay"]
    REPLAY -->|"POST /predict<br/>lots de 1000"| API["API sur kind<br/>nyc_taxi.api.main"]
    API -->|"prédictions + model_version"| REPLAY
    REPLAY -->|"jointure des durées réelles par request_id<br/>MAE, dérive"| EVAL["POST /evaluations"]
    EVAL --> MON["moniteur sur kind<br/>nyc_taxi.monitor.main"]
    MON -->|"/metrics, lu toutes les 15 s"| PROM["Prometheus"]
    PROM -->|"PrometheusRule ModelMaeDegraded"| AM["Alertmanager"]
    AM -->|"webhook POST /alerts"| MON
    MON -->|"crée le Job<br/>nyc-taxi-retrain-*"| JOB["Job de réentraînement<br/>python -m nyc_taxi retrain"]
    JOB -->|"log_and_register<br/>set alias"| MLF[("Registre MLflow<br/>PostgreSQL + artefacts<br/>docker compose")]
    API -.->|"interroge l'alias champion<br/>rechargement à chaud"| MLF
    PROM --> GRAF["Tableau de bord Grafana"]
```

Lecture de la boucle :

1. Le rejeu envoie un mois de courses à l'API, qui renvoie les prédictions avec la
   version du modèle servi (`model_version`).
2. Le rejeu joint les durées réelles par `request_id`, calcule l'erreur absolue
   moyenne du champion et de la référence (médiane par trajet), puis le rapport de dérive.
3. Il transmet le résultat au moniteur, qui l'expose sous forme de jauges
   (`model_mae_latest`, `model_ref_mae`).
4. Prometheus évalue `ModelMaeDegraded` (`model_mae_latest > model_ref_mae * 1.15`).
   Alertmanager envoie l'alerte active au webhook du moniteur.
5. Le moniteur crée un Job de réentraînement, avec un délai minimal entre deux Jobs
   et un contrôle des Jobs déjà actifs. Le Job entraîne un challenger, le compare au
   champion sur des jours inédits et déplace l'alias `champion` s'il gagne d'au moins 2 % et
   bat aussi la médiane de référence.
6. L'API consulte l'alias toutes les `MODEL_POLL_SECONDS` secondes et remplace le
   modèle en mémoire.

En mode cluster, le rejeu attend aussi la fin du Job (`wait_for_retrain`). Le rapport
du rejeu enregistre ainsi la promotion dans la même exécution.

## Composants

| Composant | Exécution | Rôle | Code |
| --- | --- | --- | --- |
| Ligne de commande (rejeu, entraînement) | Machine hôte (`uv run`) | Télécharge les mois TLC, entraîne le champion, rejoue, réentraîne | `src/nyc_taxi/pipeline.py`, `__main__.py` |
| Variables et référence | Bibliothèque partagée | Une seule fonction de variables pour l'apprentissage, le rejeu et l'API ; médiane de référence | `features.py`, `baseline.py` |
| Stockage des modèles | Bibliothèque partagée | Modèle LightGBM et `meta.json` ; enregistrement, version et alias dans MLflow | `model.py`, `registry.py` |
| API | kind (espace `nyc-taxi`, 2 répliques) | `/predict`, `/health`, `/metrics` ; consultation de l'alias et rechargement à chaud | `src/nyc_taxi/api/`, `infra/k8s/base/api.yaml` |
| Moniteur | kind (1 réplique) | Reçoit les évaluations, expose les jauges, lance les Jobs | `src/nyc_taxi/monitor/`, `infra/k8s/base/monitor.yaml` |
| Job de réentraînement | kind, à la demande | `python -m nyc_taxi retrain --month <mois>` | `monitor/jobs.py` |
| Prometheus, Alertmanager, Grafana | kind, espace `monitoring` (Helm) | Collecte, règles d'alerte, envoi au webhook, tableau de bord | `infra/helm/kube-prometheus-stack-values.yaml`, `infra/k8s/components/monitoring/`, `infra/grafana/` |
| MLflow et PostgreSQL | docker compose | Suivi des expériences, registre, alias, artefacts | `docker-compose.yml`, `infra/mlflow/Dockerfile` |
| Registre d'images | `localhost:5001` (conteneur) | Héberge l'image unique de l'API, du moniteur et du Job | `scripts/kind-with-registry.sh` |
| Intégration continue | GitHub Actions | Style, tests, contrôle du modèle, image sur GHCR, test de fumée sur kind | `.github/workflows/ci.yml` |

Accès depuis la machine hôte : API `127.0.0.1:30080`, moniteur `127.0.0.1:30081`,
Prometheus `127.0.0.1:30090`, Grafana `127.0.0.1:30300`, MLflow `127.0.0.1:5000`.
Les procédures d'exploitation sont dans [runbook.md](runbook.md), et les objectifs
de service dans [slo.md](slo.md).
