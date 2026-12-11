# Guide de l’opérateur

[Accueil du projet](README.fr.md) · [English](OPERATOR.md)

Préparez un VPS Ubuntu 24.04 vierge, puis vérifiez qu’il est prêt. Aucune application n’est installée à cette étape.

> **Qui lance quoi.** `init` et les commandes `schedule` demandent root (`sudo`). Tout le reste se lance avec le compte **opérateur** créé par `init`. En root, `status`, `plugin list|status` et `plugin run wordpress wp ...` fonctionnent, mais les commandes qui écrivent (`plugin install`, `backup run`, `restore`, `monitor run`...) refusent et affichent la commande à utiliser, par exemple `sudo -u ops vps-platform backup run` : des fichiers et conteneurs créés par root ne pourraient plus être modifiés ensuite par l’opérateur.

## 1. Initialiser le VPS

Copiez ce dépôt sur le serveur, puis lancez `init` en administrateur avec le nom du compte opérateur et sa clé publique SSH :

```bash
sudo bin/vps-platform init --user ops --ssh-key ~/.ssh/id_ed25519.pub
```

`--ssh-key` accepte un chemin vers un fichier `.pub` ou la clé elle-même. Pour voir ce que `init` ferait sans rien changer, ajoutez `--dry-run` (pas besoin de `sudo`) : chaque étape est listée « Would … » ou « … kept as is ».

`init` :

- crée le compte Linux, ou le réutilise s’il existe, et autorise la clé ;
- installe Docker et Compose s’ils manquent, et ajoute le compte au groupe `docker` ;
- crée `/opt/vps-platform` et le réseau Docker `vps-platform-proxy`.

Relancer `init` est sans danger. Il conserve le compte, les clés, les permissions et les répertoires existants, et n’ajoute la clé que si elle n’est pas déjà autorisée. Une nouvelle clé s’ajoute à côté des existantes ; aucune n’est retirée.

`init` ne met pas les paquets à jour et ne configure ni pare-feu ni démon SSH. Faites-le séparément.

## 2. Vérifier la plateforme

Reconnectez-vous en SSH avec le compte opérateur pour que le groupe `docker` s’applique, puis lancez :

```bash
bin/vps-platform status
```

Quand tous les contrôles réussissent, la commande affiche `Platform ready · no applications installed`. Si un contrôle échoue, la ligne qui commence par `[FAIL]` le nomme et indique quoi faire.

## 3. Sauvegarder

Les sauvegardes utilisent [Restic](https://restic.net). Le dépôt est hors du serveur, dans S3, et rien n’est conservé en local. Chaque application a son instantané, étiqueté `app:NOM`. Une application arrêtée dont le répertoire existe encore sous `apps/` est sauvegardée aussi. Sans application, l’exécution ne fait rien et réussit.

Placez les réglages du dépôt dans un fichier lisible par vous seul (mode 0600), hors de Git :

```text
S3_ENDPOINT=https://s3.eu-west-1.amazonaws.com
S3_BUCKET=mon-bucket-de-sauvegarde
S3_ACCESS_KEY_ID=...
S3_SECRET_ACCESS_KEY=...
```

`S3_REGION` (par défaut `eu-west-1`) et `S3_PREFIX` (par défaut `restic`) sont facultatifs. Puis, avec le compte opérateur :

```bash
bin/vps-platform backup setup --from-file ~/s3.env   # crée le mot de passe et le dépôt
bin/vps-platform backup run                          # sauvegarde toutes les applications maintenant
bin/vps-platform backup status                       # dernière exécution, dernier succès, derniers instantanés
sudo bin/vps-platform backup schedule --user ops     # tous les jours à 03:00 (--time HH:MM pour changer)
```

Supprimez ensuite le fichier d’import. `setup` enregistre les réglages et un mot de passe de dépôt généré dans `/opt/vps-platform/backup/backup.env` (0600). **Gardez une copie de `RESTIC_PASSWORD` hors du serveur : sans lui, aucune sauvegarde ne peut être restaurée.** Une exécution prend un verrou, donc deux exécutions ne se chevauchent jamais, et elle vérifie le dépôt ensuite. Un échec est consigné et n’efface jamais la date du dernier succès. Lancez `schedule` depuis une copie du dépôt que l’opérateur peut lire, pas depuis `/root`.

### Tester une restauration

```bash
bin/vps-platform backup restore-test              # toutes les applications
bin/vps-platform backup restore-test --app NOM    # une application (ajoutez --snapshot ID pour un instantané précis)
```

Le test récupère le dernier instantané de chaque application **depuis le dépôt** (jamais depuis un cache local), le restaure dans un répertoire isolé sous `/opt/vps-platform/backup/` avec la vérification de contenu de Restic, puis demande au plugin de vérifier ses propres données. Une application sans instantané échoue : aucune ne peut être ignorée en silence. Le rapport nomme l’instantané et le dépôt d’où il vient, et le répertoire est supprimé ensuite (`--keep` le conserve). `backup status` montre la dernière copie hors serveur réussie et le dernier test de restauration réussi comme deux résultats séparés.

### Rétention : combien de sauvegardes sont conservées

Sans politique, le dépôt grossirait sans fin. Après **chaque sauvegarde complète réussie**, la plateforme oublie les anciens instantanés et élague le dépôt, comme le faisait `odoo-vps` : pour **chaque application**, elle garde le plus récent instantané de chacun des **7 derniers jours**, des **4 dernières semaines** et des **12 derniers mois**. Rien n’est élagué après une sauvegarde en échec, après une sauvegarde partielle (`backup run --app`), ni pendant qu’une sauvegarde tourne. Avant l’élagage, le dépôt est vérifié (un dépôt abîmé n’est jamais élagué), puis les verrous laissés par une sauvegarde interrompue (périmés depuis plus de 30 minutes) sont retirés ; le verrou d’une sauvegarde réellement en cours est laissé en place. Le plus récent instantané de chaque application est toujours conservé, ainsi que les marqueurs de retrait que laisse `vps-platform remove`.

Pour changer les nombres, ajoutez-les à `/opt/vps-platform/backup/backup.env` (le fichier de réglages, mode 0600) :

```
BACKUP_KEEP_DAILY=7        # au moins 1
BACKUP_KEEP_WEEKLY=4
BACKUP_KEEP_MONTHLY=12
```

```bash
vps-platform backup retention --dry-run   # montre ce qui serait supprimé ; strictement en lecture seule
vps-platform backup retention             # applique la politique maintenant
vps-platform backup status                # affiche la politique et sa dernière application
```

**L’élagage est irréversible.** Sur un dépôt qui contient déjà beaucoup d’instantanés, lancez `backup retention --dry-run` avant la première sauvegarde nocturne qui suit une mise à jour. Si l’élagage lui-même échoue, la sauvegarde est tout de même faite, `backup status` le dit et la surveillance signale un problème, pour que le dépôt ne grossisse pas sans qu’on le voie. Les instantanés d’une application retirée sont réduits par la même politique, mais ses derniers jours sont gardés : pour les effacer du dépôt, oubliez-les avec Restic directement.

### Gardez une copie du mot de passe Restic hors du serveur

Sans le mot de passe rien du dépôt ne peut être lu, même avec les clés S3 : perdre le serveur et le mot de passe en même temps fait perdre les sauvegardes. Deux commandes font la copie et la prouvent :

```bash
vps-platform backup export-key --to ~/recovery.env   # une copie 0600 des réglages ; n’écrase jamais un fichier
# déplacez-la hors du serveur (gestionnaire de mots de passe, disque chiffré), supprimez-la ici, puis :
vps-platform backup confirm-key                      # collez votre copie (masquée) ; ou : --file recovery.env
```

`confirm-key` compare **votre copie** au vrai mot de passe et n’enregistre la date que si elles sont identiques : la confirmation est une vérification, pas une promesse. Le mot de passe n’est jamais affiché. `backup status` indique `Password copy: confirmed ...` ou `NOT confirmed`, et la surveillance signale un problème tant qu’il n’est pas confirmé. Un serveur monté par `backup setup --from-file` avec un fichier de réglages qui contient déjà le mot de passe (une reprise) est confirmé d’office : ce mot de passe vient de l’extérieur.

## 4. Publier une application

Caddy est le point d’entrée public et ne tourne que tant qu’une route existe. Sans route, il n’y a pas de Caddy et les ports 80 et 443 restent fermés. Les plugins publient leur propre route ; à la main :

```bash
bin/vps-platform caddy publish NOM app.example.org nom-du-conteneur:8080
bin/vps-platform caddy status
bin/vps-platform caddy unpublish NOM
```

La cible est un nom de conteneur et un port sur le réseau `vps-platform-proxy`. La première route démarre Caddy, les suivantes le rechargent, et retirer la dernière l’arrête. Des réglages facultatifs se placent dans `/opt/vps-platform/caddy/settings.env` (mode 0600) : `CADDY_EMAIL` pour le contact des certificats, et `CADDY_TLS_INTERNAL=yes` pour utiliser l’autorité de certification propre à Caddy sur un réseau de test ou privé. Le nom d’hôte doit déjà pointer vers le serveur.

## 5. CouchDB

```bash
bin/vps-platform plugin install couchdb
bin/vps-platform plugin status couchdb
```

`install` crée un compte administrateur dont le mot de passe est généré dans `/opt/vps-platform/apps/couchdb/settings.env` (mode 0600, jamais affiché) et démarre CouchDB. Il est privé : il écoute uniquement sur `127.0.0.1:5984` du serveur (modifiable avec `COUCHDB_ADDRESS` dans ce fichier, jamais vers une adresse publique). Pour l'atteindre depuis un navigateur ou Obsidian LiveSync, publiez une route : `bin/vps-platform caddy publish couchdb HOTE couchdb-app:5984`. Relancer `install` conserve les identifiants et les données.

Les données sont dans `/opt/vps-platform/apps/couchdb/data`, donc la sauvegarde nocturne les couvre. Le test de restauration démarre la copie restaurée dans un conteneur isolé, sans réseau, s'y connecte avec les identifiants restaurés et indique combien de bases et de documents il a relus.

## 6. WordPress

```bash
bin/vps-platform plugin install wordpress SITE HOTE     # SITE : minuscules, chiffres, tirets
bin/vps-platform plugin status wordpress
```

Le premier site démarre aussi la MariaDB partagée. Chaque site suivant la réutilise avec sa propre base, son propre utilisateur de base (droits sur cette base seulement, aucun droit d’administration), son propre fichier de mot de passe et ses propres fichiers. `HOTE` publie le site par Caddy (HTTPS) ; sans lui, le site tourne sans route publique, et relancer `install` avec un hôte en ajoute une. Vous terminez la configuration de chaque site dans le navigateur. Relancer `install` conserve les mots de passe et les fichiers.

MariaDB n’a aucun port publié : seuls les sites l’atteignent, sur un réseau privé.

**Importer un site existant.** Reprenez un site d’un autre hébergeur : son dump de base et ses fichiers.

```bash
vps-platform plugin install wordpress SITE HOTE        # d’abord un site vide
vps-platform plugin run wordpress import SITE export.sql.gz site.tar.gz
# un export en deux fichiers : listez les dumps dans l’ordre, l’archive en dernier
vps-platform plugin run wordpress import SITE structure.sql.bz2 data.sql.bz2 site.tar.bz2
vps-platform plugin run wordpress wp SITE search-replace 'https://ancien.exemple' 'https://nouveau.exemple' --skip-columns=guid
```

Déposez les fichiers sur le serveur dans un dossier lisible par l’opérateur (par exemple `/home/ops/import`). Le dump peut être brut, `.gz`, `.bz2` ou `.xz` (donnez plusieurs dumps, dans l’ordre, quand l’hébergeur a séparé l’export en un fichier de structure et un fichier de données), ainsi que l’archive tar (le zip est refusé : convertissez-le en tar). Les formats sont vérifiés d’après le contenu des fichiers, **avant** toute action : un fichier qui n’est pas du SQL, pas un tar, ou un zip, ne vide jamais une base. L’import :

- détecte le **préfixe des tables** du dump (`wp_`, `xyz_`...) et le garde dans les réglages du site, donc les sauvegardes et reprises l’utilisent aussi ;
- charge la base avec l’**utilisateur de base propre au site**, sans les clauses `CREATE DATABASE`, `USE` et `DEFINER` de l’ancien hébergeur ;
- reprend un **site complet** (cœur de WordPress, extensions, thèmes, médias) dans l’archive, même placé dans un dossier comme `public_html/`, mais conserve le `wp-config.php` de cette plateforme : les identifiants de base de l’ancien hébergeur n’arrivent jamais. Si l’archive ne contient qu’un dossier `wp-content`, seul celui-ci est remplacé ;
- signale les chemins de l’ancien hébergeur dans `.htaccess` et `.user.ini`.

Un site qui contient déjà des données est **refusé** sauf avec `--replace`. Même alors, rien n’est perdu : la base et les fichiers actuels sont gardés dans `apps/wordpress/import-previous/SITE-DATE/` (supprimez-le quand vous n’en avez plus besoin), et si l’import de la base échoue, l’ancienne base est remise en place. Le site est arrêté pendant l’import et la prochaine sauvegarde inclut le site importé. Changez ensuite l’adresse avec la commande `search-replace` ci-dessus (essayez d’abord avec `--dry-run`).

**WP-CLI.** Lancez n’importe quelle commande WP-CLI sur un site :

```bash
vps-platform plugin run wordpress wp SITE plugin list
vps-platform plugin run wordpress wp SITE option get siteurl
vps-platform plugin run wordpress wp SITE search-replace 'https://ancien.exemple' 'https://nouveau.exemple' --skip-columns=guid
vps-platform plugin run wordpress wp SITE core update
```

Chaque commande s’exécute dans un conteneur `wordpress:cli` éphémère, sous le compte opérateur, avec les fichiers de ce site et son seul utilisateur de base : elle ne peut pas lire la base d’un autre site, ne publie aucun port et n’est pas sur le réseau proxy. Le code de sortie de la commande est transmis, ce qui permet de l’utiliser dans des scripts. Changez l’image avec `WORDPRESS_CLI_IMAGE` dans `apps/wordpress/settings.env`.

**Sauvegarde.** Les fichiers vivants de MariaDB ne sont jamais copiés (la copie d’une base en marche n’est pas cohérente). Avant chaque sauvegarde, le plugin écrit un dump cohérent par site (`apps/wordpress/dumps/SITE/db.sql`, avec les droits de l’utilisateur), puis la plateforme enregistre les dumps, les fichiers des sites et `inventory.txt`. Si un dump échoue, WordPress n’est pas sauvegardé cette nuit-là et `backup run` le signale ; les autres applications le sont quand même. Chaque site a son propre dump : un site pourra être restauré sans toucher aux autres, mais cette procédure de reprise n’est pas encore écrite.

```bash
bin/vps-platform backup inventory wordpress   # sites, hôtes, bases de l’instantané le plus récent, lus depuis le dépôt
```

Le test de restauration importe chaque dump restauré dans une MariaDB jetable sans réseau et indique, pour chaque site, les tables et l’adresse relues.

## 7. Odoo

```bash
bin/vps-platform plugin install odoo [HOTE]
bin/vps-platform plugin status odoo
```

Cette commande installe un Odoo neuf (image `odoo:19.0`) avec son propre PostgreSQL (`postgres:16`). Il est privé (`127.0.0.1:8069`, modifiable avec `ODOO_ADDRESS` dans `apps/odoo/settings.env`) ; donnez un `HOTE` pour le publier par Caddy (HTTPS). Ouvrez l’adresse et créez la base dans le navigateur avec le **mot de passe maître** généré par `install` dans `apps/odoo/settings.env` (jamais affiché). Relancer `install` conserve les mots de passe, les bases et les fichiers.

Pour empêcher de créer, dupliquer, supprimer ou télécharger des bases depuis le navigateur une fois la vôtre créée, mettez `ODOO_LIST_DB=no` dans `apps/odoo/settings.env` et relancez `install` (Odoo redémarre ; la page du gestionnaire reste visible mais ses opérations sont refusées).

**Vos propres addons.** Mettez-les dans `/opt/vps-platform/apps/odoo/addons` (dans le conteneur ce dossier s’appelle `/mnt/extra-addons`, le chemin que vous voyez dans `odoo.conf`). Un dépôt de modules peut simplement y être cloné, avec le compte opérateur :

```bash
cd /opt/vps-platform/apps/odoo/addons
git clone URL mes-addons                # chaque module est un dossier avec un __manifest__.py
vps-platform plugin install odoo        # ajoute le dossier à addons_path et redémarre Odoo
```

Chaque dossier de `addons/` qui contient des modules est ajouté automatiquement à `addons_path` (les dossiers cachés comme `.git`, les dossiers sans module et les noms avec espaces sont écartés, et ceux qui sont ignorés sont signalés). Un module placé directement dans `addons/` fonctionne aussi. Après un `git pull` qui ajoute des modules à un dépôt déjà listé, redémarrez Odoo ; après un nouveau clone, relancez `plugin install odoo`. Puis, dans Odoo en mode développeur, utilisez « Mettre à jour la liste des applications ». Un module qui a besoin d’un paquet Python (par exemple `openai`) l’exige dans l’**image** : ajoutez-le au fichier de dépendances dont l’image est construite, et reconstruisez l’image ; cloner n’installe aucun paquet. Tout ce qui est dans `addons/` fait partie de la sauvegarde nocturne, y compris les dossiers `.git` (donc leurs adresses de dépôt distantes).

**Une image Odoo personnalisée.** Si vos addons ont besoin de paquets Python (`openai`, `lxml`...), construisez votre propre image. Sa recette vit dans `apps/odoo/image/` (un `Dockerfile` et `addons-requirements.txt`) : elle fait donc partie de la sauvegarde :

```bash
vps-platform plugin run odoo image-init       # crée apps/odoo/image/ à partir d’un modèle
# modifiez apps/odoo/image/addons-requirements.txt (les paquets dont vos addons ont besoin)
vps-platform plugin install odoo              # construit l’image, puis redémarre Odoo avec elle
vps-platform plugin run odoo image-pins       # affiche les lignes qui rendent une reconstruction répétable
```

La plateforme construit l’image quand elle manque sur le serveur ou quand le dossier a changé, et la nomme d’après son contenu (`odoo-local:3f9a1c2d4e5b`) : changez un paquet, le nom et la construction changent ; ne touchez à rien, rien n’est reconstruit. Les données d’Odoo ne sont pas touchées par un changement d’image. Quand le dossier contient un `Dockerfile`, il remplace le réglage `ODOO_IMAGE`.

**Constructions répétables.** Une reconstruction sur un nouveau serveur retélécharge l’image de base et les paquets : des versions non fixées peuvent différer de la première construction. La plateforme vous en avertit ; `image-pins` affiche l’empreinte de l’image de base à mettre après `FROM` et la version installée de chaque paquet à fixer avec `==`. L’inventaire de chaque sauvegarde note le nom de l’image, la recette et sa base, et la version de chaque module d’addon (`backup inventory odoo`).

**Reprise.** `vps-platform restore` remet le dossier de la recette, construit la même image et démarre Odoo avec elle. Un serveur sans accès à Internet ne peut pas construire : l’image de base et les paquets doivent être joignables. Le contrôle de restauration refuse une sauvegarde qui faisait tourner une image construite mais dont la recette a disparu.

Le filestore est dans `apps/odoo/filestore`. PostgreSQL n’a aucun port publié et garde ses données dans un volume Docker.

**Sauvegarde.** Les fichiers vivants de PostgreSQL ne sont jamais copiés. Avant chaque sauvegarde, le plugin écrit un dump cohérent par base (`apps/odoo/dumps/BASE.dump`), puis la plateforme enregistre les dumps, le filestore, les addons, les réglages et `inventory.txt` (bases, hôte, versions d’Odoo et de PostgreSQL, commits des addons). Si un dump échoue, Odoo n’est pas sauvegardé cette nuit-là et `backup run` le signale. `backup inventory odoo` affiche l’inventaire de l’instantané le plus récent, lu depuis le dépôt. Le test de restauration charge chaque dump dans un PostgreSQL jetable sans réseau et indique les utilisateurs, partenaires, modules installés et la société relus.

La migration d’un Odoo existant et sa reprise depuis des sauvegardes restent dans `odoo-vps`.

## 8. Reprendre un serveur

Quand un serveur est perdu, reconstruisez-le depuis le dépôt de sauvegarde sur un nouveau VPS Ubuntu 24.04 :

```bash
# 1. En root sur le nouveau VPS
curl -fsSL https://raw.githubusercontent.com/guepe/vps-platform/main/install.sh | sudo bash
sudo vps-platform init --user NOM --ssh-key 'ssh-ed25519 AAAA...'

# 2. Avec le compte opérateur : donnez-lui les réglages du dépôt de l’ancien serveur
vps-platform backup setup --from-file backup.env     # la copie du backup.env de l’ancien serveur
vps-platform restore --list                          # ce que contient le dépôt
vps-platform restore                                 # reconstruit toutes les applications
```

Il faut le `backup.env` de l’ancien serveur (mot de passe Restic et clés S3) : **gardez-en une copie hors du serveur**, car sans le mot de passe rien ne peut être relu. Il faut aussi les réglages de Caddy si vous les aviez modifiés (`caddy/settings.env` ne fait pas partie de la sauvegarde).

`restore` lit le dernier instantané de chaque application dans le dépôt, remet les fichiers en place et laisse le plugin terminer : CouchDB redémarre, WordPress démarre une nouvelle MariaDB, recrée l’utilisateur de base de chaque site et importe son dump, Odoo fait de même avec PostgreSQL. Les routes publiques sont republiées. La commande **n’écrase jamais** : une application dont le répertoire contient déjà des fichiers est ignorée. `--app NOM` restaure une seule application et `--snapshot ID` (avec `--app`) un instantané plus ancien. Si une étape échoue, corrigez la cause puis lancez `vps-platform plugin run NOM restore` : on peut le répéter sans risque, et une base qui contient déjà des données n’est pas touchée. Une reprise **interrompue** pendant le chargement d’une base (coupure de courant, processus tué) est détectée à l’exécution suivante : la base à moitié chargée est supprimée puis rechargée depuis son dump, pour que les données soient complètes.

`restore` se termine par la liste de ce qu’une reprise ne ramène pas et qui manque encore sur ce serveur : les minuteurs de sauvegarde nocturne et de surveillance (`sudo vps-platform backup schedule --user NOM`, `sudo vps-platform monitor schedule --user NOM`), les réglages de la surveillance et le jeton Telegram, les réglages de Caddy, et le DNS des hôtes publiés. Rien n’est listé qui existe déjà. Le DNS doit pointer vers le nouveau serveur avant que les certificats HTTPS puissent être émis. Après une reprise, lancez `backup run` puis `backup restore-test` pour prouver que le nouveau serveur est lui-même une bonne source.

## 9. Surveillance

```bash
vps-platform monitor run --details          # tous les contrôles, maintenant
sudo vps-platform monitor schedule --user NOM    # toutes les 5 minutes, par systemd
vps-platform monitor status                 # les problèmes ouverts en ce moment
```

Chaque passage contrôle le disque, la mémoire et la charge ; chaque application installée par son propre `plugin status` ; chaque route publiée en HTTPS (toute réponse sous 400, ou 401/403, est bonne ; pas de réponse ou un 5xx est un problème) ; que Caddy tourne tant qu’il y a des routes ; l’âge et le résultat de la dernière sauvegarde et du dernier test de restauration ; et que le minuteur de sauvegarde nocturne est actif.

Il n’alerte **que lorsque quelque chose change** : un message quand un problème apparaît, un quand il est résolu, et des lignes `still open` dans le terminal entre les deux, pour qu’une longue panne ne devienne pas un flot de messages. Une fois par jour (07h30 par défaut), un court compte rendu indique combien de contrôles ont réussi. S’il cesse d’arriver, c’est la surveillance elle-même qui s’est arrêtée.

Les notifications ont un titre d’événement court, une ligne `Server:` et une
explication simple. Par exemple, `🔴 CouchDB stopped` donne une commande de
contrôle ; `✅ CouchDB recovered` annonce la fin de l’incident sans répéter
l’ancienne panne comme si elle était encore présente. Une planification absente
est un avertissement de configuration (`⚠️ Nightly backups not scheduled`),
avec une commande incluant l’argument `--user` de l’opérateur. Il n’affirme pas
qu’une sauvegarde manuelle a réussi. Le bilan compte les contrôles **réussis**
séparément des problèmes ouverts (par exemple `8 checks passed · 1 issue`),
puis résume les problèmes. `monitor test` porte explicitement le titre
`🧪 Telegram notification test` et la mention `Test message only — no incident.`
Ces messages restent en anglais ; les contrôles CLI détaillés et les diagnostics
d’incidents conservés restent disponibles pour le dépannage.

Les alertes s’affichent toujours ; pour les recevoir aussi sur Telegram, mettez ces clés dans un fichier `0600` et chargez-le :

```bash
# monitor.env
TELEGRAM_BOT_TOKEN=123456:ABC...        # donné par @BotFather
TELEGRAM_CHAT_ID=123456789
# facultatif : MONITOR_DISK_THRESHOLD=85  MONITOR_RAM_THRESHOLD=90  MONITOR_LOAD_FACTOR=1.0
#              MONITOR_BACKUP_MAX_AGE_HOURS=26  MONITOR_RESTORE_MAX_AGE_DAYS=35
#              MONITOR_DAILY_REPORT=07:30 (ou off)  MONITOR_TIMEZONE=Europe/Brussels
vps-platform monitor setup --from-file monitor.env
vps-platform monitor test
```

Le jeton part vers Telegram par une configuration curl lue sur l’entrée standard : il n’apparaît jamais sur une ligne de commande ni dans la sortie. `sudo vps-platform backup schedule` installe la sauvegarde nocturne et un test de restauration le 1er de chaque mois ; sans test de restauration planifié, l’alerte « test de restauration trop ancien » ne pourrait jamais se résoudre. Un test de restauration jamais exécuté est signalé comme une remarque, pas comme une alerte.

**Échecs d’envoi.** Une notification Telegram n’est acquittée qu’après une
réponse HTTP réussie contenant le JSON `"ok": true`. Les erreurs de transport,
HTTP et les réponses API invalides ou refusées font échouer `monitor test`.
`monitor run` poursuit ses contrôles mais sort en échec si un envoi échoue ;
`monitor status` montre les vrais problèmes ouverts et l’échec d’envoi du dernier
passage. Les alertes, résolutions et rapports quotidiens en attente sont retentés
au prochain passage (automatiquement seulement si le moniteur est planifié).
Un envoi réussi n’est pas répété parce qu’un autre envoi a échoué.

Le moniteur rapproche la santé actuelle des incidents acquittés, sans conserver
un historique d’événements : un incident résolu avant l’acceptation de sa première
alerte ne génère pas de résolution orpheline. À la mise à jour, l’ancien état des
incidents initialise une fois les acquittements pour éviter de renvoyer toutes
les alertes existantes. Sans Telegram configuré, le fonctionnement dans le terminal
reste inchangé. La livraison n’est pas « exactement une fois » : si Telegram
accepte un message mais que la réponse se perd, un nouvel essai peut le dupliquer.

## 10. Mettre à jour les images

```bash
vps-platform update --check          # télécharge les images et dit ce qui est périmé ; ne recrée rien
vps-platform update                  # met à jour chaque application en retard
vps-platform update wordpress        # une seule application
```

Pour chaque application, le plugin liste ses images et la plateforme les télécharge. Ce qui compte est de savoir si les services **en marche** utilisent une image plus ancienne que celle présente sur le serveur : cette comparaison résiste à un `--check`, donc une mise à jour que vous avez seulement regardée reste signalée ensuite. Pour une application en retard, la plateforme vérifie qu’elle est saine, **en prend une sauvegarde**, laisse le plugin recréer ses services, puis revérifie le statut. Avant de recréer, elle garde l’image remplacée sous l’étiquette `vps-platform-previous:NOM` (une par image, la dernière ; Docker supprime tout de suite une image sans étiquette ni conteneur, l’identifiant seul ne suffirait donc pas). Elle affiche les identifiants des images précédentes, avec la commande pour revenir en arrière (`docker tag vps-platform-previous:NOM RÉFÉRENCE`, puis `vps-platform plugin run APP update` ; pour une recette d’image Odoo, `vps-platform plugin run odoo image-rollback sha256:EMPREINTE`, qui remet la recette sur l’image de base qu’elle avait ; l’empreinte est dans `updates.log`), et les consigne dans `updates.log` du répertoire de la plateforme. Sans sauvegardes configurées elle refuse, sauf avec `--no-backup`.

Les étiquettes comme `postgres:16`, `mariadb:11.4` et `wordpress:6-apache` ne bougent qu’à l’intérieur de leur série : cette commande ne franchit donc jamais une version majeure. Les montées de version majeure de PostgreSQL, MariaDB ou Odoo demandent leur propre procédure et ne sont pas faites ici. Le cœur de WordPress, ses extensions et ses thèmes se mettent à jour depuis WordPress ou avec WP-CLI, pas par cette commande. Pour Odoo avec une recette d’image, la mise à jour épingle la recette sur la nouvelle image de base et reconstruit (`vps-platform plugin run odoo image-update` fait la même chose à la main) ; après une mise à jour de l’image d’Odoo, vérifiez que vos modules se chargent toujours, et mettez-les à jour depuis Odoo si besoin. L’image précédente reste sous son étiquette `vps-platform-previous` jusqu’à ce que vous la retiriez (`docker rmi vps-platform-previous:NOM`), ce qui rend le retour en arrière possible.

## 11. Retirer une application ou un site WordPress

```bash
vps-platform remove wordpress blog              # montre seulement le plan
vps-platform remove wordpress blog --confirm blog
vps-platform remove couchdb --confirm couchdb   # une application entière
```

Sans `--confirm` rien ne change : la plateforme décrit ce qu’elle ferait et affiche la commande exacte. Avec lui, elle prend d’abord une **sauvegarde finale** de l’application (refusé sans elle, sauf `--no-backup` quand aucune sauvegarde n’est configurée), puis le plugin arrête et supprime ce qui tourne (conteneurs, volume de la base d’Odoo, base et utilisateur d’un site WordPress) et dépublie les routes. **Les fichiers sont déplacés, pas supprimés**, vers `removed/NOM-DATE/` dans le répertoire de la plateforme : supprimez ce dossier vous-même quand vous êtes sûr.

Retirer une application entière enregistre aussi un petit **marqueur** dans le dépôt, pour qu’un `vps-platform restore` ultérieur ne la ramène pas : `restore --list` la montre comme retirée, et `restore --history NOM` liste ses instantanés, dont chacun peut encore être restauré avec `restore --app NOM --snapshot ID`. Retirer un seul site WordPress n’a pas besoin de marqueur : la plateforme fait une nouvelle sauvegarde de WordPress juste après le retrait : son instantané le plus récent ne contient plus le site, et une reprise ne le ramène pas. Seul WordPress a des éléments : `remove odoo foo` ou `remove couchdb foo` est refusé (ces applications partent entières, avec `remove NOM`). Les instantanés antérieurs de ce que vous avez retiré restent dans le dépôt et ne sont réduits que par la politique de rétention (voir « Rétention » dans la partie sauvegarde), qui garde les derniers jours de chaque application : retirer quelque chose ici ne l’efface pas des sauvegardes sur le moment.

## 12. Durcir l’accès (facultatif)

`harden` durcit l’accès au serveur lui-même, une étape à la fois. Une étape montre son plan et ne change rien sans `--apply`, et refuse dès qu’elle risque de vous verrouiller dehors.

```bash
sudo vps-platform harden status                       # ce que sshd applique maintenant
sudo vps-platform harden ssh --user ops               # le plan
sudo vps-platform harden ssh --user ops --apply       # interdit mot de passe et connexion root
sudo vps-platform harden ssh --undo --apply           # remet comme avant
```

`harden ssh` exige une clé autorisée valide pour l’opérateur nommé et, pour interdire la connexion root, un droit `sudo` pour cet opérateur (ou `--keep-root-key` pour laisser root entrer avec une clé seulement). Il écrit `/etc/ssh/sshd_config.d/00-vps-platform.conf`, lu avant les fichiers de cloud-init, lance `sshd -t`, vérifie que le réglage est bien celui que sshd applique, puis seulement recharge SSH. Au moindre échec, le fichier est retiré. Gardez une seconde session ouverte et reconnectez-vous en opérateur avant de fermer la première.

### Sudo, Tailscale, pare-feu

```bash
sudo vps-platform harden sudo --user ops --apply           # sudo sans mot de passe (aussi : init --sudo)
sudo vps-platform harden tailscale --hostname mon-vps --apply   # la clé d’authentification est saisie masquée
sudo vps-platform harden firewall --apply                  # UFW + Fail2ban, SSH/HTTP/HTTPS ouverts
sudo vps-platform harden firewall --close-public-ssh --confirm close-ssh --apply
```

- `harden sudo` écrit `/etc/sudoers.d/90-vps-platform-NOM`, validé par `visudo -c`. Désactivé par défaut ; `--undo --apply` le retire.
- `harden tailscale` installe Tailscale depuis son dépôt officiel au besoin. La clé d’authentification est saisie masquée (ou lue dans `--auth-key-file`), gardée dans un fichier `0600`, jamais affichée, puis supprimée. Le nom d’hôte est validé.
- `harden firewall` autorise SSH, HTTP et HTTPS **avant** d’activer UFW, refuse le reste et règle une prison Fail2ban pour SSH (les adresses Tailscale ne sont jamais bannies). Fermer le port SSH public exige Tailscale connecté et `--confirm close-ssh` ; SSH reste alors ouvert sur l’interface Tailscale seulement. Les ports publiés par Docker contournent UFW : la plateforme ne publie que les 80 et 443 de Caddy.
- Pour rouvrir le port SSH public (depuis la console ou par Tailscale) : `sudo ufw delete allow in on tailscale0 to any port 22 proto tcp` puis `sudo ufw allow 22/tcp`. Fail2ban bannit une adresse après 5 échecs de connexion ; `sudo fail2ban-client unban ADRESSE` la libère.
- Ordre conseillé sur un serveur neuf : `init --sudo`, `harden tailscale`, vérifier la connexion par le tailnet, `harden ssh`, `harden firewall`, puis `--close-public-ssh` si vous le souhaitez.

## Paramètres

| Variable | Valeur par défaut | Rôle |
| --- | --- | --- |
| `VPS_PLATFORM_DIR` | `/opt/vps-platform` | Répertoire de la plateforme |
| `VPS_PLATFORM_NETWORK` | `vps-platform-proxy` | Réseau proxy partagé |

Utilisez les mêmes valeurs pour `init` et `status`.

## Répétition

`tests/e11-rehearsal.sh` répète `update` (avec un Docker simulé) ; `tests/e10-rehearsal.sh` répète la surveillance avec une fausse API Telegram et de fausses routes.

`tests/e9-rehearsal.sh` répète `restore` en conteneur ; `tests/e8-install.sh` répète `install.sh`.

`tests/e7-odoo.sh` fait de même pour Odoo (créer une base, se connecter, redémarrer, dump, restauration).

`tests/e6-wordpress.sh` fait de même pour deux sites WordPress sur une MariaDB.

`tests/e5-couchdb.sh` exécute le plugin CouchDB sur le démon Docker local, dans un répertoire temporaire avec son propre réseau (Docker requis).

`tests/e1-rehearsal.sh` exécute `init` et `status` dans un conteneur Ubuntu 24.04 jetable (Docker requis). Elle ne remplace pas une répétition sur une vraie VM, qui couvre aussi systemd et une vraie connexion SSH.
