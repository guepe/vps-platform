# Guide de l’opérateur

[Accueil du projet](README.fr.md) · [English](OPERATOR.md)

Préparez un VPS Ubuntu 24.04 vierge, puis vérifiez qu’il est prêt. Aucune application n’est installée à cette étape.

## 1. Initialiser le VPS

Copiez ce dépôt sur le serveur, puis lancez `init` en administrateur avec le nom du compte opérateur et sa clé publique SSH :

```bash
sudo bin/vps-platform init --user ops --ssh-key ~/.ssh/id_ed25519.pub
```

`--ssh-key` accepte un chemin vers un fichier `.pub` ou la clé elle-même. `init` :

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

## Paramètres

| Variable | Valeur par défaut | Rôle |
| --- | --- | --- |
| `VPS_PLATFORM_DIR` | `/opt/vps-platform` | Répertoire de la plateforme |
| `VPS_PLATFORM_NETWORK` | `vps-platform-proxy` | Réseau proxy partagé |

Utilisez les mêmes valeurs pour `init` et `status`.

## Répétition

`tests/e1-rehearsal.sh` exécute `init` et `status` dans un conteneur Ubuntu 24.04 jetable (Docker requis). Elle ne remplace pas une répétition sur une vraie VM, qui couvre aussi systemd et une vraie connexion SSH.
