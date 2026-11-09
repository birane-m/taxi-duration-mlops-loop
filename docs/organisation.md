# Organisation du projet

Le classement suit le parcours d'un modèle : récupérer les données, construire les
variables, entraîner, servir, surveiller, réentraîner puis promouvoir. Le code
Python est regroupé dans un seul paquet, `nyc_taxi`, utilisé à la fois par la ligne
de commande, l'API, le moniteur et les Jobs de réentraînement.

## Données

- `data/raw/` contient les fichiers Parquet mensuels de la TLC, téléchargés au
  premier besoin et conservés sans modification. Ce dossier est exclu de Git.
- `data/manifest.json` enregistre, pour chaque mois, l'adresse, la taille et
  l'empreinte SHA-256 du fichier. Il est versionné.
- `src/nyc_taxi/resources/zone_centroids.csv` contient les centres des 263 zones,
  calculés à partir du fichier de formes TLC par `make zones`. Il est versionné pour
  que l'API n'ait pas besoin du fichier de formes.
- `tests/fixtures/sample.parquet` est un petit échantillon synthétique figé, produit
  par `tests/fixtures/make_sample.py`, utilisé par les tests et l'intégration continue.

Voir aussi [le guide des données](../data/README.md).

## Code

| Module | Rôle |
| --- | --- |
| `config.py` | Paramètres lus dans les variables d'environnement : mois, échantillon, seuils, chemins |
| `data.py` | Téléchargement, lecture, nettoyage et échantillonnage des courses |
| `zones.py` | Calcul et lecture des centres des zones |
| `features.py` | Construction des variables, liste des variables interdites |
| `baseline.py` | Référence : médiane par trajet et par heure |
| `model.py` | Apprentissage LightGBM, prédiction, métriques, sauvegarde |
| `registry.py` | Enregistrement dans MLflow et gestion des alias `champion` et `challenger` |
| `drift.py` | Rapport de dérive Evidently |
| `pipeline.py` | Entraînement du champion, rejeu, réentraînement, promotion, contrôle d'intégration continue |
| `__main__.py` | Ligne de commande `python -m nyc_taxi <commande>` |
| `api/` | Service FastAPI : `/predict`, `/health`, `/metrics`, rechargement à chaud |
| `monitor/` | Service de surveillance : `/evaluations`, `/alerts`, `/metrics`, création des Jobs |

Les tests de `tests/` suivent le même découpage : un fichier par module.

## Infrastructure

| Emplacement | Contenu |
| --- | --- |
| `infra/kind/cluster.yaml` | Cluster kind `nyc-taxi` et ports exposés sur `127.0.0.1` |
| `infra/k8s/base/` | Espace de noms, API, moniteur et droits pour créer les Jobs |
| `infra/k8s/components/monitoring/` | ServiceMonitors et règles d'alerte Prometheus |
| `infra/k8s/overlays/local/` | Réglages pour la machine locale |
| `infra/k8s/overlays/ci/` | Réglages pour le test de fumée en intégration continue |
| `infra/helm/` | Valeurs de kube-prometheus-stack (Prometheus, Alertmanager, Grafana) |
| `infra/grafana/` | Tableau de bord « NYC Taxi MLOps » |
| `infra/mlflow/Dockerfile` | Image du serveur MLflow |
| `Dockerfile` | Image unique de l'API, du moniteur et du Job de réentraînement |
| `docker-compose.yml` | MLflow et PostgreSQL, sur le réseau Docker de kind |

Le dossier `scripts/` contient les utilitaires appelés par le Makefile :

| Script | Rôle |
| --- | --- |
| `install-tools.sh` | Installe kind, kubectl et Helm aux versions figées, avec vérification des empreintes |
| `kind-with-registry.sh` | Crée le cluster et le registre d'images local sur `localhost:5001` |
| `mlflow-endpoints.sh` | Déclare dans le cluster l'adresse du conteneur MLflow |
| `smoke_test.sh` | Appelle `/health`, `/predict` et `/metrics` sur une API déployée |

## Résultats

Le rejeu écrit ses sorties dans `reports/` :

| Fichier | Contenu |
| --- | --- |
| `replay.md` | Tableau par mois : version, erreurs, dérive, dégradation, promotion |
| `history.json` | Les mêmes informations, au format JSON |
| `mae_by_month.png` | Graphique de l'erreur du modèle et de la référence par mois |
| `promotions.jsonl` | Une ligne par décision de réentraînement |
| `drift/<mois>.html` | Rapport Evidently de chaque mois |

Ces fichiers proviennent du dernier rejeu et sont versionnés. Ils sont produits par
le code, donc rédigés en anglais. Voir [le guide des résultats](../reports/README.md).

Les modèles locaux (`models/`), les suivis MLflow en fichiers (`mlruns/`,
`mlartifacts/`) et le journal des prédictions (`predictions/`) sont exclus de Git.

## Documentation

Le README à la racine présente le sujet, la démarche, les résultats et la procédure
d'installation et d'exécution. Les autres documents sont dans `docs/` :

| Document | Contenu |
| --- | --- |
| `cahier_des_charges.md` | Objectifs, périmètre, règles et critères de réussite |
| `organisation.md` | Ce document |
| `architecture.md` | Composants, flux et emplacement du code |
| `runbook.md` | Procédures d'exploitation pour chaque alerte |
| `slo.md` | Objectifs de service et leurs écarts connus |
| `adr/` | Décisions d'architecture numérotées |
| `grafana-mae-drift.png` | Capture du tableau de bord pendant les rejeux |

## Environnement Python

Les dépendances sont déclarées dans `pyproject.toml` et leurs versions exactes sont
verrouillées dans `uv.lock`. Le même fichier sert à la machine locale, à
l'intégration continue et à l'image Docker, ce qui garantit les mêmes versions partout.

Le `Makefile`, situé à la racine, regroupe toutes les commandes. `make help` les
liste. Les principales :

| Commande | Effet |
| --- | --- |
| `make install` | Crée `.venv` et installe les dépendances verrouillées, outils de développement compris |
| `make tools` | Installe kind, kubectl et Helm dans `~/.local/bin` |
| `make lint`, `make test` | Vérifient le style et lancent les tests |
| `make up`, `make down` | Démarrent ou arrêtent la plateforme locale complète |
| `make train`, `make replay`, `make replay-live` | Entraînent le champion et rejouent les mois |
| `make clean` | Supprime les données, modèles et résultats locaux, sans toucher au cluster ni à MLflow |

Ces commandes se lancent depuis la racine du projet. Le dossier `.venv`, les caches
et les fichiers temporaires sont exclus de Git par `.gitignore`.
