<div align="center">

# 🗄️ VPS Platform

**Votre propre serveur, prêt en quelques minutes. Sauvegardé, et prouvé restaurable.**

Une petite base pour l’auto-hébergement sur Ubuntu 24.04, en Bash et Docker Compose. Préparez le VPS une fois, puis ajoutez les applications dont vous avez besoin.

<a href="LICENSE"><img src="https://img.shields.io/github/license/guepe/vps-platform?style=for-the-badge&labelColor=1c1f26&label=Licence&color=2a56db" alt="Licence : MIT"></a>
<a href="https://github.com/guepe/vps-platform/stargazers"><img src="https://img.shields.io/github/stars/guepe/vps-platform?style=for-the-badge&labelColor=1c1f26&label=Étoiles&color=265a89" alt="Étoiles GitHub"></a>
<img src="https://img.shields.io/badge/Ubuntu-24.04-e95420?style=for-the-badge&labelColor=1c1f26&logo=ubuntu&logoColor=white" alt="Ubuntu 24.04">
<img src="https://img.shields.io/badge/ShellCheck-propre-3fb950?style=for-the-badge&labelColor=1c1f26" alt="ShellCheck propre">

[English](README.md) &nbsp;·&nbsp; [Démarrage rapide](#démarrage-rapide) &nbsp;·&nbsp; [Ce qui tourne](#ce-qui-tourne) &nbsp;·&nbsp; [Fonctionnalités](#fonctionnalités) &nbsp;·&nbsp; [Commandes](#commandes) &nbsp;·&nbsp; [Feuille de route](#feuille-de-route)

</div>

> [!NOTE]
> **Transparence sur l’IA :** ce projet est construit avec l’aide importante de Claude (Anthropic) : code, documentation et historique des commits. Un humain porte les décisions, relit le travail et exécute chaque répétition sur une vraie VM.

## Ce qui tourne

| Catégorie | Intégré |
|---|---|
| **Applications** | <kbd><img src="docs/assets/couchdb.svg" alt="" width="20" height="20" align="absmiddle">&nbsp;CouchDB</kbd> <kbd><img src="docs/assets/wordpress.svg" alt="" width="20" height="20" align="absmiddle">&nbsp;WordPress</kbd> <kbd><img src="docs/assets/odoo.svg" alt="" width="20" height="20" align="absmiddle">&nbsp;Odoo</kbd> |
| **Bases de données** | <kbd><img src="docs/assets/mariadb.svg" alt="" width="20" height="20" align="absmiddle">&nbsp;MariaDB</kbd> partagée par tous les sites WordPress, <kbd><img src="docs/assets/postgresql.svg" alt="" width="20" height="20" align="absmiddle">&nbsp;PostgreSQL</kbd> pour Odoo |
| **Plateforme** | <kbd><img src="docs/assets/ubuntu.svg" alt="" width="20" height="20" align="absmiddle">&nbsp;Ubuntu&nbsp;24.04</kbd> <kbd><img src="docs/assets/docker.svg" alt="" width="20" height="20" align="absmiddle">&nbsp;Docker&nbsp;Compose</kbd> <kbd><img src="docs/assets/caddy.svg" alt="" width="20" height="20" align="absmiddle">&nbsp;Caddy</kbd> <kbd><img src="docs/assets/gnubash.svg" alt="" width="20" height="20" align="absmiddle">&nbsp;Bash</kbd> |

**Où vont les sauvegardes :** <kbd><img src="docs/assets/s3.svg" alt="" width="20" height="20" align="absmiddle">&nbsp;S3&nbsp;ou&nbsp;tout&nbsp;stockage&nbsp;compatible&nbsp;S3</kbd>, via Restic : chiffrées et dédupliquées, sans copie locale.

La plateforme fonctionne avec **zéro application**. Chaque application est un petit plugin qui possède ses secrets, sa base et son contrôle de restauration. Voir le [guide des plugins](PLUGINS.fr.md).

## Démarrage rapide

Sur un VPS Ubuntu 24.04 neuf, en root :

```bash
curl -fsSL https://raw.githubusercontent.com/guepe/vps-platform/main/install.sh | sudo bash
sudo vps-platform init --user NOM --ssh-key 'ssh-ed25519 AAAA...'
```

Puis, avec ce compte opérateur :

```bash
vps-platform status                              # « Platform ready · no applications installed »
vps-platform plugin install couchdb              # privé par défaut
vps-platform plugin install wordpress blog blog.exemple.org
vps-platform plugin install odoo erp.exemple.org

vps-platform backup setup --from-file s3.env     # clés S3, fichier 0600 ; crée le dépôt
vps-platform backup run                          # sauvegarde toutes les applications maintenant
vps-platform backup restore-test                 # restaure depuis S3 et vérifie, en isolation
# sur un serveur de remplacement : backup setup, puis vps-platform restore (voir le guide)
sudo vps-platform backup schedule --user NOM     # minuteur systemd nocturne
```

Le script d’installation ne fait que télécharger la plateforme et lier la commande ; il ne touche jamais à Docker, aux utilisateurs ni aux clés. Relancez-le pour mettre à jour, ou fixez une version avec `VPS_PLATFORM_REF=ETIQUETTE`. Lisez-le avant de l’envoyer à un shell : il est court. Le parcours complet est dans le [guide de l’opérateur](OPERATOR.fr.md).

## Fonctionnalités

<table>
  <tr>
    <td width="50%" valign="top">
      <b>D’abord zéro application</b><br>
      <code>init</code> prépare le compte opérateur, Docker et le réseau partagé. <code>status</code> dit si le socle est prêt. Relancez les deux sans risque : clés, fichiers et permissions existants sont conservés.
    </td>
    <td width="50%" valign="top">
      <b>Des plugins, un par application</b><br>
      CouchDB, WordPress (autant de sites que voulu sur une MariaDB, avec import d’un site existant) et Odoo. Chaque plugin génère ses propres identifiants et dit quoi sauvegarder et comment vérifier une restauration.
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <b>Sauvegardes directement vers S3</b><br>
      Un instantané Restic par application, étiqueté par nom, envoyé directement au bucket. Les bases sont d’abord exportées de façon cohérente ; leurs fichiers vivants ne sont jamais copiés. Les anciens instantanés sont élagués par application (7 quotidiens, 4 hebdomadaires, 12 mensuels par défaut).
    </td>
    <td width="50%" valign="top">
      <b>Des restaurations réellement testées</b><br>
      <code>restore-test</code> récupère le dernier instantané <i>depuis le dépôt</i>, le restaure en isolation, vérifie chaque composant attendu et démarre les données dans une base jetable sans réseau.
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <b>Caddy à la demande</b><br>
      La première route publiée démarre Caddy avec HTTPS automatique ; le dernier retrait l’arrête. Sans route, rien n’écoute sur les ports 80 et 443.
    </td>
    <td width="50%" valign="top">
      <b>Privé par défaut</b><br>
      Un plugin ne peut publier un port que sur la boucle locale ou une adresse privée ; seul Caddy peut être public. Les secrets sont dans des fichiers <code>0600</code>, jamais dans Git, jamais affichés.
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <b>Rien n’est ignoré en silence</b><br>
      Une application sans instantané fait échouer le test de restauration. Un export de base en échec arrête la sauvegarde de cette application : un ancien export ne passe jamais pour l’actuel. La dernière réussite et le dernier test de restauration sont rapportés séparément.
    </td>
    <td width="50%" valign="top">
      <b>Des alertes sans bruit</b><br>
      La surveillance contrôle le serveur, chaque application, chaque route publique et la fraîcheur des sauvegardes et des tests de restauration. Elle ne parle que lorsque quelque chose change, et un compte rendu quotidien prouve qu’elle tourne.
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <b>Simple et vérifié</b><br>
      Du Bash et des fichiers Compose lisibles. ShellCheck propre, idempotent, répété dans un conteneur vierge puis sur une vraie VM. Documentation en français et en anglais.
    </td>
    <td width="50%" valign="top">
      <b>Un serveur perdu revient</b><br>
      Installez la plateforme sur un nouveau VPS, donnez-lui les réglages du dépôt, et <code>restore</code> reconstruit chaque application depuis S3, en important chaque dump de base et en republiant les routes. Il n’écrase jamais de données existantes.
    </td>
  </tr>
</table>

## Commandes

| Commande | Ce qu’elle fait |
|---|---|
| `init [--sudo] [--dry-run]` | Prépare le VPS (sudo) : compte opérateur, clé SSH, Docker, Restic, répertoires, réseau ; sudo sans mot de passe facultatif ; aperçu sans modification ni sudo |
| `harden status \| ssh \| sudo \| tailscale \| firewall` | Durcissement facultatif de l’accès : plan d’abord, changements uniquement avec `--apply` (voir le guide opérateur) |
| `status` | Vérifie que la plateforme est prête |
| `plugin list \| install NOM [ARGS] \| status NOM \| run NOM COMMANDE` | Ajoute, inspecte ou pilote une application (par exemple `run wordpress wp SITE plugin list`, `run wordpress import SITE dump.sql.gz site.tar.gz`) |
| `caddy publish \| unpublish \| status` | Gère les routes HTTPS publiques |
| `monitor run \| status \| setup \| test \| schedule` | Contrôle tout, n’alerte qu’aux changements, compte rendu quotidien, Telegram facultatif |
| `restore [--list] [--app NOM]` | Reconstruit les applications depuis le dépôt sur un nouveau serveur |
| `backup setup \| run [--app] \| status \| inventory \| restore-test \| schedule` | Sauvegarde, inspecte et prouve les restaurations |
| `backup retention [--dry-run]` | Applique ou prévisualise la politique de rétention (par application : 7 quotidiens, 4 hebdomadaires, 12 mensuels) |
| `backup export-key \| confirm-key` | Garde une copie du mot de passe Restic hors du serveur et prouve qu’elle correspond |
| `update [NOM] [--check]` | Met les images à jour, avec une sauvegarde d’abord et un retour en arrière possible |
| `remove NOM [ELEMENT] [--confirm MOT]` | Retire une application ou un site WordPress : plan d’abord, sauvegarde finale, fichiers déplacés et non supprimés |

## Feuille de route

- [x] Socle avec zéro application
- [x] Cadre des plugins, sauvegarde Restic vers S3, test de restauration, Caddy à la demande
- [x] Plugins CouchDB, WordPress et Odoo
- [x] Installation en une ligne
- [x] Reprise d’un serveur entier depuis S3 sur un VPS de remplacement
- [x] Surveillance avec alertes aux changements d’état et compte rendu quotidien
- [x] WP-CLI pour les sites WordPress
- [x] Mises à jour, retrait et copie prouvée du mot de passe Restic
- [x] Durcissement facultatif de l’accès (SSH, sudo, pare-feu, Fail2ban, Tailscale) ; validation de bout en bout sur VM encore à consigner
- [x] Aperçu de l’initialisation avec `init --dry-run`

La [release v0.1.0](https://github.com/guepe/vps-platform/releases/tag/v0.1.0) est publiée.
L’installateur cible toujours `main` par défaut ; utiliser `VPS_PLATFORM_REF=v0.1.0` pour choisir le tag.
Voir [la passation](HANDOFF.fr.md#contrôles-de-clôture-v010) pour les contrôles exécutés et les répétitions restantes.

## Documentation

[Guide de l’opérateur](OPERATOR.fr.md) &nbsp;·&nbsp; [Guide des plugins](PLUGINS.fr.md) &nbsp;·&nbsp; [Plan](PLAN.fr.md) &nbsp;·&nbsp; [Décisions et reprise](HANDOFF.fr.md) &nbsp;·&nbsp; [Registre de réutilisation](REUSE.fr.md)

## Origine

VPS Platform est un projet indépendant qui s’appuie sur l’expérience d’[odoo-vps](https://github.com/guepe/odoo-vps). Le dépôt précédent reste la référence pour les installations existantes et leurs procédures de reprise. Le [registre de réutilisation](REUSE.fr.md) consigne ce qui a été repris.

## Licence

[MIT](LICENSE)
