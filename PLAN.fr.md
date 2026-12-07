# Plan de mise en œuvre

[Accueil du projet](README.fr.md) · [English](PLAN.md)

Ce plan décrit le fonctionnement visé. Le premier lot livre un socle
utilisable sur un VPS Ubuntu 24.04 vierge. Les applications s’ajoutent
ensuite sous forme de plugins distincts.

Le backlog Scrum (épiques, user stories, roadmap et journal de sprint) est
tenu dans un document vivant : [VPS Platform · Backlog SCRUM](https://claude.ai/artifact/WrgEzJcwK9ZxLxGsU6Dmay). Il est
mis à jour à la fin de chaque sprint.

## 1. Préparer un VPS avec zéro application

- `init` requiert les privilèges d’administration. Il crée
  ou réutilise le compte Linux d’exploitation désigné, configure son accès
  avec la clé publique SSH choisie, met Docker et Compose à disposition
  et prépare le répertoire de la plateforme et le réseau proxy partagé.
  Une relance conserve les comptes, les clés, les permissions et la
  configuration déjà en place.
- `status` s’exécute sous le compte d’exploitation. Il vérifie l’accès à
  Docker et Compose, le répertoire de la plateforme et le réseau proxy.
  Il indique « Socle prêt · aucune application installée » quand les
  contrôles réussissent. Si la préparation est incomplète, il indique le
  contrôle en échec.
- Caddy sert de point d’entrée commun quand un plugin doit publier une route.
  Un socle avec zéro application est livré sans identifiants applicatifs,
  routes publiées ni tâches applicatives planifiées.

**Preuve à montrer.** Initialiser une VM Ubuntu 24.04 jetable, puis se
reconnecter en SSH sous le compte d’exploitation prévu. Contrôler son accès
et le résultat de `status`. Relancer l’initialisation et retrouver la
même identité du compte, les mêmes clés, la configuration et les permissions.
Vérifier que le socle tourne avec zéro application.

## 2. Ajouter CouchDB seul

Le plugin prépare ses propres identifiants, son répertoire de données et son
service Compose. L’accès est privé par défaut. L’opérateur voit si le service
est prêt et comment y accéder.

**Preuve à montrer.** Sur une VM jetable avec CouchDB seul, écrire une donnée
témoin, la sauvegarder dans un dépôt S3 de test dédié, récupérer cette
sauvegarde et la restaurer en environnement isolé. Relire la donnée depuis
l’instance restaurée et afficher l’identifiant et la source de la sauvegarde.

## 3. Ajouter deux sites WordPress

Le premier site démarre le service MariaDB du plugin. Le second utilise
la même instance MariaDB avec sa propre base, son utilisateur de base de
données, ses fichiers et sa route. L’opérateur termine la mise en service
de chaque site dans le navigateur.

**Preuve à montrer.** Afficher les deux sites et vérifier que chacun utilise
une base et des identifiants dédiés. Montrer comment retrouver chaque site
dans l’inventaire des sauvegardes.

## 4. Ajouter Odoo avec PostgreSQL

Commencer par une installation neuve. Le plugin prend en charge PostgreSQL,
le filestore et la configuration des addons. La migration depuis un Odoo
existant et la reprise depuis une sauvegarde ont chacune leur procédure.

**Preuve à montrer.** Se connecter à une nouvelle installation Odoo et
vérifier que ses données sont toujours présentes après un redémarrage.
Valider la migration et la reprise séparément avant de s’appuyer sur ces
procédures.

## Répartition des responsabilités

Chaque plugin s’appuie sur un petit point d’entrée Bash et une configuration
Compose explicite. Le socle coordonne la planification, le stockage des
sauvegardes et les tests de restauration. Les plugins déterminent quoi
sauvegarder et comment vérifier les données restaurées. On reprend
les mécanismes éprouvés lorsqu’ils s’appliquent. Les installations existantes
et leurs procédures de reprise restent gérées dans leur projet d’origine.
[Référence odoo-vps](https://github.com/guepe/odoo-vps)
