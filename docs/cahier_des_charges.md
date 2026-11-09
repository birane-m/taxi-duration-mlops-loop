# Projet NYC Taxi MLOps : cadrage et cahier des charges

**Version 1.0 · 9 novembre 2026 · Documentation en français et réorganisation du dépôt**  
**Porteur : Papa Birane Mbengue**  
**Projet : prédiction de la durée des courses de taxi à New York et boucle MLOps fermée, TLC 2020**

Ce document rassemble le cadrage du projet et les décisions qui le structurent. Les
décisions d'architecture, prises le 26 octobre 2026, sont consignées dans les ADR de
`docs/adr/` ; ce cahier des charges les reprend et renvoie vers elles.

## 1. Finalité du projet

Construire une plateforme MLOps reproductible sur des données publiques réelles,
qui montre une boucle complète : servir un modèle, mesurer son erreur en
production, alerter, réentraîner et promouvoir un nouveau modèle sans intervention.

Le résultat attendu comporte trois dimensions : un modèle honnête, sans fuite
d'information, qui bat une référence simple ; une plateforme locale qui tourne
sans coût ; une documentation qui permet de comprendre, relancer et exploiter
l'ensemble.

La qualité du modèle n'est pas le but principal. Un modèle simple suffit tant qu'il
bat la référence et que la boucle autour de lui fonctionne et se vérifie.

## 2. Problématique et population étudiée

> Peut-on estimer la durée d'une course de taxi jaune à New York au moment de la
> prise en charge, et garder cette estimation fiable lorsque les conditions de
> circulation changent brutalement ?

**Unité : la course.** Une ligne représente un trajet enregistré par la TLC, entre
une zone de prise en charge et une zone de dépose.

La période couvre janvier à juillet 2020. Elle contient un changement brutal et
documenté, la crise sanitaire de mars-avril 2020, qui sert de test grandeur nature
pour la détection de la dégradation et le réentraînement.

Le modèle est appelé au moment de la prise en charge. Seules les informations
disponibles à cet instant peuvent être utilisées.

## 3. Choix établis et limites de périmètre

| Élément | Position retenue | Référence |
| --- | --- | --- |
| Source | Fichiers mensuels Parquet des taxis jaunes TLC | `data/manifest.json` |
| Période | Janvier 2020 pour l'apprentissage, février à juillet 2020 pour le rejeu | `src/nyc_taxi/config.py` |
| Unité | Une ligne par course | `src/nyc_taxi/data.py` |
| Cible | Durée en minutes entre la prise en charge et la dépose | `src/nyc_taxi/features.py` |
| Modèle | LightGBM, objectif L1, servi directement sans conversion | ADR 0004 |
| Référence | Médiane par trajet et par heure, avec deux niveaux de repli | `src/nyc_taxi/baseline.py` |
| Plateforme | Locale : kind pour l'API, le moniteur et les Jobs ; Docker Compose pour MLflow | ADR 0001 |
| Déclencheur du réentraînement | Dégradation de l'erreur, pas la dérive | ADR 0002 |
| Déploiement | `kubectl apply -k` et Helm pilotés par Make, sans contrôleur GitOps | ADR 0003 |
| Cloud, ONNX, étiquettes tardives | Hors périmètre | ADR 0001, 0002, 0004 |

## 4. Préparation des données : exigences

| Exigence | Règle de travail | Preuve attendue |
| --- | --- | --- |
| Traçabilité | Conserver l'adresse, la taille et l'empreinte de chaque fichier téléchargé | `data/manifest.json` |
| Colonnes lues | Lire seulement l'heure de prise en charge, l'heure de dépose et les deux zones | `RAW_COLUMNS` dans `data.py` |
| Plausibilité | Durée entre 1 et 180 minutes, zones de 1 à 263, prise en charge dans le mois | `clean()` dans `data.py`, `tests/test_data.py` |
| Identifiant | Un `request_id` stable par course, pour joindre prédictions et durées réelles | `tests/test_data.py` |
| Échantillon | 300 000 courses par mois au plus, tirage reproductible (graine 42) | `SAMPLE_ROWS` dans `config.py` |

## 5. Variables du modèle

| Variable | Connue à la prise en charge | Rôle |
| --- | --- | --- |
| `PULocationID`, `DOLocationID` | Oui | Zones de départ et d'arrivée, catégorielles |
| `hour`, `dow`, `is_weekend` | Oui | Heure, jour de la semaine et fin de semaine |
| `centroid_km` | Oui | Distance entre les centres des deux zones |
| `same_zone` | Oui | Départ et arrivée dans la même zone |
| `trip_distance`, `fare_amount`, `total_amount`, heure de dépose | **Non** | Interdites |

Les variables interdites sont listées dans `FORBIDDEN` (`src/nyc_taxi/features.py`).
Un test vérifie qu'aucune n'apparaît parmi les variables du modèle. La même fonction
`build_features` est utilisée pour l'apprentissage, le rejeu et l'API.

## 6. Protocole d'évaluation et de promotion

| Étape | Règle |
| --- | --- |
| Validation du champion | Les 10 % les plus récents de janvier ; leur erreur devient l'erreur de référence du modèle |
| Contrôle mensuel | Erreur du modèle sur le mois rejoué, comparée à 1,15 × l'erreur de référence |
| Apprentissage du challenger | Janvier et les 75 premiers pour cent des jours du mois dégradé |
| Comparaison | Champion et challenger évalués sur les jours restants du mois, vus par aucun des deux |
| Promotion | Le challenger devient champion s'il réduit l'erreur d'au moins 2 % |
| Contrôle en intégration continue | Le modèle doit battre la référence sur les 20 % les plus récents de l'échantillon figé |

Les modèles ne sont jamais modifiés dans le registre. Une promotion ou un retour en
arrière consiste seulement à déplacer l'alias `champion`.

## 7. Critères de réussite

| Critère | Mesure | Statut |
| --- | --- | --- |
| Le modèle bat la référence | MAE inférieure à la médiane par trajet, en intégration continue et à chaque mois rejoué | Atteint sur les six mois |
| La dégradation est détectée | `ModelMaeDegraded` se déclenche lorsque l'erreur dépasse le seuil | Atteint en avril et juillet 2020 |
| Le réentraînement est automatique | Job Kubernetes créé par l'alerte, sans action manuelle | Atteint |
| La promotion est contrôlée | Comparaison sur des jours inédits, marge de 2 % | Atteint : v2 en avril, v3 en juillet |
| La plateforme se relance | `make up`, `make train`, `make replay-live` depuis une machine vierge | Documenté |
| L'exploitation est décrite | Une procédure par alerte et pour le retour en arrière | `docs/runbook.md` |

Les objectifs de service de l'API et du modèle, avec leurs écarts connus, sont dans
`docs/slo.md`.

## 8. Limites assumées

- Le seuil de dégradation est fixe ; il ne repose pas sur un test statistique.
- La promotion ne vérifie pas que le challenger bat encore la référence.
- La disponibilité visée de 99 % n'a pas d'alerte dédiée.
- Les résultats proviennent d'un seul rejeu sur des échantillons mensuels.
- La plateforme tourne sur un seul nœud ; elle n'est pas conçue pour le cloud en l'état.

## 9. Pistes d'évolution

| Piste | Intérêt | Point de départ |
| --- | --- | --- |
| Vérifier la référence lors de la promotion | Fermer l'écart connu de l'objectif 4 | `retrain()` dans `src/nyc_taxi/pipeline.py` |
| Alerte sur le budget d'erreur de disponibilité | Fermer l'écart connu de l'objectif 1 | `infra/k8s/components/monitoring/monitoring.yaml` |
| Répéter le rejeu avec plusieurs graines | Mesurer la variabilité des résultats | `SAMPLE_ROWS` et `seed` dans `config.py` |
| Évaluation différée | Gérer des étiquettes qui arrivent tard | ADR 0002 |
