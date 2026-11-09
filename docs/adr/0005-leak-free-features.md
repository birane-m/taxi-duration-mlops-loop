# ADR 0005 : des variables sans fuite d'information

Statut : acceptée. Date : 26 octobre 2026.

## Contexte

La cible est `duration_min`. Plusieurs colonnes TLC ne sont connues qu'après la course :
`trip_distance` est mesurée par le taximètre, et `fare_amount`, `total_amount` et
l'heure de dépose découlent du trajet. Elles gonfleraient la précision hors ligne et
seraient inutilisables à la prise en charge, au moment où l'API est appelée.

## Décision

- Les variables sont connues à la prise en charge : identifiants des zones de départ et
  d'arrivée, heure, jour de la semaine, indicateur de fin de semaine, distance entre les
  centres des zones (`centroid_km`) et `same_zone`.
- `src/nyc_taxi/features.py` définit `FEATURES` et `FORBIDDEN` (`trip_distance`,
  `fare_amount`, `total_amount`, `tpep_dropoff_datetime`, `duration_min`).
- `tests/test_features.py` vérifie que les deux listes ne se recoupent pas : une fuite
  fait échouer l'intégration continue.
- L'apprentissage, le rejeu et l'API appellent tous `build_features`.

## Conséquences

- L'erreur hors ligne est une estimation honnête de ce que l'API obtient à la prise en charge.
- La distance entre centres remplace la distance réellement parcourue, inconnue. Cela
  coûte un peu de précision.
- Le test ne protège la liste que tant qu'elle est tenue à jour : vérifier chaque
  nouvelle colonne par rapport à la règle de la prise en charge.
- Le fichier des centres étant versionné, l'API n'a pas besoin du fichier de formes au fonctionnement.
