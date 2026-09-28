# Taxis new-yorkais : prédire la durée des courses et maintenir le modèle en production

Projet de MLOps consacré aux courses des **taxis jaunes de New York**, à partir
des données publiques de la TLC de **janvier à juillet 2020**.

L'objectif est d'estimer la durée d'une course au moment de la prise en charge,
puis de faire vivre ce modèle comme en production : le servir par une API,
mesurer son erreur mois après mois, le réentraîner lorsqu'il se dégrade et
promouvoir automatiquement le nouveau modèle s'il fait mieux.

Tout tourne en local et sans coût (kind et Docker Compose). GitHub Actions
assure l'intégration continue.

![Erreur absolue moyenne par mois](reports/mae_by_month.png)

## Question étudiée

**Peut-on estimer la durée d'une course de taxi au moment de la prise en charge,
et garder cette estimation fiable lorsque les conditions de circulation changent
brutalement ?**

Une observation correspond à **une course**. La cible est la durée en minutes,
calculée entre l'heure de prise en charge et l'heure de dépose. Seules les courses
plausibles sont conservées :

| Règle | Valeur retenue |
| --- | --- |
| Durée | Entre 1 et 180 minutes |
| Zones de départ et d'arrivée | Identifiants TLC connus, de 1 à 263 |
| Date de prise en charge | Comprise dans le mois étudié |

Le modèle ne doit utiliser que ce qui est connu au moment de l'appel : les zones
de départ et d'arrivée, l'heure, le jour de la semaine et la distance entre les
centres des deux zones. La distance du taximètre et le montant de la course ne
sont connus qu'à l'arrivée ; ils sont donc interdits comme variables
([ADR 0005](docs/adr/0005-leak-free-features.md)).

## Démarche

Le premier semestre 2020 offre une expérience naturelle : la crise sanitaire de
mars-avril modifie profondément la circulation à New York. Le projet s'en sert
pour vérifier qu'une plateforme détecte seule la dégradation du modèle et s'en remet.

| Période | Utilisation |
| --- | --- |
| Janvier 2020 | Apprentissage du premier modèle en service (le « champion », version 1) |
| Février à juillet 2020 | Rejeu mois par mois, comme s'il s'agissait du trafic de production |

Les durées réelles sont jointes aux prédictions après coup, comme des étiquettes
qui arrivent en retard en production. Pour chaque mois rejoué, la plateforme
compare l'erreur du modèle à celle d'une **référence simple** : la durée médiane
observée pour le même trajet (zone de départ, zone d'arrivée, heure).

La boucle se déroule en cinq étapes :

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

1. **Servir** : l'API sert le modèle désigné par l'alias MLflow `champion` et
   vérifie cet alias toutes les 30 secondes. Une promotion est donc prise en
   compte sans redéploiement.
2. **Observer** : le rejeu envoie les courses du mois à l'API, joint les durées
   réelles par `request_id`, puis transmet au moniteur l'erreur du modèle, celle
   de la référence et la dérive des données mesurée avec Evidently.
3. **Alerter** : une règle Prometheus déclenche `ModelMaeDegraded` lorsque
   l'erreur dépasse de plus de 15 % l'erreur de validation du modèle.
4. **Réentraîner** : Alertmanager appelle le moniteur, qui crée un Job Kubernetes.
   Un délai minimal entre deux réentraînements et un contrôle des Jobs en cours
   évitent qu'une même alerte en lance deux.
5. **Décider** : le nouveau modèle (« challenger ») apprend sur janvier et sur les
   75 premiers pour cent des jours du mois dégradé. Les deux modèles sont ensuite
   comparés sur les jours restants, qu'aucun n'a vus. Le challenger n'est promu que
   s'il réduit l'erreur d'au moins 2 %.

## Organisation du projet

| Emplacement | Contenu |
| --- | --- |
| `src/nyc_taxi/` | Données, variables, référence, modèle, registre, dérive, boucle de rejeu et ligne de commande |
| `src/nyc_taxi/api/` | API de prédiction FastAPI, métriques Prometheus et rechargement à chaud du modèle |
| `src/nyc_taxi/monitor/` | Réception des évaluations, métriques du modèle et webhook qui lance les réentraînements |
| `src/nyc_taxi/resources/` | Centres des 263 zones TLC, calculés une fois à partir du fichier de formes officiel |
| `tests/` | Tests unitaires et d'intégration, sur un échantillon synthétique figé |
| `infra/` | Cluster kind, manifestes Kustomize, valeurs Helm, tableau de bord Grafana et image MLflow |
| `scripts/` | Installation des outils, registre local, adresses MLflow et test de fumée |
| `data/manifest.json` | Adresse, taille et empreinte SHA-256 de chaque fichier TLC téléchargé |
| `reports/` | Résultats du dernier rejeu : tableau, historique, promotions, graphique et rapports de dérive |
| `docs/` | Cahier des charges, organisation, architecture, procédures d'exploitation, objectifs de service et décisions |
| `pyproject.toml`, `uv.lock` | Dépendances du projet et versions exactes verrouillées |
| `Makefile` | Toutes les commandes du projet, de l'installation au rejeu |
| `Dockerfile`, `docker-compose.yml` | Image unique de l'API, du moniteur et du Job ; MLflow avec PostgreSQL |

Voir aussi [l'organisation détaillée](docs/organisation.md),
[le cahier des charges](docs/cahier_des_charges.md),
[le guide des données](data/README.md) et [le guide des résultats](reports/README.md).

## Installation

Prérequis : **Git, GNU Make et [uv](https://docs.astral.sh/uv/)** pour la partie
Python. Pour la plateforme complète, il faut aussi **Docker, kind, kubectl et
Helm**, ainsi qu'environ **8 Go de mémoire libre**. Les commandes ci-dessous sont
prévues pour Linux.

Cloner le dépôt, entrer dans le dossier du projet, puis installer l'environnement :

```bash
git clone https://github.com/birane-m/taxi-duration-mlops-loop.git
cd taxi-duration-mlops-loop
make install
```

Cette commande crée `.venv` et y installe les versions exactes de `uv.lock`,
outils de développement compris (pytest, ruff). Il n'est pas nécessaire
d'activer le venv : les commandes du Makefile passent par `uv run`.

Pour installer kind, kubectl et Helm dans `~/.local/bin`, avec vérification de
leurs empreintes :

```bash
make tools
```

Docker n'est pas installé par ce script. La liste de toutes les commandes
s'affiche avec :

```bash
make help
```

Pour vérifier l'installation :

```bash
make lint
make test
```

## Données et exécution

Source : [NYC TLC Trip Record Data](https://www.nyc.gov/site/tlc/about/tlc-trip-record-data.page).
Les sept fichiers mensuels (un Parquet par mois) sont téléchargés automatiquement
dans `data/raw/` lors du premier besoin, puis réutilisés. Leur adresse, leur taille
et leur empreinte sont consignées dans [data/manifest.json](data/manifest.json).

### Sans cluster

La boucle complète peut tourner sur la machine, le réentraînement étant alors fait
dans le même processus :

```bash
make data      # télécharge les mois 2020-01 à 2020-07
make train     # entraîne le champion v1 sur janvier et l'enregistre dans MLflow
make replay    # rejoue février à juillet, réentraîne et promeut si nécessaire
```

### Avec la plateforme locale

```bash
make up           # cluster kind, registre local, MLflow et Postgres, Prometheus et Grafana, image, déploiement
make train        # champion v1 sur janvier, enregistré dans MLflow
make replay-live  # rejoue février à juillet à travers le cluster ; les alertes lancent les Jobs
```

Une fois la plateforme démarrée :

| Interface | Adresse |
| --- | --- |
| Documentation de l'API | http://127.0.0.1:30080/docs |
| Grafana (admin/admin), tableau de bord « NYC Taxi MLOps » | http://127.0.0.1:30300 |
| Prometheus | http://127.0.0.1:30090 |
| MLflow | http://127.0.0.1:5000 |

Exemple d'appel à l'API :

```bash
curl -s -X POST http://127.0.0.1:30080/predict -H 'content-type: application/json' \
  -d '{"trips":[{"pickup_datetime":"2020-03-02T08:30:00","PULocationID":161,"DOLocationID":138}]}'
# {"model_version":"1","predictions":[{"request_id":"...","duration_min":30.9}]}
```

Pour tout arrêter :

```bash
make down
```

**`make down` supprime le cluster et arrête MLflow**, mais conserve les volumes
Docker de PostgreSQL et des artefacts. `make clean` supprime les données, modèles
et résultats locaux, y compris `reports/` ; il ne touche ni au cluster ni à MLflow.
En cas de problème au démarrage, voir [les procédures d'exploitation](docs/runbook.md#la-plateforme-ne-démarre-pas).

Les fichiers Parquet, les modèles et les suivis MLflow locaux sont exclus de Git
par `.gitignore`. Seul l'échantillon de test `tests/fixtures/sample.parquet` est
versionné.

## Principaux résultats

Chaque mois est rejoué sur un échantillon de 300 000 courses (230 851 en avril,
toutes les courses valides du mois). L'erreur de référence du champion v1, mesurée
sur la fin de janvier, vaut **3,28 minutes**.

| Mois | Modèle servi | MAE (min) | MAE de la référence | Part de variables en dérive | Action de la plateforme |
| --- | --- | --- | --- | --- | --- |
| 2020-02 | v1 | 3,13 | 3,82 | 0,00 | Aucune, modèle sain |
| 2020-03 | v1 | 3,25 | 3,99 | 0,00 | Aucune, modèle sain |
| **2020-04** | v1 | **4,51** | 5,18 | 0,67 | **Alerte, Job de réentraînement, v2 promue** (erreur sur les jours inédits : 4,49 → 3,09) |
| 2020-05 | v2 | 3,32 | 5,74 | 0,83 | Rétablissement |
| 2020-06 | v2 | 3,55 | 5,22 | 0,83 | Aucune (rapport de 1,1498, juste sous le seuil de 1,15) |
| **2020-07** | v2 | **3,62** | 5,03 | 0,33 | **Alerte, Job de réentraînement, v3 promue** (erreur sur les jours inédits : 3,63 → 3,04) |

MAE : erreur absolue moyenne, plus faible est meilleure.

Sur les mois sains, le modèle se trompe en moyenne de **3,1 à 3,3 minutes**, soit
environ **18 % de moins que la référence**. En avril, son erreur bondit de 38 %
au-dessus de sa valeur de validation : l'alerte se déclenche, un challenger est
entraîné dans Kubernetes et promu sans intervention. Après la promotion, l'écart
avec la référence se creuse : en mai, l'erreur de la v2 est inférieure de 42 % à
celle de la médiane par trajet, qui reste apprise sur janvier.

### La dérive n'est pas un bon déclencheur ici

La dérive des données reste élevée à partir d'avril, y compris en mai et juin alors
que l'erreur est revenue à un niveau acceptable. Réentraîner sur la dérive aurait
lancé des Jobs inutiles. Le déclencheur retenu est donc **la dégradation de
l'erreur**, mesurable puisque les durées réelles sont disponibles ; la dérive reste
calculée comme outil de diagnostic
([ADR 0002](docs/adr/0002-retrain-trigger-on-mae-not-drift.md)).

Le détail par mois est dans [reports/replay.md](reports/replay.md), avec un rapport
Evidently par mois dans [reports/drift/](reports/drift/). Les décisions de promotion
sont consignées dans [reports/promotions.jsonl](reports/promotions.jsonl).

### Grafana pendant les rejeux

![Tableau de bord Grafana](docs/grafana-mae-drift.png)

Chaque bloc correspond à un rejeu. Quand la courbe verte (erreur du champion)
franchit la ligne en pointillés (1,15 × erreur de référence), `ModelMaeDegraded`
se déclenche. Après une promotion, la référence (en jaune) prend la valeur de
l'erreur de validation du nouveau champion.

## Choix de conception

- **Pas de fuite d'information** : un test échoue si une colonne connue seulement
  après la course devient une variable ([ADR 0005](docs/adr/0005-leak-free-features.md)).
  La distance entre les centres des zones remplace la distance parcourue, au prix
  d'un peu de précision.
- **La référence est un contrat** : l'intégration continue entraîne le modèle sur un
  échantillon figé et échoue s'il ne bat pas la médiane par trajet.
- **Données traçables** : chaque fichier source est identifié par son empreinte, et
  les dépendances sont verrouillées dans `uv.lock`.
- **Volontairement écartés** : un contrôleur GitOps
  ([ADR 0003](docs/adr/0003-no-gitops-controller.md)), l'export ONNX
  ([ADR 0004](docs/adr/0004-no-onnx.md)) et un déploiement dans le cloud
  ([ADR 0001](docs/adr/0001-local-first-platform.md)).

## Intégration continue

Le fichier `.github/workflows/ci.yml` enchaîne cinq étapes :

| Étape | Rôle |
| --- | --- |
| `lint` | Vérifie le style et le formatage avec ruff |
| `test` | Lance pytest et produit le rapport de couverture |
| `model-gate` | Entraîne sur l'échantillon figé ; échoue si le modèle ne bat pas la référence |
| `docker` | Construit l'image et la publie sur `ghcr.io/<propriétaire>/taxi-duration-mlops-loop` lors d'un push sur `main` |
| `kind-smoke` | Déploie l'image sur un cluster kind jetable et appelle `/health`, `/predict` et `/metrics` |

Une image dont le modèle ne bat pas la référence n'est jamais construite ni publiée.

## Limites

- Le seuil de 15 % est fixé à l'avance ; ce n'est pas un test statistique. Juin
  reste sous ce seuil à 0,02 point près (rapport de 1,1498), ce qui montre sa
  sensibilité.
- La décision de réentraîner suppose que les durées réelles soient disponibles.
  Avec des étiquettes très tardives, il faudrait une évaluation différée, hors
  du périmètre.
- La promotion compare le challenger au champion, pas à la référence : un
  challenger moins bon que la médiane par trajet serait promu s'il bat le champion.
- L'objectif de disponibilité de 99 % n'a pas d'alerte dédiée ; l'alerte existante
  ne réagit qu'au-delà de 5 % d'erreurs ([objectifs de service](docs/slo.md)).
- Les résultats proviennent d'un seul rejeu, sur un échantillon de chaque mois. Ils
  illustrent le fonctionnement de la boucle ; ils ne mesurent pas sa variabilité.
- L'intégration continue ne rejoue pas les six mois : le test de fumée vérifie que
  l'image sert des prédictions, pas que la boucle converge.
- La plateforme tourne sur un seul nœud local. Un passage dans le cloud demanderait
  de vrais services réseau et un point d'entrée à la place des ports locaux.

## Documentation

| Document | Contenu |
| --- | --- |
| [Cahier des charges](docs/cahier_des_charges.md) | Objectifs, périmètre, règles et critères de réussite |
| [Organisation](docs/organisation.md) | Rôle de chaque dossier et des fichiers produits |
| [Architecture](docs/architecture.md) | Composants, flux et emplacement du code |
| [Procédures d'exploitation](docs/runbook.md) | Que faire pour chaque alerte, retour à un modèle précédent, problèmes de démarrage |
| [Objectifs de service](docs/slo.md) | Les quatre objectifs, leur mesure et leurs écarts connus |
| [Décisions (ADR)](docs/adr/) | Les cinq décisions d'architecture et leurs conséquences |

## État du projet

La boucle est complète et a été rejouée de bout en bout : service du modèle,
mesure de l'erreur, alerte, réentraînement dans Kubernetes et promotion automatique,
deux fois sur la période. L'intégration continue couvre le style, les tests, la
comparaison à la référence, la construction de l'image et un déploiement de contrôle.

## Auteur et contact

Papa Birane Mbengue, élève ingénieur en informatique à Sup Galilée.
Contact : [papabirane.mbengue@outlook.com](mailto:papabirane.mbengue@outlook.com).
