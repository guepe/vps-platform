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
- Le durcissement de l’accès reste facultatif, mais il est implémenté par `harden ssh`, `sudo`, `tailscale` et `firewall` (UFW et Fail2ban). Les changements exigent `--apply`. Vérifier la clé de l’opérateur nommé avant d’interdire le mot de passe et la connexion root, et utiliser le fichier SSH préfixé par `00-` pour l’emporter sur cloud-init. `init` accepte désormais `--dry-run` et le sudo sans mot de passe facultatif avec `--sudo`. Komodo et Periphery restent hors périmètre.

## Où reprendre

### Prochaine session — pause après l’activation du 2026-12-11

Commencer ici ; le journal détaillé ci-dessous est chronologique : certaines
mentions anciennes « non testé », « non commité » ou « minuteurs désactivés »
ont été remplacées.

- **Dépôt :** la release publiée de référence `v0.1.0` reste sur `b9f3c94`.
  Corrections Telegram, texte, tests et guides opérateur sont commités dans
  `028a490`. La réconciliation README/passation est dans le commit documentaire
  associé. L’opérateur a explicitement autorisé le push de ces commits vers
  `origin/main` (GitHub) ; aucune nouvelle release ni déplacement du tag demandé.
  Vérifier `git status` et la branche distante à la reprise, plutôt que supposer
  que l’ancien état à huit fichiers non commités existe toujours.
- **VM de test :** `ubuntutemplate`, Ubuntu 24.04.5, opérateur `phde`,
  LAN `192.168.0.211`, Tailscale `100.77.77.110`. Utiliser une clé SSH déjà
  autorisée depuis l’environnement d’exécution ; ne jamais mettre de clé privée
  dans le fil. Empreinte ED25519 du serveur vérifiée :
  `SHA256:LskVgnoV1fYy9Y+nbczR/q+KUpvk4jd2o3U+kkUGIVs`.
- **Accès :** SSH par clé uniquement, root interdit ; UFW et Fail2ban actifs.
  SSH LAN et Tailscale autorisés. L’essai de restriction au seul tailnet a été
  annulé : ne pas supposer que le port 22 est limité à Tailscale. Sudo est
  désormais géré par `/etc/sudoers.d/90-vps-platform-phde` ; le droit temporaire
  de recette a été retiré.
- **Applications :** uniquement CouchDB, sain, lié à `127.0.0.1:5984`.
  Aucune route applicative publique ni certificat configuré.
- **Sauvegarde :** dépôt dédié aux essais `s3://vps-test-platform/restic`,
  `eu-west-1`. Dernières sauvegarde complète/rétention et restauration vérifiées
  réussies via systemd ; instantané restauré `cf48539f`. Ce sont les derniers
  résultats contrôlés, pas une garantie des prochains passages.
- **Secrets laissés sur la VM :** entrée `/opt/vps-platform/backup.env`,
  configuration opérationnelle `/opt/vps-platform/backup/backup.env`, entrée
  Telegram `/opt/vps-platform/telegram.env`, configuration opérationnelle
  `/opt/vps-platform/monitor/settings.env` (tous contrôlés/protégés en `0600`).
  Ne pas afficher, sourcer comme du code shell ni copier leur contenu dans Git.
- **Planifications actives, explicitement autorisées :** sauvegarde quotidienne
  à 03h00 UTC (+0–15 min), restauration mensuelle le 1er à 04h30 UTC (+0–1 h),
  moniteur toutes les cinq minutes. Fuseau VM `Etc/UTC`. Elles restent actives
  pendant la pause, avec écritures/élagage du dépôt de test et notifications
  Telegram. Le premier passage naturel du moniteur à 16h15:01 UTC réussit,
  sans problème ouvert.
- **Version du moniteur :** VM et espace de travail utilisent la correction des
  envois et les messages anglais clarifiés de `028a490`, pas le code `v0.1.0` inchangé.
  SHA-256 actuel :
  `8f525857453756e856e81abeaffedaf3c2fa7a83fb5a8cdba7f3f1e9fd6e8792`.
  Le nouveau format est validé par l’opérateur. Copies de retour arrière et
  preuves réelles sont dans les répertoires `/var/tmp/vps-platform-monitor-*`
  nommés plus bas ; les données applicatives restaurées conservées contiennent
  aussi des secrets et ne sont pas une sauvegarde hors serveur.
- **Contrôles :** 119 contrôles du moniteur réussis localement et dans un
  conteneur hébergé par la VM ; alertes/résolutions et reprises Telegram réelles
  réussies sur VM ; syntaxe/ShellCheck sur 41 fichiers propres. La passe complète
  des 12 scripts précède ces changements du moniteur ; les 11 autres n’ont pas
  été rejoués ensuite. Passations, guides opérateur et backlog Scrum vivant à jour.

À la prochaine session, inspecter l’état avant d’agir : `vps-platform status`,
`vps-platform backup status`, `vps-platform monitor status`,
`systemctl list-timers --all --no-pager 'vps-platform*'` et les résultats/
horodatages des services sauvegarde, restauration et moniteur. Vérifier si le
vrai passage nocturne a réussi et quel instantané a été restauré ; ne pas relancer
une sauvegarde avec élagage juste pour connaître son état. Puis relire les commits
depuis `v0.1.0` et d’éventuels changements locaux ultérieurs. La publication demandée
couvre uniquement ce travail moniteur/documentation ; autres changements, releases
ou déploiements sur un autre serveur exigent leur propre accord. Restent ouverts : observation prolongée/
redémarrage, déclenchement mensuel calendaire, domaine de test pour Let’s Encrypt,
installation du paquet Tailscale sur une VM qui ne l’a pas et suite concernant
la disponibilité du socket Fail2ban. Ne pas réinitialiser la VM, déconnecter
Tailscale ni désactiver les planifications désormais autorisées sans nouvelle demande.

Le socle (`init`, `status`), le cadre des plugins, la sauvegarde Restic vers S3 avec rétention et tests de restauration, la reprise complète (`restore`), Caddy à la demande, la surveillance et les trois plugins sont implémentés. La passation précédente rapporte des répétitions en conteneurs et une validation sur VM jetable avec un bucket S3 de test ; ce sont des résultats historiques, pas des contrôles rejoués pendant la revue de clôture.

Les corrections de revue couvrent le refus des retraits d’éléments invalides, une nouvelle sauvegarde après retrait d’un site, la reprise des imports de base interrompus, `image-rollback` pour Odoo et l’aperçu de rétention en lecture seule avec contrôle du dépôt avant élagage. Les commits suivants ajoutent `init --dry-run`, `init --sudo`, le durcissement facultatif et les procédures de réouverture SSH et de levée d’un bannissement Fail2ban. Le commit `0cf823e` rapporte une correction SIGPIPE SSH découverte sur VM. Le commit `b9f3c94` rapporte un constat sur VM avec Docker 29 : les mises à jour conservent désormais l’ancienne image sous le tag `vps-platform-previous:NAME` pour permettre le retour arrière.

Le tag local `v0.1.0` pointe sur `b9f3c94`. GitHub confirme la [release publiée](https://github.com/guepe/vps-platform/releases/tag/v0.1.0), publiée à `2026-12-10T07:26:10Z` (`gh release view v0.1.0 --repo guepe/vps-platform`). L’installateur cible toujours `main` et accepte `VPS_PLATFORM_REF` pour choisir un tag. Ne pas déplacer le tag existant pour y inclure les changements de documentation.

## Contrôles de clôture v0.1.0

Contrôles exécutés pendant cette réconciliation documentaire :

- `bash -n` : réussi sur les 41 points d’entrée shell, bibliothèques, plugins et scripts de test, dont `install.sh`.
- `shellcheck -x` : réussi sur les mêmes 41 fichiers.
- Les 12 répétitions locales se sont terminées avec le code 0 sur Docker Desktop `29.10.1`, invoquées avec `bash` : `tests/e1-rehearsal.sh`, `tests/e2-rehearsal.sh`, `tests/e3-rehearsal.sh`, `tests/e4-rehearsal.sh`, `tests/e5-couchdb.sh`, `tests/e6-wordpress.sh`, `tests/e7-odoo.sh`, `tests/e8-install.sh`, `tests/e9-rehearsal.sh`, `tests/e10-rehearsal.sh`, `tests/e11-rehearsal.sh`, `tests/e12-rehearsal.sh`. E5 à E7 ont exercé de vrais conteneurs applicatifs, imports, reprises, mises à jour et retraits avec des ressources jetables. Les autres scripts utilisent notamment des dépôts Restic locaux et des services externes simulés ; cette passe n’a utilisé ni S3, ni une vraie API Telegram, ni un vrai VPS Ubuntu.
- Le backlog vivant référencé par [PLAN.fr.md](PLAN.fr.md) est désormais accessible. La synthèse des épiques, le bilan de roadmap et la question de clôture ont été réconciliés avec les statuts détaillés des US ; aucun accord du PO n’a été supposé.

### Recette du socle figée sur le tag, sur la VM jetable

Le 2026-12-10, l’opérateur a fourni l’accès SSH et un sudo temporaire sans mot de
passe sur `ubuntutemplate` (Ubuntu 24.04.5, opérateur `phde`). Au départ, ni
plateforme ni Docker ; Tailscale était déjà connecté et `ufw status` indiquait
un pare-feu inactif. Une unité systemd `ufw` active ne prouve pas à elle seule
que le filtrage des paquets est activé.

- Téléchargement de `install.sh` depuis le tag public `v0.1.0`, comparaison de
  son SHA-256 avec la copie relue dans l’espace de travail, puis exécution avec
  `VPS_PLATFORM_REF=v0.1.0`. Le marqueur `.installed` indique ce tag.
- Exécution de `vps-platform init --user phde --ssh-key FICHIER --dry-run` sans
  sudo avant provisionnement. Identité du compte, empreinte des clés autorisées,
  permissions du home et de SSH, inventaire des paquets et chemins de la
  plateforme identiques avant et après l’aperçu.
- Exécution de `sudo vps-platform init --user phde --ssh-key FICHIER`, puis
  nouvelle session SSH comme `phde`. `vps-platform status` réussit ses quatre
  contrôles et annonce `Platform ready · no applications installed`.
- Une seconde initialisation conserve l’identité du compte, l’empreinte des clés
  autorisées, les permissions, les versions des paquets installés, l’identifiant
  du réseau proxy, la configuration du dépôt Docker et l’empreinte du fichier
  sudoers temporaire. Un nouvel aperçu sans root sur le socle prêt conserve le
  même état contrôlé. Le fichier `authorized_keys` d’origine est inchangé après
  les deux initialisations.
- Confirmation : zéro conteneur Docker, répertoire des applications vide, aucune
  configuration Caddy et aucun minuteur systemd `vps-platform*`. Docker
  `29.10.1`, Compose `v5.8.1`, Restic `0.16.4`. Tailscale reste connecté et UFW
  inactif.

Les éléments de comparaison sont sur la VM de test dans
`/var/tmp/vps-platform-rehearsal.BPUqI1` ; ce n’est pas une sauvegarde hors serveur.
Le droit temporaire `/etc/sudoers.d/90-vps-platform-rehearsal` accordé par
l’opérateur reste en place pour les prochaines répétitions et devra être retiré
à leur fin. L’appartenance au groupe Docker donne également un accès équivalent
aux droits administrateur. À cette étape du socle, aucune application, aucun
dépôt S3, jeton Telegram, route publique ni étape de durcissement n’avait été
configuré. L’essai Tailscale suivant est consigné ci-dessous. Le runner utilisé à
cette étape ne pouvait pas éditer le backlog. Ces résultats ont ensuite été
reportés dans la ligne Delta de son journal avec la correction Telegram,
les statuts des US, la roadmap et les questions ouvertes réconciliés.

### Réauthentification Tailscale sur la VM

Avec l’accord explicite de l’opérateur et une clé fournie dans un fichier `0600`,
vérification d’une nouvelle session SSH LAN et du sudo sans mot de passe, puis
exécution de `sudo tailscale logout`. Le backend est passé à `NeedsLogin`.
L’aperçu de la plateforme a annoncé la connexion sans l’appliquer ; la commande
`sudo vps-platform harden tailscale --hostname ubuntutemplate --auth-key-file
FICHIER --apply` a ensuite réussi. Retour à `Running`, sans alerte de santé,
avec l’IPv4 `100.77.77.110`. Répéter la commande de la plateforme indique que la
connexion existante est conservée. Le fichier fourni a été supprimé et son
absence contrôlée ; son contenu n’a jamais été affiché.

Une nouvelle session SSH LAN et le statut du socle sans application passent
toujours. SSH écoute sur toutes les adresses IPv4/IPv6 et UFW reste inactif.
Une nouvelle connexion SSH à l’IP Tailscale depuis le runner actuel a expiré ;
ce runner ne possède pas d’exécutable `tailscale`. L’opérateur a ensuite confirmé
une connexion SSH réussie depuis son Mac à `100.77.77.110`. C’est une preuve de
bout en bout rapportée par l’opérateur, pas une connexion réussie depuis le runner.
Cet essai
prouve la réauthentification après déconnexion, pas l’installation du paquet
sur une machine sans Tailscale.

### Recette SSH et pare-feu sur la VM

Avec l’accord de l’opérateur, application du durcissement SSH et du parcours
pare-feu par défaut, sans fermer le SSH public/LAN. Une connexion de contrôle SSH
distincte a été gardée pendant chaque première application, avec retour arrière
par cette connexion en cas d’échec de la commande.

- L’aperçu SSH a laissé le fichier de configuration de la plateforme absent.
  L’application a passé `sshd -t`, rechargé le vrai service SSH et produit les
  réglages effectifs `PasswordAuthentication no`, `KbdInteractiveAuthentication
  no`, `PermitRootLogin no`. `authorized_keys` est inchangé. La réapplication
  réussit. De nouvelles sessions SSH LAN comme `phde`, le sudo sans mot de passe
  et le statut de la plateforme passent ensuite.
- L’aperçu du pare-feu a gardé UFW inactif. L’application a installé Fail2ban,
  activé UFW avec refus des entrées et autorisation des sorties, et autorisé
  TCP 22, 80 et 443 en IPv4/IPv6. Une seconde application conserve les empreintes
  des fichiers de règles UFW et de la jail Fail2ban. Les nouvelles connexions
  SSH LAN passent après les deux applications.
- Le test de configuration Fail2ban réussit ; la vraie jail `sshd` rapporte
  maxretry 5, findtime 600 secondes, bantime 3600 secondes et les plages
  loopback/Tailscale ignorées. Aucun essai de force brute ni de bannissement/
  débannissement réel n’a été exécuté.
- Une interrogation immédiatement après le second redémarrage de Fail2ban a
  brièvement échoué, son socket de contrôle n’étant pas prêt. Un contrôle
  ultérieur dans une nouvelle session confirme le service actif, `pong` et les
  réglages attendus de la jail. La commande n’attend actuellement pas que
  Fail2ban soit prêt ; c’est une suite à traiter, pas un échec masqué par les
  contrôles de configuration et d’idempotence réussis.

État actuel de la VM : SSH durci, UFW et Fail2ban actifs, TCP 22 toujours
autorisé sur toutes les interfaces, Tailscale connecté, sudo temporaire de
recette conservé, zéro application. L’opérateur a confirmé une nouvelle connexion
SSH depuis son Mac par Tailscale après ces changements ; le runner n’a pas testé
ce chemin.
Cette passe n’a exécuté ni `--close-public-ssh`, ni annulation SSH, ni cycle de
vie sudo, ni sonde de filtrage des paquets, ni test d’accessibilité depuis
Internet. Reporter aussi ces résultats dans le backlog vivant.

### Restriction du SSH à Tailscale : testée, puis annulée

L’opérateur a ensuite autorisé la fin du durcissement de l’accès. Application
de `harden sudo --user phde --apply`, vérification du propriétaire root, du mode
`0440`, de l’idempotence et de `visudo -c`, puis retrait du fichier sudoers
temporaire de recette. Cet ancien fichier faisait initialement échouer
`visudo -c` à cause de ses permissions ; elles ont été corrigées avant son
retrait. Le sudo sans mot de passe vient désormais du fichier géré par la
plateforme `/etc/sudoers.d/90-vps-platform-phde`, plus du droit temporaire.

Application de `harden firewall --close-public-ssh --confirm close-ssh --apply`
après son aperçu. UFW montre TCP 22 autorisé uniquement sur `tailscale0` en
IPv4/IPv6 ; 80/443 restent autorisés. Une nouvelle connexion SSH LAN a expiré
comme attendu, tandis que la connexion de contrôle conservée et l’état
Tailscale `Running` fonctionnent toujours.

Un minuteur transitoire `vps-platform-ssh-rehearsal-rollback.timer` a été armé
pour rouvrir TCP 22 après dix minutes, sauf confirmation par l’opérateur d’une
**nouvelle** connexion SSH Mac par tailnet sous les règles restreintes. Aucune
confirmation n’est arrivée avant le contrôle programmé. Le minuteur n’avait pas
déclenché (`LastTriggerUSec` vide, prochaine exécution encore dans le futur) :
la session de contrôle conservée a servi à exécuter explicitement
`sudo ufw allow 22/tcp` et arrêter le minuteur. Ne pas présenter le minuteur
lui-même comme un retour arrière automatique prouvé.

État final contrôlé : nouvelle connexion SSH LAN et sudo sans mot de passe géré
par la plateforme réussis ; TCP 22 est de nouveau ouvert en IPv4/IPv6, avec les
règles supplémentaires tailscale0 conservées. SSH reste par clé uniquement,
connexion root interdite ; UFW, Fail2ban et Tailscale sont actifs et le statut du
socle sans application passe. Le droit sudo temporaire est absent. Le master SSH
de recette du runner a été fermé et `.vps-rehearsal-ssh.sock` retiré.
La restriction au seul tailnet **n’est pas** l’état actuel ; la rejouer exige
un nouvel essai encadré et une confirmation de l’opérateur.

### CouchDB et reprise réelle depuis S3 sur la VM reconstruite

Le 2026-12-11, inspection de `/opt/vps-platform/backup.env` sans afficher les
identifiants : fichier de l’opérateur en `0600`, bucket cible
`vps-test-platform`, mot de passe Restic existant. `backup setup --from-file`
a réutilisé le dépôt de test initialisé et écrit la configuration opérationnelle
dans `/opt/vps-platform/backup/backup.env` (`0600`).

- Installation de CouchDB avec l’accès privé par défaut (`127.0.0.1:5984`),
  puis écriture et lecture authentifiée de
  `delta_rehearsal_20261211135637/sample`.
- `backup run --app couchdb` réussit. C’est volontairement une sauvegarde
  partielle : aucun élagage ni mise à jour de l’indicateur de sauvegarde
  complète `BACKUP_LAST_OK`. Le contrôle du dépôt exécuté par cette commande
  contre le vrai S3 réussit également.
- `backup restore-test --app couchdb --keep` récupère l’instantané `65d03e4c`
  depuis `s3://vps-test-platform/restic` (`eu-west-1`), sans cache Restic,
  vérifie le contenu restauré et authentifie l’instance restaurée : une base,
  un document. Puis un conteneur jetable distinct utilisant ces fichiers
  restaurés relit le document témoin exact avec les identifiants restaurés et
  compare ses champs au témoin d’origine. Ce conteneur était sans réseau
  (`--network none`) ni port publié ; il a été supprimé après le contrôle.
- `backup retention --dry-run` réussit sur le vrai dépôt de test et annonce
  qu’aucun élément n’a été supprimé. Les anciens instantanés de test sont aussi
  visibles ; aucun `forget`, prune ou élagage automatique de sauvegarde
  complète n’a été appliqué. Cet aperçu ne prouve pas le parcours en écriture
  de contrôle avant élagage.
- Statut final : une application CouchDB saine, un conteneur applicatif actif,
  port hôte limité à la boucle locale, résultat de restauration `ok` pour
  `couchdb@65d03e4c`. Aucune planification de sauvegarde activée.

La copie restaurée conservée est sous
`/opt/vps-platform/backup/restore-PDX78j` (répertoire de sauvegarde restreint,
contient les secrets applicatifs) ; le témoin attendu non secret est dans
`/var/tmp/vps-platform-rehearsal.BPUqI1/couchdb-witness.json`.
Aucun identifiant n’a été affiché ni copié dans Git. Reporter ce résultat dans
le journal de sprint vivant. L’élagage réel, Telegram sur cette VM reconstruite
et Let’s Encrypt restent des validations distinctes.

### Sauvegarde S3 complète, rétention et recette Telegram

Avec l’accord explicite de l’opérateur, exécution de `backup run` sur le bucket
de test confirmé le 2026-12-11. Le contrôle du dépôt et le parcours de rétention
réelle réussissent : `BACKUP_LAST_RESULT=ok`, `RETENTION_LAST_RESULT=ok`,
horodatage de copie complète `2026-12-11T14:12:43Z`. Ensuite,
`backup restore-test --app couchdb` récupère et vérifie l’instantané `2131263e`
depuis S3 : une base et un document ; `RESTORE_LAST_RESULT=ok`. Contrairement à
la première sauvegarde partielle, cet essai établit l’indicateur de sauvegarde
complète et exerce la rétention réelle après contrôle du dépôt. Il ne simule
pas la corruption d’un dépôt distant.

Le fichier Telegram fourni était `/opt/vps-platform/telegram.env`, pas `.ev`.
Ses variables étaient en minuscules et son mode `0664`. Restriction à `0600`,
normalisation des deux noms de variables uniquement dans un fichier temporaire
`0600`, puis `monitor setup --from-file` ; la copie temporaire a ensuite été
supprimée. Les réglages opérationnels sont dans
`/opt/vps-platform/monitor/settings.env` (`0600`). Ni jeton ni identifiant de chat
n’ont été affichés. Les vraies requêtes Telegram `getMe` et `getChat` réussissent ;
un envoi de test est observé avec HTTP 200.

Pour la recette d’incident réel : arrêt de CouchDB uniquement, deux passages du
moniteur, redémarrage par le plugin, puis deux nouveaux passages du moniteur.
Une fonction `curl` exportée uniquement pour le test appelle le vrai
`/usr/bin/curl` avec les mêmes arguments et entrée standard et consigne seulement
les codes de sortie/HTTP pour observer les envois. Le cycle complet final
enregistre une alerte acceptée avec HTTP 200, aucun nouvel envoi pour la panne
inchangée, une résolution acceptée avec HTTP 200 et aucune résolution en double.
C’est une preuve de transport instrumentée ; l’opérateur a ensuite confirmé
la réception de ces messages. CouchDB est de nouveau sain.

Le premier essai d’incident instrumenté a échoué au niveau du transport
(HTTP `000`) ; le nettoyage de sécurité a redémarré CouchDB, puis le cycle
suivant a réussi comme indiqué ci-dessus. Défaut trouvé dans la version publiée : `monitor_telegram`
ne vérifie ni le succès HTTP/API ni ne propage fiablement l’échec d’envoi, alors
que l’état des incidents est enregistré même en cas d’échec. Une alerte échouée
peut donc ne pas être renvoyée au passage suivant ; le marqueur de rapport
quotidien présente un risque similaire. Le second cycle réussi ne prouve pas
la fiabilité des reprises d’envoi en cas de panne.

La correction suivante et ses preuves de validation sont consignées ci-dessous.

Aucun minuteur récurrent n’a été installé. Le moniteur signale toujours
volontairement `no nightly backup is scheduled` et sort avec le code 1 pour ce
point ouvert ; il ne signale plus d’échec CouchDB. La planification des
sauvegardes nocturnes, tests de restauration mensuels et du moniteur demande une
décision distincte pour cette VM de test. Le vrai certificat Let’s Encrypt reste
ouvert ; la réception du cycle Telegram d’origine a été confirmée par l’opérateur.
Reporter ces résultats et le défaut à traiter dans le backlog vivant.

### Correction des envois Telegram après v0.1.0

Implémentation de l’acquittement HTTP plus JSON `ok: true`, des échecs d’envoi
en code de sortie non nul, d’états distincts pour incidents observés/acquittés,
des reprises aux passages suivants et du marqueur de rapport quotidien écrit
seulement après un envoi accepté. Le statut reflète la santé applicative réelle
et signale séparément l’échec d’envoi. Un envoi réussi n’est pas répété parce
qu’un autre a échoué. Un incident jamais livré qui disparaît est absorbé :
ce n’est pas une file d’historique d’événements. L’ancien état initialise une
fois les acquittements lors de la mise à jour.

Validation :

- Syntaxe Bash et `shellcheck -x` réussis sur les 41 fichiers shell ; liens et
  ancres documentaires et `git diff --check` réussis.
- `bash tests/e10-rehearsal.sh` réussit sur Docker Desktop et sur la VM Ubuntu.
  La dernière passe VM avec les sources finales réussit **100 contrôles** :
  erreurs transport/HTTP/API, réponses invalides/vides, `ok` non booléen,
  reprise des alertes/résolutions, acquittements indépendants, migration,
  reprise quotidienne et mode terminal seul. Les onze autres répétitions n’ont
  pas été rejouées pour cette correction.
- Installation du fichier moniteur contrôlé sur la VM jetable, avec conservation
  de l’original dans
  `/var/tmp/vps-platform-monitor-fix.ZHkB1M/monitor.sh.original`.
  La VM exécute désormais `v0.1.0` plus la correction non commitée du moniteur,
  pas la release publiée inchangée. SHA-256 du fichier installé :
  `41ecd65c7951c89993691905ba7981278bb8eccc615dbf2410e9fcbc03edd351`.
- Cycle réel sur VM : arrêt de CouchDB, envoi forcé vers un port loopback inutilisé
  (curl code 7/HTTP `000`), incident observé mais non acquitté, reprise vers le vrai
  Telegram (HTTP 200 et acceptation API), puis absence de doublon. Après
  redémarrage de CouchDB, échec forcé de l’envoi de résolution, vérification de
  l’état sain avec résolution en attente, reprise réussie et absence de doublon.
  Une fonction curl de test conserve sortie/code de retour et ne consigne que
  le type d’événement et les statuts dans le répertoire des sources de recette.

CouchDB est sain, aucun échec d’envoi ne reste en attente et les minuteurs
récurrents sont toujours absents (l’avertissement attendu de sauvegarde nocturne
reste présent). Aucune opération S3 pendant cette correction. Aucun push ni
release. La livraison n’est pas « exactement une fois » : une réponse perdue après
acceptation ou une interruption avant enregistrement local de l’acquittement
peut entraîner une reprise et un doublon. Les échecs de reprise quotidienne ont
été testés avec la fausse API, sans manipuler le marqueur quotidien réel.

Le backlog Scrum vivant a été mis à jour et vérifié après rechargement :
statut US 9.3, ligne de journal recette/correction Delta, roadmap et questions
ouvertes. L’accord pour implémenter n’a pas été interprété comme une acceptation
formelle du code par le PO.

### Notifications opérateur plus claires

Application du texte approuvé par l’opérateur, en anglais : titres courts,
ligne serveur, état applicatif simple et commande de diagnostic ; rétablissement
positif sans répéter l’ancienne erreur ; avertissement de planification avec
le `--user` de l’opérateur ; test explicitement sans incident. Le bilan distingue
les contrôles réussis des problèmes (`8 checks passed · 1 issue` sur cette VM).
Le format est commun aux notifications du terminal et à Telegram ; clés
d’incidents, diagnostics, acquittements et reprises d’envoi restent inchangés.

`bash tests/e10-rehearsal.sh` réussit localement et sur VM avec **119 contrôles**,
dont les non-régressions des envois. Les 41 fichiers shell passent la syntaxe et
ShellCheck. Texte testé installé sur la VM jetable ; SHA-256 actuel du moniteur :
`8f525857453756e856e81abeaffedaf3c2fa7a83fb5a8cdba7f3f1e9fd6e8792`.
La version précédente, avec la seule correction des envois, est conservée dans
`/var/tmp/vps-platform-monitor-wording.MOovUQ/monitor.sh.before-wording`.

Le vrai Telegram accepte le nouveau message de test et les aperçus explicitement
étiquetés de planification/bilan ; le vrai marqueur quotidien reste inchangé.
Puis un arrêt/redémarrage volontaire de CouchDB produit `CouchDB stopped` et
`CouchDB recovered`, acceptés par l’API, sans répétition des envois aux passages
suivants. CouchDB est de nouveau sain. Aucune opération S3 ni installation de
minuteur. Seule l’absence de sauvegarde nocturne reste un problème ouvert du
moniteur. Les onze autres répétitions n’ont pas été rejouées pour le texte.
Aucun push/release ; documentation opérateur et backlog vivant mis à jour.

### Tâches récurrentes activées sur demande de l’opérateur

L’opérateur a explicitement demandé l’activation après validation du format
des notifications. Exécution de `sudo vps-platform backup schedule --user phde`
et `sudo vps-platform monitor schedule --user phde` sur la VM de test.
Les trois minuteurs sont activés/actifs et leurs six définitions service/minuteur
passent `systemd-analyze verify`. Le fuseau de la VM est `Etc/UTC` :

- Sauvegarde complète quotidienne à 03h00 UTC, avec jusqu’à 15 minutes de délai
  aléatoire ; écrit dans `vps-test-platform` et applique la rétention.
- Test isolé de restauration mensuel le premier jour à 04h30 UTC, avec jusqu’à
  une heure de délai aléatoire.
- Moniteur toutes les cinq minutes. Les minuteurs rattrapent les passages manqués
  et sont conservés au redémarrage.

Démarrage explicite de chaque service par systemd : exécution comme `phde`,
`ExecMainStatus=0` et `Result=success` pour les trois. Sauvegarde complète et
rétention réussies à `2026-12-11T16:14:25Z` ; restauration de test réussie à
`2026-12-11T16:14:32Z`, instantané `couchdb@cf48539f`. Le moniteur annonce ensuite
`No problem open.` CouchDB reste sain. Il s’agit de contrôles d’exécution des
services ; redémarrage, déclenchements calendaires nocturne/mensuel et observation
prolongée n’ont pas été répétés dans cette étape d’activation. La décision
précédente de laisser les minuteurs désactivés est remplacée par cette demande
explicite.
Le premier déclenchement naturel du moniteur a ensuite été observé à
`2026-12-11T16:15:01Z` (`LastTriggerUSec` et début du service concordent),
avec code de sortie 0 et aucun problème ouvert. Le prochain passage calendaire
était à 16h20 UTC.

Preuves retrouvées dans le backlog vivant (historiques, pas rejouées ici) :

- US 1.6 (`init --dry-run`) : implémentée, accord PO en attente. US 7.1, 7.2 et 7.4 (SSH, pare-feu, sudo) : validation VM consignée, accord PO en attente. US 7.3 : implémentée, mais l’installation et la connexion initiale Tailscale avec une clé n’ont pas été testées sur la VM, déjà connectée ; les tests en conteneur utilisent des simulations.
- La dernière ligne de revue consigne les 12 tests réussis sur la VM Docker 29 et une reprise sur serveur vierge avec l’opérateur `ops2` et un instantané CouchDB plus ancien : trois applications restaurées, données identiques, nouvelle sauvegarde et restauration de test réussies. Ces scénarios ne sont plus « jamais testés ».
- `tests/e12-rehearsal.sh` couvre une vraie configuration SSH et sudo dans un conteneur Ubuntu jetable ; les commandes Tailscale, UFW et Fail2ban sont simulées. Il ne prouve ni la connexion réelle au tailnet, ni le filtrage des paquets, ni la reconnexion SSH, ni le rechargement du service sous systemd.
- La nouvelle passe locale ci-dessus confirme les scripts de `b9f3c94` avec uniquement des changements documentaires dans l’espace de travail. Elle ne remplace pas les preuves VM historiques et ne clôt pas les validations réelles restantes.

Preuves de validation restantes et répétitions de non-régression facultatives :

- Obtenir l’accord du PO pour US 1.6 et les validations VM SSH, pare-feu et sudo consignées.
- La réauthentification Tailscale avec une clé passe désormais sur la VM et le SSH par tailnet a été confirmé par l’opérateur avant et après durcissement ; l’installation sans paquet préexistant reste ouverte. Garder une seconde session ouverte. Rejouer l’initialisation, le durcissement SSH, le pare-feu, l’annulation ou le débannissement serait une répétition de non-régression, pas la preuve que les validations VM consignées n’ont jamais eu lieu.
- Obtenir un vrai certificat Let’s Encrypt sur un domaine de test.
- La sauvegarde S3 complète avec rétention, la réception Telegram, la gestion des échecs d’envoi et l’activation des minuteurs récurrents sont consignées ci-dessus. Fonctionnement prolongé, redémarrage et déclenchements calendaires nocturne/mensuel restent non observés dans cette étape d’activation.
- L’installation figée sur le tag et le socle sans application ont désormais été répétés comme indiqué ci-dessus. Ne pas republier la release existante ni changer la référence d’installation par défaut dans cette revue. Toute nouvelle publication exige un accord explicite.

Suites possibles, pas des promesses de `v0.1.0` : montées de version majeure PostgreSQL, MariaDB et Odoo (`update` ne les réalise pas), et imports WordPress autres que tar (zip, `.wpress`). Suivre [AGENTS.md](AGENTS.md) ; rapporter les contrôles réellement exécutés et les essais VM restants.
