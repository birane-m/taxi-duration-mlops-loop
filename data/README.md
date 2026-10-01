# Données TLC

Source : [NYC TLC Trip Record Data](https://www.nyc.gov/site/tlc/about/tlc-trip-record-data.page),
fichiers mensuels des taxis jaunes au format Parquet.

`raw/` contient un fichier par mois, nommé `yellow_tripdata_<AAAA-MM>.parquet`.
Les fichiers sont téléchargés au premier besoin par `make data`, `make train` ou
`make replay`, puis réutilisés tels quels. Ils ne sont pas destinés à être ajoutés
au dépôt Git.

`manifest.json` enregistre, pour chaque mois téléchargé, l'adresse d'origine, la
taille en octets et l'empreinte SHA-256. Il permet de vérifier que les fichiers
utilisés sur une autre machine sont identiques. Il est versionné.

Seules quatre colonnes sont lues : l'heure de prise en charge, l'heure de dépose et
les deux zones. Le nettoyage calcule la durée et ne garde que les courses plausibles :
durée de 1 à 180 minutes, zones de 1 à 263 et prise en charge dans le mois. Chaque
mois est ensuite réduit à un échantillon de 300 000 courses au plus, tiré avec une
graine fixe.

Les centres des zones, nécessaires au calcul des distances, ne sont pas ici : ils
sont versionnés dans `src/nyc_taxi/resources/zone_centroids.csv` et se régénèrent
avec `make zones`.
