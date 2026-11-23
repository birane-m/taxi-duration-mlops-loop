# Une boucle MLOps qui se répare seule : la durée des taxis new-yorkais en 2020

[![CI](https://github.com/birane-m/taxi-duration-mlops-loop/actions/workflows/ci.yml/badge.svg)](https://github.com/birane-m/taxi-duration-mlops-loop/actions/workflows/ci.yml)

Un modèle estime la durée d'une course de taxi jaune à New York au moment de la
prise en charge. Autour de lui, une plateforme locale le sert, mesure son erreur
chaque mois, détecte sa dégradation et le remplace sans intervention humaine.
Le choc de la crise sanitaire, en avril 2020, sert de test grandeur nature.

## En bref

| Indicateur | Valeur |
| --- | --- |
| Erreur moyenne sur les mois sains | **3,1 à 3,3 minutes**, environ 18 % de moins que la médiane par trajet |
| Dégradation en avril 2020 | Erreur multipliée par 1,38 par rapport à la validation |
| Réentraînements automatiques | 2 (avril et juillet), les deux promus |
| Gain du nouveau modèle en avril | 4,49 → 3,09 minutes sur des jours qu'aucun modèle n'avait vus |
| Coût d'exécution | Nul : tout tourne en local (kind et Docker Compose) |
| Contrôles en intégration continue | 5 étapes, dont un modèle qui doit battre la référence pour être publié |

![Erreur absolue moyenne par mois](reports/mae_by_month.png)

## Démarrage rapide

```bash
git clone https://github.com/birane-m/taxi-duration-mlops-loop.git
cd taxi-duration-mlops-loop
make install            # environnement Python verrouillé (uv)
make data train replay  # boucle complète sur la machine, sans cluster
```

Pour la version avec Kubernetes, Prometheus et Grafana, voir
[Installation et exploitation](#installation-et-exploitation).

## Le problème

> **Peut-on estimer la durée d'une course au moment où le passager monte, et
> garder cette estimation fiable quand la circulation change brutalement ?**

Une observation est **une course**. La cible est sa durée en minutes, entre la
prise en charge et la dépose.

| Ce que le modèle peut utiliser | Ce qui lui est interdit |
| --- | --- |
| Zones de départ et d'arrivée | Distance mesurée par le taximètre |
| Heure, jour de la semaine, fin de semaine | Montant de la course (tarif et total payé) |
| Distance entre les centres des deux zones | Heure de dépose |

Tout ce qui n'est connu qu'à l'arrivée est exclu, et un test fait échouer
l'intégration continue si l'une de ces colonnes devient une variable
([ADR 0005](docs/adr/0005-leak-free-features.md)).

Les courses retenues durent de 1 à 180 minutes, relient deux zones TLC connues
(1 à 263) et commencent dans le mois étudié. Le modèle apprend sur **janvier
2020** ; **février à juillet** sont ensuite rejoués comme du trafic de production,
avec les durées réelles jointes après coup, comme des étiquettes qui arrivent en retard.

## La plateforme

```mermaid
flowchart LR
    R["rejeu<br/>(mois N)"] -->|POST /predict| A["API<br/>FastAPI sur kind"]
    R -->|"MAE vs durées réelles<br/>POST /evaluations"| M["moniteur"]
    M -->|/metrics| P["Prometheus"]
    P -->|"ModelMaeDegraded<br/>MAE > 1,15 × réf."| AM["Alertmanager"]
    AM -->|webhook| M
    M -->|crée| J["Job k8s<br/>réentraînement"]
    J -->|"challenger vs champion<br/>sur données inédites"| ML[("Registre MLflow<br/>Postgres")]
    A -.->|"interroge l'alias @champion<br/>rechargement à chaud"| ML
    P --> G["Grafana"]
```

| Étape | Ce qui se passe | Garde-fou |
| --- | --- | --- |
| Servir | L'API sert le modèle désigné par l'alias MLflow `champion` et vérifie l'alias toutes les 30 s | Une promotion est prise en compte sans redéploiement |
| Observer | Le rejeu joint les durées réelles par `request_id` et envoie au moniteur l'erreur du modèle, celle de la référence et la dérive Evidently | La référence est la durée médiane par trajet et par heure |
| Alerter | Prometheus déclenche `ModelMaeDegraded` si l'erreur dépasse 1,15 fois l'erreur de validation | Une alerte par mois rejoué |
| Réentraîner | Alertmanager appelle le moniteur, qui crée un Job Kubernetes | Délai minimal entre deux Jobs et contrôle des Jobs actifs |
| Décider | Le challenger apprend sur janvier et les 75 premiers pour cent des jours du mois dégradé, puis affronte le champion sur les jours restants | Promotion seulement si l'erreur baisse d'au moins 2 % et si le challenger bat aussi la référence |

Le détail des composants et de leur code est dans [l'architecture](docs/architecture.md).

## Le rejeu de 2020

Chaque mois est rejoué sur 300 000 courses tirées au hasard (230 851 en avril,
toutes les courses valides du mois). L'erreur de validation du champion v1, sur la
fin de janvier, vaut **3,28 minutes**.

| Mois | Modèle servi | MAE (min) | MAE de la référence | Part de variables en dérive | Réaction de la plateforme |
| --- | --- | --- | --- | --- | --- |
| 2020-02 | v1 | 3,13 | 3,82 | 0,00 | Aucune, modèle sain |
| 2020-03 | v1 | 3,25 | 3,99 | 0,00 | Aucune, modèle sain |
| **2020-04** | v1 | **4,51** | 5,18 | 0,67 | **Alerte, réentraînement, v2 promue** (jours inédits : 4,49 → 3,09) |
| 2020-05 | v2 | 3,32 | 5,74 | 0,83 | Rétablissement |
| 2020-06 | v2 | 3,55 | 5,22 | 0,83 | Aucune (rapport de 1,1498, juste sous le seuil) |
| **2020-07** | v2 | **3,62** | 5,03 | 0,33 | **Alerte, réentraînement, v3 promue** (jours inédits : 3,63 → 3,04) |

MAE : erreur absolue moyenne, plus faible est meilleure.

**Ce qu'on en retient.** Avant la crise, le modèle bat la référence d'environ 18 %.
En avril, son erreur dépasse de 38 % sa valeur de validation : la plateforme le
détecte, entraîne un challenger dans Kubernetes et le promeut seule. En mai, la v2
se trompe 42 % de moins que la médiane par trajet, restée figée sur janvier.

**Pourquoi l'erreur et pas la dérive.** La dérive reste forte de mai à juin alors que
l'erreur est redevenue acceptable : s'y fier aurait lancé des réentraînements
inutiles. Le déclencheur est donc l'erreur elle-même, mesurable puisque les durées
réelles existent ; la dérive sert au diagnostic
([ADR 0002](docs/adr/0002-retrain-trigger-on-mae-not-drift.md)).

![Tableau de bord Grafana](docs/grafana-mae-drift.png)

*Chaque bloc est un rejeu. Quand la courbe verte (erreur du champion) franchit les
pointillés (1,15 × erreur de référence), `ModelMaeDegraded` se déclenche ; après une
promotion, la référence (en jaune) prend l'erreur de validation du nouveau champion.*

Détail par mois : [reports/replay.md](reports/replay.md) · rapports Evidently :
[reports/drift/](reports/drift/) · décisions de promotion :
[reports/promotions.jsonl](reports/promotions.jsonl) ·
[guide des résultats](reports/README.md).

## Qualité et garde-fous

| Garde-fou | Mise en œuvre |
| --- | --- |
| Aucune fuite d'information | Liste `FORBIDDEN` dans `features.py`, vérifiée par `tests/test_features.py` |
| Une seule définition des variables | `build_features` sert à l'apprentissage, au rejeu et à l'API |
| Le modèle doit battre la référence | Étape `model-gate` : sinon, aucune image n'est construite. À chaque réentraînement, le challenger doit aussi battre une référence apprise sur les mêmes données |
| Données traçables | Adresse, taille et empreinte SHA-256 de chaque fichier dans [data/manifest.json](data/manifest.json) |
| Environnement reproductible | Versions exactes dans `uv.lock`, partagées par la machine, la CI et l'image |
| Retour arrière possible | Les versions MLflow ne changent jamais ; revenir en arrière revient à déplacer un alias ([procédure](docs/runbook.md#revenir-à-un-modèle-précédent)) |

L'intégration continue (`.github/workflows/ci.yml`) enchaîne cinq étapes :

| Étape | Rôle |
| --- | --- |
| `lint` | Style et formatage avec ruff |
| `test` | pytest avec rapport de couverture |
| `model-gate` | Entraînement sur un échantillon figé ; échec si le modèle ne bat pas la référence |
| `docker` | Construction de l'image, publiée sur `ghcr.io/<propriétaire>/taxi-duration-mlops-loop/api` lors d'un push sur `main` |
| `kind-smoke` | Déploiement sur un cluster kind jetable et appels à `/health`, `/predict` et `/metrics` |

## Décisions d'architecture

| Décision | En une phrase |
| --- | --- |
| [ADR 0001](docs/adr/0001-local-first-platform.md) | Tout tourne en local pour un coût nul et une reproduction sans compte cloud |
| [ADR 0002](docs/adr/0002-retrain-trigger-on-mae-not-drift.md) | On réentraîne sur l'erreur mesurée, la dérive ne sert qu'au diagnostic |
| [ADR 0003](docs/adr/0003-no-gitops-controller.md) | Pas d'ArgoCD ni de Flux : un seul cluster, et la promotion passe par un alias MLflow |
| [ADR 0004](docs/adr/0004-no-onnx.md) | Le modèle LightGBM est servi tel quel, sans conversion ONNX |
| [ADR 0005](docs/adr/0005-leak-free-features.md) | Seules les informations connues à la prise en charge deviennent des variables |

## Installation et exploitation

**Prérequis.** Git, GNU Make et [uv](https://docs.astral.sh/uv/) pour la partie
Python. Pour la plateforme complète : Docker, kind, kubectl et Helm, avec environ
8 Go de mémoire libre. Les commandes sont prévues pour Linux.

```bash
make install   # crée .venv avec les versions exactes de uv.lock, outils de développement compris
make tools     # installe kind, kubectl et Helm dans ~/.local/bin, empreintes vérifiées
make lint test # vérifie l'installation
make help      # liste toutes les commandes
```

Inutile d'activer le venv : le Makefile passe par `uv run`. Docker n'est pas
installé par `make tools`.

**Données.** Les fichiers mensuels de la
[TLC](https://www.nyc.gov/site/tlc/about/tlc-trip-record-data.page) sont
téléchargés dans `data/raw/` au premier besoin, puis réutilisés
([guide des données](data/README.md)).

**Sans cluster**, la boucle complète tourne sur la machine et le réentraînement se
fait dans le même processus :

```bash
make data      # télécharge les mois 2020-01 à 2020-07
make train     # entraîne le champion v1 sur janvier et l'enregistre dans MLflow
make replay    # rejoue février à juillet, réentraîne et promeut si nécessaire
```

**Avec la plateforme locale** :

```bash
make up           # cluster kind, registre local, MLflow et Postgres, Prometheus et Grafana, image, déploiement
make train        # champion v1 sur janvier, enregistré dans MLflow
make replay-live  # rejoue février à juillet à travers le cluster ; les alertes lancent les Jobs
```

| Interface | Adresse |
| --- | --- |
| Documentation de l'API | http://127.0.0.1:30080/docs |
| Grafana (admin/admin), tableau de bord « NYC Taxi MLOps » | http://127.0.0.1:30300 |
| Prometheus | http://127.0.0.1:30090 |
| MLflow | http://127.0.0.1:5000 |

```bash
curl -s -X POST http://127.0.0.1:30080/predict -H 'content-type: application/json' \
  -d '{"trips":[{"pickup_datetime":"2020-03-02T08:30:00","PULocationID":161,"DOLocationID":138}]}'
# {"model_version":"1","predictions":[{"request_id":"...","duration_min":30.9}]}
```

**Arrêter et nettoyer.** `make down` supprime le cluster et arrête MLflow, en
gardant les volumes Docker de PostgreSQL et des artefacts. `make clean` supprime
les données, modèles et résultats locaux (les README sont conservés), sans toucher
au cluster ni à MLflow. En cas de problème au démarrage, voir
[les procédures d'exploitation](docs/runbook.md#la-plateforme-ne-démarre-pas).

## Organisation du dépôt

```text
src/nyc_taxi/           données, variables, référence, modèle, registre, dérive, boucle de rejeu, ligne de commande
src/nyc_taxi/api/       API FastAPI, métriques Prometheus, rechargement à chaud
src/nyc_taxi/monitor/   évaluations, métriques du modèle, webhook qui lance les Jobs
src/nyc_taxi/resources/ centres des 263 zones TLC
tests/                  tests unitaires et d'intégration sur un échantillon figé
infra/                  kind, Kustomize, valeurs Helm, tableau de bord Grafana, image MLflow
scripts/                outils, registre local, adresses MLflow, test de fumée
data/                   manifeste des fichiers sources (les fichiers eux-mêmes ne sont pas versionnés)
reports/                résultats du dernier rejeu
docs/                   cahier des charges, organisation, architecture, exploitation, objectifs, ADR
```

| Document | Contenu |
| --- | --- |
| [Cahier des charges](docs/cahier_des_charges.md) | Objectifs, périmètre, règles et critères de réussite |
| [Organisation](docs/organisation.md) | Rôle de chaque dossier et des fichiers produits |
| [Architecture](docs/architecture.md) | Composants, flux et emplacement du code |
| [Procédures d'exploitation](docs/runbook.md) | Réaction à chaque alerte, retour à un modèle précédent, problèmes de démarrage |
| [Objectifs de service](docs/slo.md) | Les quatre objectifs, leur mesure et leurs écarts connus |

## Limites et suites possibles

| Limite | Suite possible |
| --- | --- |
| Le seuil de 15 % est fixe, pas statistique ; juin passe à 0,02 point sous le seuil | Répéter le rejeu avec plusieurs graines pour mesurer la variabilité |
| La disponibilité visée de 99 % n'a pas d'alerte dédiée ; l'alerte actuelle réagit au-delà de 5 % d'erreurs | Ajouter une règle sur le budget d'erreur ([objectifs de service](docs/slo.md)) |
| Le réentraînement suppose des durées réelles disponibles rapidement | Évaluation différée pour des étiquettes tardives |
| Un seul rejeu, sur un échantillon de chaque mois | Rejeux répétés et intervalles sur l'erreur |
| La CI ne rejoue pas les six mois : elle vérifie le service, pas la convergence de la boucle | Rejeu court sur l'échantillon figé en CI |
| Un seul nœud local | Services réseau réels et point d'entrée pour un passage dans le cloud |

## Contact

**Papa Birane Mbengue**, élève ingénieur en informatique à Sup Galilée ·
[papabirane.mbengue@outlook.com](mailto:papabirane.mbengue@outlook.com)
