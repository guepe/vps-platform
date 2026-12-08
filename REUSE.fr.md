# Registre de réutilisation

[Accueil du projet](README.fr.md) · [English](REUSE.md)

VPS Platform s’appuie sur des travaux antérieurs. Ce registre consigne, morceau par morceau, ce qui vient d’où, ce qui a été relu avant d’être repris et ce qui a changé. `odoo-vps` et ce projet sont tous deux sous licence MIT avec le même titulaire du droit d’auteur ; l’avis MIT d’origine accompagne tout code repris.

## Code repris

| Élément ici | Origine | Relecture | Changements |
| --- | --- | --- | --- |
| `init_ensure_docker` dans `lib/init.sh` (dépôt apt officiel de Docker, plugin Compose) | [`legacy/scripts/bootstrap.sh`](https://github.com/guepe/odoo-vps/blob/8ac72c08e6e5593063961c5829ae81de69556595/legacy/scripts/bootstrap.sh) au commit `8ac72c0` | 2026-12-07. Conservé : la mise en place du dépôt apt et le groupe `docker`. Défauts relevés : il copie `/root/.ssh/authorized_keys` par-dessus le fichier de l’opérateur, lance un `apt upgrade` complet sans demander, configure UFW et Fail2ban (hors du premier lot), et vérifie seulement que `docker` existe, pas Compose. | Ajoute une clé explicite seulement si elle manque et n’écrase jamais ; pas de mise à jour ; pas de pare-feu (prévu dans l’épique optionnelle d’accès) ; installe quand Compose manque ; apt tourne sans interaction. |

## Idées seulement, aucun code copié

- **Tests de sauvegarde et de restauration** (`scripts/platform-backup.sh`, `scripts/platform-restore-test.sh` dans `odoo-vps`) : les leçons consignées dans [HANDOFF.fr.md](HANDOFF.fr.md) ont été retenues — un test de restauration doit récupérer depuis le dépôt distant, et chaque composant attendu est vérifié indépendamment du manifeste de l’archive. `lib/backup.sh` les met en œuvre à neuf : le dépôt est directement dans S3, les restaurations utilisent `--no-cache`, et les chemins attendus viennent de la plateforme.
- **Réglages et durcissement de l’accès** (un script de post-installation du projet MiniSh, même titulaire) : lecture d’un fichier de réglages ligne à ligne sans `source`, validateurs de saisie et garde-fous contre le verrouillage. `lib/settings.sh` réimplémente le premier. Deux défauts ont été notés pour l’épique d’accès : le durcissement SSH cherche une clé de n’importe quel utilisateur plutôt que celle de l’opérateur, et son fichier de configuration est lu après celui de cloud-init.

- **Fichier compose de CouchDB** (`platform/couchdb/compose.yaml` à `b4e4e69`, lu le 2026-12-07) : retenu l’idée d’un port limité à la boucle locale avec l’alias `couchdb-app` sur le réseau proxy, et le contrôle de santé qui tient 200 et 401 pour « en marche ». Réécrit à neuf : le conteneur tourne sous le compte opérateur (pour que la sauvegarde lise les données), le compte administrateur est généré par le plugin, et rien ne dépend de l’ancien `.env` commun. Sa règle de copie à chaud pour CouchDB (les fichiers ne sont qu’ajoutés, donc une copie d’une instance en marche se récupère) est conservée et vérifiée par le test de restauration.

- **Fichiers compose de WordPress et de MariaDB** (`platform/wordpress/compose.yaml`, `platform/mariadb/compose.yaml`, `scripts/platform-backup.sh` à `b4e4e69`, lus le 2026-12-07) : retenu l’idée d’une MariaDB sur un réseau privé avec l’alias `wordpress-db`, d’une base et d’un utilisateur limité par site avec un fichier secret pour le mot de passe, des dumps `--single-transaction` (avec verrou des tables quand une table n’est pas InnoDB), des droits conservés à côté du dump, et d’un contrôle de disponibilité indépendant de la base. Réécrit à neuf : les conteneurs tournent sous le compte opérateur (la sauvegarde lit les fichiers), les fichiers vivants de MariaDB ne sont jamais sauvegardés, le `_` d’un nom de base est échappé dans `GRANT` (c’est un joker), un dump en échec arrête la sauvegarde de l’application, et le contrôle de restauration importe les dumps dans une MariaDB jetable.

- **Fichier compose d’Odoo et sauvegarde** (`platform/odoo/compose.yaml`, `scripts/platform-backup.sh` à `b4e4e69`, lus le 2026-12-08) : retenu l’idée de PostgreSQL et Odoo sur un réseau privé, du mot de passe passé en fichier secret, d’un port de diagnostic en boucle locale, de l’alias `odoo-app` sur le réseau proxy, et d’un dump par base pris avant la copie du filestore. Réécrit à neuf : Odoo tourne sous le compte opérateur avec `HOME` défini (sinon il ne démarre pas), les données de PostgreSQL sont dans un volume Docker et ne sont jamais sauvegardées, les dumps sont au format custom, un dump en échec arrête la sauvegarde de l’application, le mot de passe maître est généré, et le contrôle de restauration charge les dumps dans un PostgreSQL jetable. Non repris : les dumps SQL en texte avec `--create` et le dump des rôles (le rôle est recréé par `install`).

## Pas encore relus

Relire chacun séparément avant de le reprendre : `scripts/check-platform.sh`, `platform/caddy/Caddyfile.example` (la configuration Caddy est ici générée à la demande), et `platform/REPRISE.md` (la reprise d’une installation existante reste dans `odoo-vps`).

Quand un nouvel élément est réutilisé, ajoutez une ligne au premier tableau dans le même commit.
