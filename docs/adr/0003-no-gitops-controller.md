# ADR 0003 : pas de contrôleur GitOps

Statut : acceptée. Date : 26 octobre 2026.

## Contexte

ArgoCD ou Flux synchroniseraient `infra/k8s/` depuis Git. Le projet a un seul cluster
(kind, sur la machine de développement) et un seul utilisateur. La promotion d'un
modèle n'est pas une modification de manifeste : une nouvelle version est promue en
déplaçant l'alias MLflow `champion`, que l'API consulte.

## Décision

- Déployer avec `kubectl apply -k` (`make deploy`) et Helm (`make monitoring-up`), pilotés par Make.
- La promotion passe par l'alias MLflow. L'API le lit au démarrage puis toutes les
  `MODEL_POLL_SECONDS` : aucun commit n'est nécessaire pour changer le modèle servi.
- L'intégration continue vérifie les manifestes indirectement, par le job `kind-smoke`
  qui applique `overlays/ci` et attend la fin du déploiement.

## Conséquences

- Moins de pièces : pas de contrôleur, pas de boucle de synchronisation, pas de seconde source de vérité.
- Le cluster peut s'écarter de Git. `make deploy` est l'étape de remise en conformité.
- Le cycle de vie du modèle n'est pas dans l'historique Git. L'historique des alias
  MLflow et `reports/promotions.jsonl` en tiennent lieu.
- Avec plusieurs clusters, il faudrait revoir cette décision : ArgoCD deviendrait rentable.
