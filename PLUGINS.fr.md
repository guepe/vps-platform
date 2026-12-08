# Guide des plugins

[Accueil du projet](README.fr.md) · [English](PLUGINS.md)

Un plugin ajoute une application à la plateforme. Le socle possède Docker, le répertoire de la plateforme et le réseau proxy ; un plugin possède ses propres secrets, ses réseaux de base de données et son initialisation.

## Organisation

```text
plugins/NOM/
  plugin.sh      point d’entrée : `install`, `status`, `backup-paths`, et en option `prepare-backup`, `verify-restore`, `restore`
  compose.yaml   configuration Docker Compose explicite
```

Les plugins intégrés forment une liste explicite dans `lib/plugins.sh` ; un répertoire absent de la liste n’est jamais exécuté. L’opérateur utilise :

```bash
bin/vps-platform plugin list
bin/vps-platform plugin install NOM
bin/vps-platform plugin status NOM
```

Les plugins s’exécutent avec le compte opérateur, pas en root.

## Ce que la plateforme fournit

| Variable | Signification |
| --- | --- |
| `APP_DIR` | Le répertoire du plugin, `apps/NOM` dans le répertoire de la plateforme |
| `PLUGIN_DIR` | Le répertoire source du plugin |
| `PROXY_NETWORK` | Le réseau proxy partagé |
| `PLATFORM_DIR` | Le répertoire de la plateforme |
| `VPS_PLATFORM_LIB` | Le répertoire `lib/`, pour charger `settings.sh` et `compose-check.sh` |

`status` doit sortir avec un code non nul, avec une raison en une ligne en dernière ligne, quand l’application n’est pas en bonne santé : la surveillance s’y appuie pour lever une alerte.

`install` doit pouvoir être relancé sans risque et conserver les identifiants existants.

`plugin.sh verify-restore` vérifie les données restaurées dans `RESTORED_APP_DIR` (la plateforme exporte `RESTORE_DIR`, `RESTORED_APP_DIR` et `RESTORE_PROJECT`, un nom unique à utiliser pour tout conteneur isolé) ; il se termine par 0 si les données sont utilisables, ou par 64 si le plugin n’a pas de contrôle, auquel cas la plateforme vérifie seulement que des fichiers sont revenus. Toute commande inconnue doit se terminer par 64.

`plugin install NOM [ARGS...]` transmet les arguments supplémentaires à `install` (le plugin WordPress attend un nom de site et un nom d’hôte).

`plugin.sh prepare-backup` s’exécute juste avant la sauvegarde des fichiers d’une application. Il sert à écrire un export cohérent à côté des fichiers, par exemple un dump de base de données : ne sauvegardez jamais les fichiers vivants d’une base. Il sort avec 0 quand c’est fait, ou 64 quand il n’y a rien à préparer. S’il échoue, cette application n’est pas sauvegardée du tout (un ancien export n’est jamais enregistré comme s’il était actuel), et les autres applications le sont quand même. Un plugin qui veut un inventaire lisible dans l’instantané écrit `inventory.txt` dans `APP_DIR` et le déclare dans `backup-paths` ; `backup inventory NOM` l’affiche depuis le dépôt.

`plugin.sh images` affiche les références d’images utilisées par le plugin (une par ligne ; une image construite par le plugin n’est pas listée, sa base l’est), et `plugin.sh outdated` affiche `REFERENCE ID_EN_MARCHE ID_LOCAL` pour chaque référence dont les services en marche sont en retard sur l’image présente sur le serveur (rien quand tout est à jour ; il doit sortir avec 0 dans les deux cas). `plugin.sh update` recrée les services avec les images du serveur, sans toucher aux données, et doit pouvoir être répété sans risque. `vps-platform update` utilise les trois ; `lib/outdated.sh` contient la comparaison commune.

`plugin.sh remove-plan [ELEMENT]` affiche ce que `remove` ferait, une puce par ligne. `plugin.sh remove [ELEMENT]` met l’application (ou l’élément, pour un plugin qui en a plusieurs, comme un site WordPress) hors service : il arrête et supprime ce qui tourne, dépublie les routes, supprime ses bases et utilisateurs, et DÉPLACE ses fichiers vers `$REMOVED_DIR` (fixé par la plateforme), sans rien supprimer. La plateforme prend la sauvegarde finale avant, et après laisse le marqueur dans le dépôt (application entière) ou fait une nouvelle sauvegarde (élément). Un plugin sans éléments sort avec 65 pour `remove-plan ELEMENT` / `remove ELEMENT` : la plateforme refuse alors l’élément.

`plugin.sh restore` s’exécute après que `vps-platform restore` a remis les fichiers de l’application sur un nouveau serveur : démarrer les services, recréer ce qui n’est pas dans la sauvegarde (pour une base, charger le dump) et publier la route. Il doit pouvoir être répété sans risque et ne jamais écraser une base qui contient déjà des données, sauf si un chargement précédent a été interrompu : charger une base sous un fichier marqueur gardé hors de la sauvegarde, et la recharger si le marqueur est encore là. Il sort avec 64 quand il n’y a rien à faire, auquel cas les fichiers sont seulement remis en place. `vps-platform plugin run NOM COMMANDE [ARGS]` lance n’importe quelle commande d’un plugin, par exemple pour répéter `restore`.

`plugin.sh backup-paths` affiche les chemins absolus à sauvegarder, un par ligne (par exemple `APP_DIR` et un répertoire de données). Un plugin qui ne répond pas est sauvegardé en entier via son `APP_DIR`, avec un avertissement : aucune donnée n’est ignorée en silence.

## Secrets

Gardez les secrets d’un plugin dans `APP_DIR/settings.env` : lignes `CLE=valeur`, mode 0600, hors de Git. Utilisez `settings_load FICHIER "CLE1 CLE2"` et `settings_save FICHIER CLE...` de `lib/settings.sh`. Le fichier n’est jamais chargé avec `source` : une valeur ne peut donc pas s’exécuter. Les clés non autorisées sont signalées par leur nom seulement, un fichier lisible par d’autres utilisateurs est refusé, et l’écriture est atomique. N’affichez jamais un secret.

## Ports publiés

Pour publier une route, appelez `caddy_publish NOM HOTE CIBLE` de `lib/caddy.sh` (et `caddy_unpublish NOM` à la suppression) : la première route démarre Caddy et la dernière suppression l’arrête. Docker publie les ports en contournant le pare-feu de l’hôte. Un plugin ne peut publier un port que sur une adresse de bouclage ou privée (par exemple `127.0.0.1:5984:5984`), et passe par Caddy pour une route publique. Appelez `compose_check_ports compose.yaml`, de `lib/compose-check.sh`, pendant `install` : il échoue et nomme tout service dont un port est ouvert sur toutes les interfaces.

## Tests

`tests/e2-rehearsal.sh` vérifie les fichiers de réglages, la règle des ports et le contrat dans un conteneur jetable, avec le plugin d’essai de `tests/fixtures/plugins/hello`.
