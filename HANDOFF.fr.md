# Reprise du projet

[English](HANDOFF.md) · [Plan et critères de validation](PLAN.fr.md)

## Décisions à reprendre

VPS Platform est un dépôt neuf et indépendant. `odoo-vps` reste la référence pour les installations existantes et leurs procédures de reprise. Reprendre par petits morceaux le code qui a fait ses preuves, en conservant l’attribution de la licence MIT. Partir des exemples versionnés et laisser dans leur environnement d’origine la configuration locale, les secrets et les données.

Le legacy était facile à comprendre parce qu’une étape préparait Ubuntu et qu’une autre déployait l’application. Reprendre cette séparation avec Bash et Docker Compose. L’initialisation gère le compte Linux d’exploitation et une clé publique SSH explicite. Les plugins gèrent leurs comptes applicatifs et leurs utilisateurs de base de données. À la relance, conserver les clés SSH, les propriétaires, les permissions et la configuration en place. [Bootstrap historique](https://github.com/guepe/odoo-vps/blob/8ac72c08e6e5593063961c5829ae81de69556595/legacy/scripts/bootstrap.sh) · [Déploiement historique](https://github.com/guepe/odoo-vps/blob/8ac72c08e6e5593063961c5829ae81de69556595/legacy/scripts/deploy.sh)

Le socle doit fonctionner avec zéro application installée. Il prend en charge Docker, le répertoire de la plateforme et le réseau proxy partagé. Caddy est disponible quand un plugin publie une route. Les secrets, les réseaux de base de données et l’initialisation propres à chaque application relèvent de son plugin. Garder une liste courte et explicite de plugins intégrés. Les anciens contrôles et la route Caddy d’exemple supposaient la présence d’Odoo. C’est cette dépendance que le nouveau projet retire. [Ancien contrôle de configuration](https://github.com/guepe/odoo-vps/blob/8ac72c08e6e5593063961c5829ae81de69556595/scripts/check-platform.sh) · [Ancien exemple Caddy](https://github.com/guepe/odoo-vps/blob/8ac72c08e6e5593063961c5829ae81de69556595/platform/caddy/Caddyfile.example)

## Décisions pour les sauvegardes et l’exploitation

- Le socle coordonne la planification, les verrous, les empreintes, le stockage Restic et les tests isolés. Chaque plugin décrit ses données et la preuve qu’elles sont restaurables. Une application arrêtée qui possède encore des données reste dans l’inventaire de sauvegarde.
- Afficher séparément la dernière copie hors serveur réussie et la dernière restauration réussie depuis S3. Le test historique planifié avec `latest` utilise la copie locale. Pour vérifier la reprise depuis S3, il faut d’abord récupérer la sauvegarde choisie depuis le dépôt distant. [Script de sauvegarde](https://github.com/guepe/odoo-vps/blob/8ac72c08e6e5593063961c5829ae81de69556595/scripts/platform-backup.sh) · [Test de restauration](https://github.com/guepe/odoo-vps/blob/8ac72c08e6e5593063961c5829ae81de69556595/scripts/platform-restore-test.sh)
- Contrôler les composants attendus indépendamment du manifeste de l’archive. Une application omise doit faire échouer le contrôle. Réserver au nouveau projet ses noms Docker et un dépôt de sauvegarde dédié aux essais. [Contrôle de complétude d’origine](https://github.com/guepe/odoo-vps/blob/8ac72c08e6e5593063961c5829ae81de69556595/scripts/platform-restore-test.sh#L108-L150)
- La reprise de CouchDB comprend les données et `local.d`. Le contrôle HTTP vérifie que le service répond. La preuve attendue est la lecture authentifiée de la donnée témoin restaurée. [Fichier Compose de CouchDB](https://github.com/guepe/odoo-vps/blob/8ac72c08e6e5593063961c5829ae81de69556595/platform/couchdb/compose.yaml)
- Prévoir une procédure de reprise sur un VPS de remplacement et un test isolé de lecture des données restaurées. En cas de migration ou d’adoption plus tard, vérifier les anciens ensembles et les secrets requis par la procédure documentée. Pour une répétition qui lit un dépôt réel, utiliser une clé en lecture seule. [Guide de reprise d’origine](https://github.com/guepe/odoo-vps/blob/8ac72c08e6e5593063961c5829ae81de69556595/platform/REPRISE.fr.md)
- Valider l’usage des commandes en premier. Documenter en anglais et en français côte à côte. Reprendre le TUI ou la traduction des messages une fois le parcours en ligne de commande démontré.

## Où reprendre

Le premier commit `18371f3` a créé le dépôt local, les documents bilingues et les consignes partagées entre Codex et Claude. Le premier lot à coder couvre uniquement `init` et `status`. Suivre [AGENTS.md](AGENTS.md) et [les critères de validation du socle](PLAN.fr.md#1-préparer-un-vps-avec-zéro-application). Rendre compte du parcours opérateur, des contrôles réellement passés et de la validation sur VM qui reste à faire.
