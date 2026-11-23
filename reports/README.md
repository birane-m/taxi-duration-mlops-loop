# Résultats du rejeu

Les fichiers de ce dossier proviennent du dernier rejeu de février à juillet 2020
à travers le cluster (`make replay-live`). Ils sont produits par le code, donc
rédigés en anglais.

| Fichier | Contenu |
| --- | --- |
| `replay.md` | Tableau par mois : version servie, erreur du modèle, erreur de la référence, erreur de référence du modèle, part de variables en dérive, dégradation et promotion |
| `history.json` | Les mêmes informations au format JSON, avec le nombre de courses évaluées |
| `mae_by_month.png` | Erreur du modèle et de la référence par mois ; une ligne verticale marque chaque promotion |
| `promotions.jsonl` | Une ligne par réentraînement : versions concernées, erreurs comparées, décision |
| `drift/<mois>.html` | Rapport Evidently comparant les variables et prédictions du mois à celles de janvier |

Correspondance des colonnes de `replay.md` :

| Colonne | Signification |
| --- | --- |
| `version` | Version du modèle qui a servi les prédictions du mois |
| `MAE` | Erreur absolue moyenne du modèle, en minutes |
| `baseline MAE` | Erreur de la médiane par trajet apprise sur janvier |
| `ref MAE` | Erreur de validation du modèle servi ; le seuil d'alerte vaut 1,15 fois cette valeur |
| `drift share` | Part des variables jugées en dérive par Evidently |
| `degraded`, `promoted` | Le mois a déclenché l'alerte ; un nouveau modèle a été promu |

Dans `promotions.jsonl`, `champion_mae` et `challenger_mae` sont mesurées sur les
jours du mois dégradé qu'aucun des deux modèles n'a vus. Elles ne sont donc pas
directement comparables à la colonne `MAE` de `replay.md`, calculée sur le mois entier.

Les réentraînements plus récents ajoutent `baseline_mae`, l'erreur sur ces mêmes jours
d'une médiane apprise sur les mêmes courses que le challenger, et `beats_baseline`. Les
deux lignes actuelles, issues du rejeu de 2020, sont antérieures à cette règle et ne
contiennent pas ces champs.

`make clean` supprime ces résultats, en gardant ce README. Un nouveau rejeu les régénère.
