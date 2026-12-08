# VPS Platform

[English](README.md)

Un socle léger pour l’auto-hébergement sur Ubuntu 24.04 avec Bash et Docker Compose. Préparez le VPS une fois, puis ajoutez les applications dont vous avez besoin.

## Installation

Sur un VPS Ubuntu 24.04 neuf, en root :

```bash
curl -fsSL https://raw.githubusercontent.com/guepe/vps-platform/main/install.sh | sudo bash
sudo vps-platform init --user NOM --ssh-key 'ssh-ed25519 AAAA...'
```

Le script ne fait que télécharger la plateforme et lier la commande `vps-platform` ; il ne touche jamais à Docker, aux utilisateurs ni aux clés. Relancez-le pour mettre à jour. Fixez une version avec `VPS_PLATFORM_REF=ETIQUETTE`. Lisez le script avant de l’envoyer à un shell : il est court.

## État du projet

Le premier lot livre un socle utilisable avec zéro application installée. Suivez le [guide de l’opérateur](OPERATOR.fr.md).

- `init` prépare le compte Linux d’exploitation, Docker Compose et les répertoires de la plateforme.
- `status` indique à l’opérateur si le socle est prêt.

CouchDB, WordPress et Odoo sont les plugins intégrés. [Lire le plan et les critères de validation.](PLAN.fr.md)

[Guide des plugins](PLUGINS.fr.md) · [Décisions et reprise du projet](HANDOFF.fr.md)

## Origine

VPS Platform est un projet indépendant qui s’appuie sur le retour d’expérience d’[odoo-vps](https://github.com/guepe/odoo-vps). Le dépôt d’origine reste la référence pour les installations existantes et les procédures de reprise. Voir le [registre de réutilisation](REUSE.fr.md) pour ce qui a été repris.
