# ADR 0004 : pas d'export ONNX

Statut : acceptée. Date : 26 octobre 2026.

## Contexte

Le modèle est un booster LightGBM. ONNX permettrait d'utiliser ONNX Runtime dans l'API,
mais le modèle utilise des variables catégorielles (`PULocationID`, `DOLocationID`)
aux catégories fixes `range(1, 264)`. Le convertisseur devrait les reproduire exactement
pour que l'apprentissage et le service donnent les mêmes résultats.

## Décision

- Servir directement le booster LightGBM par `nyc_taxi.model.predict`. Le rejeu, l'API
  et les tests partagent ce même chemin de code.
- Les artefacts restent `model.txt` et `meta.json` (`save_model_dir` / `load_model_dir`).

## Conséquences

- Pas d'étape de conversion, pas de seconde implémentation des catégories, et pas
  d'écart entre apprentissage et service introduit par un convertisseur.
- L'image de l'API a besoin du moteur LightGBM et de `libgomp1`, un coût faible déjà payé.
- Aucun gain de latence d'ONNX Runtime n'a été mesuré, et aucun problème de latence n'a
  été observé par rapport à l'objectif p95 (300 ms, voir `docs/slo.md`). L'optimisation
  n'est pas encore justifiée.
- À revoir si le modèle passe sur un environnement sans LightGBM, ou si la latence
  mesurée devient le point de blocage.
