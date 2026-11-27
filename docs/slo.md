# Objectifs de service

Quatre objectifs couvrent le service de prédiction et le modèle. Chacun a un
indicateur (une expression PromQL sur les métriques déjà exposées par les services)
et un mécanisme qui le fait respecter. Lorsque ce mécanisme est plus faible que
l'objectif, l'écart est indiqué.

| N° | Objectif | Contrôlé par |
| --- | --- | --- |
| 1 | Disponibilité de `/predict` >= 99 % sur la durée du rejeu | Alerte `ApiPredictAvailabilityBelowSlo` |
| 2 | Latence p95 de `/predict` < 300 ms | Alerte `ApiHighLatencyP95` |
| 3 | MAE du modèle <= 1,15 × MAE de référence | Alerte `ModelMaeDegraded` (lance le réentraînement) |
| 4 | Le modèle bat la médiane de référence | Contrôle d'intégration continue `evaluate-ci` (job `model-gate`) et règle de promotion |

Les noms de métriques sont ceux exposés par `src/nyc_taxi/api/metrics.py` et
`src/nyc_taxi/monitor/metrics.py`. Prometheus collecte les deux services par des
ServiceMonitors (`job="api"`, `job="monitor"`, toutes les 15 s).

**Remarque sur les étiquettes :** l'étiquette `endpoint` de l'API (la route, par
exemple `/predict`) entrerait en conflit avec l'étiquette `endpoint` ajoutée par
prometheus-operator. Les ServiceMonitors utilisent `honorLabels: true` pour que
l'étiquette de route soit conservée sous le nom `endpoint`.

---

## 1. Disponibilité de /predict : 99 %

**Objectif :** au moins 99 % des requêtes `/predict` sur la durée du rejeu ne
renvoient pas d'erreur 5xx. Les erreurs client (422 pour une course invalide)
comptent comme disponibles.

**Budget d'erreur :** 1 % des requêtes sur la période.

**Indicateur** (remplacer `$window` par la durée du rejeu, par exemple `2h` ; la
rétention de Prometheus est de 2 jours) :

```promql
sum(increase(http_requests_total{job="api", endpoint="/predict", status!~"5.."}[$window]))
/
sum(increase(http_requests_total{job="api", endpoint="/predict"}[$window]))
```

**Contrôle :** `ApiPredictAvailabilityBelowSlo` (avertissement) se déclenche lorsque
plus de 1 % des requêtes `/predict` de la dernière heure renvoient une 5xx, pendant
5 minutes :

```promql
sum(increase(http_requests_total{job="api",endpoint="/predict",status=~"5.."}[1h]))
  / sum(increase(http_requests_total{job="api",endpoint="/predict"}[1h])) > 0.01
```

La fenêtre d'une heure couvre un rejeu complet. Elle ne correspond pas exactement à
la durée de chaque rejeu : un rejeu plus long est évalué sur sa dernière heure.

`ApiHighErrorRate` reste en place pour les pannes franches : plus de 5 % d'erreurs sur
toutes les routes pendant 2 minutes, en gravité critique.

La règle est vérifiée par `promtool check rules`, et par une simulation
(`promtool test rules`) : 2 % d'erreurs la déclenchent, 0,5 % ne la déclenche pas.
`tests/test_alerts.py` vérifie le seuil, la route et le fait que seule
`ModelMaeDegraded` lance un réentraînement.

**Où regarder :** panneau Grafana « API error rate (5m) » (une vue sur 5 minutes,
pas sur la période de l'objectif).

---

## 2. Latence de /predict : p95 < 300 ms

**Objectif :** le 95e centile de la latence de `/predict` reste sous 300 ms.

**Indicateur :**

```promql
histogram_quantile(0.95,
  sum by (le) (rate(http_request_duration_seconds_bucket{job="api", endpoint="/predict"}[5m]))
)
```

**Contrôle :** `ApiHighLatencyP95` (avertissement) se déclenche lorsque
`histogram_quantile(0.95, sum by (le) (rate(http_request_duration_seconds_bucket{job="api"}[5m]))) > 0.3`
pendant 2 minutes.

**Différences connues :**

- L'alerte couvre toutes les routes de l'API, alors que l'objectif ne porte que sur
  `/predict`. `/health` et `/metrics` sont peu coûteuses et ne déplacent pas le p95
  en pratique.
- L'histogramme utilise les intervalles par défaut, et 0,3 s tombe entre ceux de
  0,25 s et 0,5 s. Le p95 est interpolé : les valeurs proches du seuil sont approximatives.

---

## 3. Erreur du modèle : MAE <= 1,15 × MAE de référence

**Objectif :** l'erreur absolue moyenne du champion sur le dernier mois rejoué reste
au plus égale à 1,15 fois sa propre erreur de validation (`ref_mae`, enregistrée dans
le `meta.json` du modèle). C'est aussi le déclencheur du réentraînement.

**Indicateur :**

```promql
model_mae_latest / on() model_ref_mae
```

L'objectif est respecté tant que la valeur reste au plus égale à 1,15.

**Contrôle :** `ModelMaeDegraded` (PrometheusRule `nyc-taxi-alerts`) :

```promql
(model_mae_latest > on() model_ref_mae * 1.15) * on() group_left(month) replay_month_info
```

Elle se déclenche avec `for: 0m`, une série par mois rejoué. Alertmanager l'envoie
au webhook du moniteur, qui crée un Job de réentraînement. Les jauges proviennent de
`POST /evaluations`, envoyé par le rejeu après chaque mois : l'indicateur est donc mis
à jour à chaque mois rejoué, pas en continu.

**Pourquoi l'erreur et pas la dérive :** les durées réelles existent dans les données
TLC, donc l'objectif se mesure directement. La dérive Evidently n'est qu'un outil de
diagnostic (voir l'ADR 0002).

---

## 4. Le modèle bat la médiane de référence

**Objectif :** le modèle doit avoir une erreur plus faible que `MedianBaseline`
(durée médiane par zone de départ, zone d'arrivée et heure, avec repli sur le couple
de zones puis sur la médiane globale).

**Contrôle (intégration continue, bloquant) :** `evaluate-ci` entraîne sur
l'échantillon figé (`tests/fixtures/sample.parquet`), met de côté les 20 % les plus
récents et se termine avec le code 1 si l'erreur du modèle n'est pas inférieure à
celle de la référence. Le job `model-gate` de `.github/workflows/ci.yml` le lance, et
le job `docker` en dépend : un modèle qui échoue n'est jamais construit ni publié sur GHCR.

**Indicateur en fonctionnement (observation seulement) :**

```promql
baseline_mae_latest - model_mae_latest
```

Une valeur positive signifie que le modèle bat la référence sur le dernier mois
rejoué. Aucune alerte ne couvre ce cas en fonctionnement.

**Contrôle lors de la promotion (bloquant) :** `retrain` (`src/nyc_taxi/pipeline.py`)
entraîne aussi une référence sur les mêmes courses que le challenger, puis évalue les
deux sur les jours inédits. Le challenger n'est promu que s'il bat le champion de
`PROMOTION_MARGIN` (2 %) **et** la référence. Sinon, il reçoit seulement l'alias
`challenger`. L'erreur de la référence et le résultat de la comparaison sont enregistrés
dans `promotions.jsonl` (`baseline_mae`, `beats_baseline`) et dans le `meta.json` du
modèle (`baseline_holdout_mae`). Deux tests de `tests/test_pipeline.py` couvrent ce cas.

Cette règle a été ajoutée après le rejeu de 2020 publié dans `reports/` : les deux
promotions de ce rejeu ont été décidées par la seule comparaison au champion.

---

## Suivi

- Vérifier les quatre indicateurs dans Grafana (tableau de bord « NYC Taxi MLOps »)
  après chaque rejeu.
- Vérifier le budget d'erreur de 1 % après chaque `replay-live`, puisque le rejeu est
  la seule charge que reçoit la plateforme.
- Les réponses à un dépassement sont décrites dans [runbook.md](runbook.md).
