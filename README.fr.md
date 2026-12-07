# VPS Platform

[English](README.md)

Un socle léger pour l’auto-hébergement sur Ubuntu 24.04 avec Bash et Docker Compose. Préparez le VPS une fois, puis ajoutez les applications dont vous avez besoin.

## État du projet

Ce dépôt contient le plan du projet. Le premier lot livrera un socle utilisable avec zéro application installée.

- `init` préparera le compte Linux d’exploitation, Docker Compose et les répertoires de la plateforme.
- `status` indiquera à l’opérateur si le socle est prêt.

CouchDB sera le premier plugin, suivi de WordPress et d’Odoo. [Lire le plan et les critères de validation.](PLAN.fr.md)

[Décisions et reprise du projet](HANDOFF.fr.md)

## Origine

VPS Platform est un projet indépendant qui s’appuie sur le retour d’expérience d’[odoo-vps](https://github.com/guepe/odoo-vps). Le dépôt d’origine reste la référence pour les installations existantes et les procédures de reprise.
