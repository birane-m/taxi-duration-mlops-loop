# ADR 0002 : réentraîner sur l'erreur, pas sur la dérive

Statut : acceptée. Date : 26 octobre 2026.

## Contexte

Le réentraînement est souvent déclenché par la dérive des données, parce que les
étiquettes arrivent tard ou jamais. Ici, les données TLC contiennent la durée réelle
des courses : l'erreur se mesure donc à chaque mois rejoué. La part de variables en
dérive selon Evidently s'élève presque chaque mois à cause des effets saisonniers
(jour de la semaine, heure, choc de mars-avril 2020), même quand le modèle reste précis.

## Décision

- Le déclencheur est l'erreur du modèle lui-même : `model_mae_latest > model_ref_mae * 1.15`
  (`ModelMaeDegraded`, dans `infra/k8s/components/monitoring/monitoring.yaml`).
- Le rejeu joint les durées réelles par `request_id` et envoie l'erreur au moniteur
  (`POST /evaluations`).
- La dérive Evidently reste calculée et conservée (`reports/drift/{month}.html`, jauge
  `drift_share_latest`). C'est un outil de diagnostic pour analyser une dégradation,
  pas un déclencheur.

## Conséquences

- Un réentraînement n'a lieu que lorsque le modèle est mesurablement moins bon : l'alerte garde son sens.
- Cette conception suppose des étiquettes. Avec des étiquettes tardives, il faudrait
  un Job d'évaluation différée, hors du périmètre.
- La dérive pourrait prévenir plus tôt, mais rien n'agit sur elle. C'est assumé : elle
  se déclenche trop souvent pour être exploitable.
- Le facteur de 15 % (`DEGRADATION_FACTOR`) est un seuil fixe, pas un test statistique.
