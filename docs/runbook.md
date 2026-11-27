# Procédures d'exploitation

Procédures pour la plateforme MLOps locale (kind et docker compose). Les noms et
seuils des alertes proviennent de `infra/k8s/components/monitoring/monitoring.yaml`.

## Adresses

| Composant | Adresse | Remarques |
| --- | --- | --- |
| API | http://127.0.0.1:30080 | NodePort 30080 (`infra/kind/cluster.yaml`) |
| Moniteur | http://127.0.0.1:30081 | NodePort 30081 |
| Prometheus | http://127.0.0.1:30090 | NodePort 30090, rétention 2 jours |
| Grafana | http://127.0.0.1:30300 | admin / admin (développement seulement) |
| Interface MLflow | http://127.0.0.1:5000 | docker compose, `--allowed-hosts` inclut 127.0.0.1 |
| Alertmanager | pas de port sur l'hôte | `kubectl port-forward` (voir ci-dessous) |

Utiliser `127.0.0.1` et non `localhost` (voir [La plateforme ne démarre pas](#la-plateforme-ne-démarre-pas)).

```bash
KCTL="kubectl --context kind-nyc-taxi"

# Vérification rapide
curl -fsS http://127.0.0.1:30080/health        # api : model_version, model_loaded
curl -fsS http://127.0.0.1:30081/health        # moniteur : retrain_mode (k8s ou dry-run)
curl -fsS http://127.0.0.1:5000/health         # MLflow
$KCTL -n nyc-taxi get pods -o wide
$KCTL -n nyc-taxi get jobs -l app=nyc-taxi-retrain

# Interface Alertmanager (aucun NodePort n'est exposé)
$KCTL -n monitoring get svc | grep alertmanager
$KCTL -n monitoring port-forward svc/<alertmanager-service> 9093:9093   # puis http://127.0.0.1:9093
```

---

## ModelMaeDegraded

**Gravité :** avertissement. **Se déclenche quand :** `model_mae_latest > on() model_ref_mae * 1.15`,
évalué une fois par mois rejoué (l'étiquette `month` vient de `replay_month_info`).
`for: 0m` : l'alerte se déclenche dès qu'un rejeu envoie une évaluation au-dessus du seuil.

**Signification :** l'erreur du champion sur le dernier mois rejoué dépasse de plus
de 15 % sa propre erreur de validation (`model_ref_mae`). Les durées réelles sont
disponibles dans les données TLC : c'est une mesure directe de l'erreur, pas une
estimation par la dérive (voir l'ADR 0002).

**Chemin automatique :** Prometheus -> Alertmanager (route `alertname="ModelMaeDegraded"`) ->
webhook `POST /alerts` du moniteur -> le moniteur crée un Job
`nyc-taxi-retrain-<aaaamm>-<horodatage>` qui lance `python -m nyc_taxi retrain --month <mois>`.
Le moniteur ignore l'alerte si le dernier réentraînement date de moins de
`RETRAIN_COOLDOWN_SECONDS` (120 s dans le manifeste de base) ou si un Job est encore actif.

### Vérifier

```bash
# Jauges actuelles (Prometheus)
curl -sG http://127.0.0.1:30090/api/v1/query --data-urlencode 'query=model_mae_latest / model_ref_mae'
curl -s http://127.0.0.1:30090/api/v1/alerts | python3 -m json.tool | grep -A3 ModelMaeDegraded

# État du moniteur
curl -s http://127.0.0.1:30081/metrics | grep -E '^(model_mae_latest|model_ref_mae|baseline_mae_latest|replay_month_info|alerts_received_total|retrain_jobs_triggered_total)'

# Jobs de réentraînement et leurs journaux
kubectl --context kind-nyc-taxi -n nyc-taxi get jobs -l app=nyc-taxi-retrain
kubectl --context kind-nyc-taxi -n nyc-taxi logs job/<job-name>
```

- **Grafana :** tableau de bord « NYC Taxi MLOps », panneau « Model MAE vs reference
  and baseline (minutes) » (séries `model_mae_latest`, `model_ref_mae`,
  `baseline_mae_latest`, `model_ref_mae * 1.15`). Regarder aussi « Drift share over time ».
- **Interface MLflow** (http://127.0.0.1:5000) : modèle `nyc-taxi-duration` -> vérifier
  quelle version porte `champion` et `challenger`, et comparer leurs métriques de validation.
- **Juger si la dégradation est réelle :** le rejeu porte sur un échantillon
  (`SAMPLE_ROWS`, 300 000 par défaut). Un mauvais tirage est peu probable à cette
  taille, mais vérifier `n` dans l'évaluation et le tableau de `reports/replay.md`
  si le rejeu a été lancé depuis l'hôte.

Interpréter le résultat :

| Observation | Signification | Action |
| --- | --- | --- |
| Job `Complete`, alias `champion` déplacé vers une nouvelle version | Le challenger a gagné sur les jours inédits avec la marge `PROMOTION_MARGIN` (2 %) | Vérifier que l'API la sert (ci-dessous). Attendu pour mars-avril 2020. |
| Job `Complete`, alias `challenger` déplacé, `champion` inchangé | Le challenger n'a pas battu le champion de 2 %, ou il a perdu contre la référence (`beats_baseline: false` dans `promotions.jsonl` ou `baseline_holdout_mae` dans le `meta.json`) | Le champion reste. Examiner les variables et la dérive, ou réentraîner à la main sur un autre mois. |
| Job `Failed` | En général : téléchargement CloudFront bloqué, MLflow injoignable (adresse périmée) ou mois inadapté | `kubectl logs job/<name>`. Adresse périmée : voir [La plateforme ne démarre pas](#la-plateforme-ne-démarre-pas). |
| Aucun Job créé | Délai minimal, Job actif, ou aucune évaluation encore reçue | Revérifier les métriques du moniteur et la liste des Jobs. Attendre `RETRAIN_COOLDOWN_SECONDS`. |

Vérifier que l'API sert la version promue (l'alias est consulté toutes les
`MODEL_POLL_SECONDS`, 30 s en local) :

```bash
curl -s http://127.0.0.1:30080/health
curl -s http://127.0.0.1:30080/metrics | grep -E '^(model_info|model_reloads_total)'
```

### Corriger

1. Si le dernier réentraînement a promu un modèle moins bon, ou si le champion est
   nettement moins bon que la version précédente, suivre
   [Revenir à un modèle précédent](#revenir-à-un-modèle-précédent).
2. Pour réentraîner à la main depuis l'hôte (écrit dans `reports/promotions.jsonl`) :
   `make retrain RETRAIN_MONTH=2020-03` (le conteneur MLflow doit tourner).
3. Pendant une maintenance prévue, mettre l'alerte en silence dans Alertmanager plutôt
   que de laisser les réentraînements se lancer.

**Remarque :** l'alerte ne disparaît qu'au rejeu suivant, car les jauges sont mises à
jour par `POST /evaluations`. Un retour en arrière ne modifie pas `model_ref_mae`
avant le prochain rejeu.

---

## ApiPredictAvailabilityBelowSlo

**Gravité :** avertissement. **Se déclenche quand :** plus de 1 % des requêtes `/predict`
de la dernière heure renvoient une 5xx, pendant 5 minutes. C'est l'objectif de
disponibilité de 99 % ([slo.md](slo.md)). Cette alerte ne lance aucun réentraînement.

**Signification :** le budget d'erreur du rejeu est consommé, même si le taux d'erreur
reste trop faible pour `ApiHighErrorRate` (5 %). Un taux continu de 2 % suffit.

### Vérifier

```bash
# Part de 5xx sur /predict pendant la dernière heure
curl -sG http://127.0.0.1:30090/api/v1/query --data-urlencode \
  'query=sum(increase(http_requests_total{job="api",endpoint="/predict",status=~"5.."}[1h])) / sum(increase(http_requests_total{job="api",endpoint="/predict"}[1h]))'
kubectl --context kind-nyc-taxi -n nyc-taxi logs deploy/api --tail=200 | grep -i error
kubectl --context kind-nyc-taxi -n nyc-taxi get pods -l app.kubernetes.io/name=api -o wide
```

- **Grafana :** « API error rate (5m) » pour repérer le moment où les erreurs ont commencé.
- Vérifier si les erreurs touchent une seule réplique (un pod sans modèle chargé renvoie
  503) ou les deux.

### Corriger

1. Appliquer d'abord les causes et corrections de [ApiHighErrorRate](#apihigherrorrate) :
   ce sont les mêmes, à une intensité plus faible.
2. Si une seule réplique échoue, la redémarrer :
   `kubectl --context kind-nyc-taxi -n nyc-taxi delete pod <pod>`.
3. L'alerte disparaît d'elle-même lorsque la dernière heure repasse sous 1 % d'erreurs.

---

## ApiHighErrorRate

**Gravité :** critique. **Se déclenche quand :** plus de 5 % des requêtes `job="api"`
renvoient une 5xx sur 5 minutes, pendant 2 minutes. Les 4xx (par exemple 422 pour une
course invalide) ne comptent pas.

### Vérifier

```bash
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:30080/health   # 503 : aucun modèle chargé
curl -s http://127.0.0.1:30080/metrics | grep 'http_requests_total{' | grep 'status="5'
kubectl --context kind-nyc-taxi -n nyc-taxi get pods -l app.kubernetes.io/name=api -o wide
kubectl --context kind-nyc-taxi -n nyc-taxi logs deploy/api --tail=200
kubectl --context kind-nyc-taxi -n nyc-taxi rollout status deploy/api --timeout=60s
```

- **Grafana :** « API error rate (5m) » et « API request rate by endpoint ».
- **Prometheus :** `sum(rate(http_requests_total{job="api",status=~"5.."}[5m])) / sum(rate(http_requests_total{job="api"}[5m]))`.

Causes fréquentes :

- **503 sur `/health` et `/predict` :** aucun modèle en mémoire. L'alias n'a pas pu
  être chargé au démarrage (MLflow injoignable ou adresse périmée) et l'image ne
  contient pas de modèle de secours. Vérifier l'adresse MLflow (plus bas), puis
  redémarrer les pods.
- **Pods qui redémarrent en boucle :** `kubectl describe pod` et `logs` affichent l'erreur.
- **5xx juste après une promotion :** un modèle incompatible avec le code des variables.
  Revenir au modèle précédent.

### Corriger

1. Si les erreurs ont commencé après une promotion, [revenir au modèle précédent](#revenir-à-un-modèle-précédent).
2. Si les Endpoints MLflow pointent vers une ancienne adresse IP, lancer `make deploy`
   (voir [La plateforme ne démarre pas](#la-plateforme-ne-démarre-pas)).
3. Sinon, redémarrer l'API et suivre le déploiement :
   `kubectl --context kind-nyc-taxi -n nyc-taxi rollout restart deploy/api`.

---

## ApiHighLatencyP95

**Gravité :** avertissement. **Se déclenche quand :** le p95 de
`http_request_duration_seconds` (toutes les routes `job="api"`) dépasse 0,3 s pendant 2 minutes.

### Vérifier

```bash
curl -sG http://127.0.0.1:30090/api/v1/query --data-urlencode \
  'query=histogram_quantile(0.95, sum by (le) (rate(http_request_duration_seconds_bucket{job="api"}[5m])))'
kubectl --context kind-nyc-taxi -n nyc-taxi get deploy api -o wide
kubectl --context kind-nyc-taxi -n nyc-taxi describe pod -l app.kubernetes.io/name=api | grep -A4 -E 'Limits|Requests'
```

- **Grafana :** « API p95 latency » et « API request rate by endpoint » (un pic de
  `/predict` en est la cause habituelle).
- Vérifier si un rejeu est en cours : il envoie des lots de 1 000 courses par requête.

Causes fréquentes :

- **Lots trop gros :** un `/predict` de 5 000 courses au plus représente un appel
  LightGBM et une ligne JSON par course dans le journal des prédictions (écrit sous
  verrou). C'est le premier suspect.
- **Trop peu de répliques :** le manifeste de base lance 2 répliques `api` sans limite
  de CPU (`requests: 100m`).
- **Résolution de l'histogramme :** l'API utilise les intervalles par défaut ; les plus
  proches de 0,3 s sont 0,25 et 0,5 s, donc le p95 est interpolé à cet endroit. Les
  petites variations sont du bruit.

### Corriger

1. Ajouter des répliques :
   `kubectl --context kind-nyc-taxi -n nyc-taxi scale deploy/api --replicas=3`.
   `make deploy` remet la valeur du manifeste.
2. Réduire la taille des lots côté client, ou mettre le rejeu en pause le temps que la
   latence revienne.
3. Si le p95 reste élevé à faible charge, regarder la taille du journal des prédictions
   sous `/tmp/predictions` dans le pod.

---

## Revenir à un modèle précédent

Les versions du registre MLflow ne sont jamais modifiées. Revenir en arrière consiste
seulement à déplacer l'alias `champion`. L'API consulte l'alias et recharge le modèle
à chaud (en moins de `MODEL_POLL_SECONDS`, 30 s en local).

1. **Retrouver le champion précédent.** Les rejeux et réentraînements lancés depuis
   l'hôte l'enregistrent dans `reports/promotions.jsonl` (`previous_champion`,
   `new_champion`). Les Jobs lancés dans le cluster n'écrivent pas sur l'hôte : dans ce
   cas, utiliser l'interface MLflow (modèle `nyc-taxi-duration`, étiquettes et alias des versions).

   ```bash
   tail -n 1 reports/promotions.jsonl
   ```

2. **Vérifier le champion actuel :**

   ```bash
   MLFLOW_TRACKING_URI=http://127.0.0.1:5000 uv run python -c "import mlflow; print(mlflow.MlflowClient().get_model_version_by_alias('nyc-taxi-duration', 'champion').version)"
   ```

3. **Repointer `champion` vers la version précédente** (remplacer `<PREVIOUS_VERSION>`) :

   ```bash
   MLFLOW_TRACKING_URI=http://127.0.0.1:5000 MLFLOW_DISABLE_AGENT_HINT=1 uv run python -c "import mlflow; mlflow.MlflowClient().set_registered_model_alias('nyc-taxi-duration', 'champion', '<PREVIOUS_VERSION>')"
   ```

4. **Vérifier que l'API la sert** dans les 30 s, sur les deux répliques :

   ```bash
   curl -s http://127.0.0.1:30080/health
   ```

   `model_version` doit valoir `<PREVIOUS_VERSION>`. Les requêtes en cours ne sont pas
   interrompues : le remplacement est atomique dans `ModelStore`.

5. **Noter le retour en arrière** dans le journal du projet (l'historique des alias
   MLflow en garde la trace). Le retour en arrière ne réinitialise pas `model_ref_mae` :
   `ModelMaeDegraded` peut rester active jusqu'au rejeu suivant.

Pour revenir à la version la plus récente, déplacer l'alias avec la même commande.

---

## La plateforme ne démarre pas

### Limites inotify

`kind` ou le kubelet échoue avec `too many open files` ou `failed to create fsnotify watcher`
dès que plusieurs pods tournent (Prometheus et Grafana suffisent). Augmenter les limites :

```bash
sudo sysctl -w fs.inotify.max_user_watches=524288
sudo sysctl -w fs.inotify.max_user_instances=512
# pour les conserver après redémarrage
printf 'fs.inotify.max_user_watches=524288\nfs.inotify.max_user_instances=512\n' | sudo tee /etc/sysctl.d/99-kind.conf
```

Puis `make down && make up`.

### Groupe docker

`permission denied while trying to connect to the Docker daemon socket` signifie que
l'utilisateur n'appartient pas au groupe `docker` :

```bash
sudo usermod -aG docker "$USER"
newgrp docker        # ou se déconnecter puis se reconnecter
docker ps
```

### Adresse IP de MLflow périmée

Le Service et les Endpoints `mlflow` de l'espace `nyc-taxi` portent l'adresse IP du
conteneur sur le réseau Docker `kind` (`scripts/mlflow-endpoints.sh`). Quand le
conteneur `nyc-taxi-mlflow` est recréé, cette adresse peut changer, et l'API comme les
Jobs ne joignent plus MLflow.

```bash
docker inspect -f '{{(index .NetworkSettings.Networks "kind").IPAddress}}' nyc-taxi-mlflow
kubectl --context kind-nyc-taxi -n nyc-taxi get endpoints mlflow -o jsonpath='{.subsets[0].addresses[0].ip}'
```

Si les deux adresses diffèrent, lancer `make deploy`, qui réapplique les Endpoints.

### localhost ou 127.0.0.1

Utiliser `127.0.0.1` dans toutes les adresses et dans `MLFLOW_TRACKING_URI`. Les ports
de kind ne sont ouverts que sur `127.0.0.1` (`infra/kind/cluster.yaml`), et `localhost`
peut d'abord se résoudre en `::1`, qui n'est pas servi. Le Makefile utilise déjà
`127.0.0.1` pour `MLFLOW_URI`, `API_URL` et `MONITOR_URL`.

### Autres erreurs au démarrage

- `docker network 'kind' not found` : lancer d'abord `make cluster-up`. Le réseau est
  créé par `kind`, et le conteneur MLflow s'y rattache.
- MLflow refuse la requête avec un en-tête Host invalide : l'appelant utilise un nom
  d'hôte absent de `--allowed-hosts` (`docker-compose.yml`). Utiliser `127.0.0.1:5000`
  ou `mlflow:5000`.
- `make push-local` échoue : vérifier que le conteneur de registre `kind-registry`
  tourne et écoute sur `localhost:5001`.
