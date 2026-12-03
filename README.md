# presence-luks

Une partition LUKS (clé USB, disque) sur un Raspberry Pi / Linux qui **se déverrouille quand ton téléphone est sur le wifi maison** et **se reverrouille quand il part**.

```
tel sur le wifi  →  ping + MAC vérifiés  →  cryptsetup open + mount
tel absent ~3 min →  umount + cryptsetup close
```

## Installation rapide

```bash
git clone <url-du-repo> presence-luks
cd presence-luks

sudo ./install.sh \
  --device /dev/sda \
  --phone-ip 192.168.1.11 \
  --phone-mac 06:ee:0b:f5:3c:95 \
  --format
```

`--format` **efface** le périphérique, crée une partition LUKS2 + ext4 et te demande une passphrase de secours (à noter !). Sans `--format`, `--device` doit déjà être une partition LUKS (ex. `/dev/sda1`) : l'installateur ajoute juste la clé automatique et le service.

Avant de lancer :

1. **Identifier la clé** : `lsblk -o NAME,SIZE,MODEL,TRAN,MOUNTPOINT` (cherche `TRAN = usb`).
2. **IP fixe** pour le tel : réservation DHCP dans ta box (Baux DHCP statiques).
3. **MAC stable** : en wifi « MAC aléatoire », Android garde une MAC fixe par réseau, mais elle change si tu oublies le réseau. Pour la MAC réelle : Wi-Fi → réseau → Confidentialité → « Utiliser l'adresse MAC du téléphone ».

## Options

| Option | Rôle | Défaut |
|---|---|---|
| `-d, --device` | Périphérique ou partition (obligatoire) | |
| `-i, --phone-ip` | IP du téléphone (obligatoire) | |
| `-m, --phone-mac` | MAC du téléphone (conseillé) | aucune vérif |
| `--format` | Efface et crée LUKS2 + ext4 | non |
| `-u, --user` | Propriétaire de `docs/` | utilisateur sudo |
| `-n, --name` | Nom du mapper LUKS | `usbkey` |
| `--mount` | Point de montage | `/mnt/usbkey` |
| `--max-miss` | Absences avant verrouillage | `5` |
| `--interval` | Secondes entre deux vérifications | `30` |
| `-y, --yes` | Pas de confirmation pour `--format` | non |

Délai de verrouillage ≈ `max-miss × (interval + ~3 s)`. Par défaut ~3 min. Monte `--max-miss` si ton tel met son wifi en veille et provoque de faux verrouillages.

L'installateur est **idempotent** : relance-le pour changer un réglage. Il remplace aussi l'ancien service `presence-lock` s'il existe et réutilise `/etc/luks-keys/usbkey.key` si elle fonctionne.

## Utilisation

```bash
presence-luks status                 # état du service, du tel, de la partition
journalctl -u presence-luks -f       # logs en direct
sudo systemctl restart presence-luks # après modif de la config
```

Config : `/etc/presence-luks/presence-luks.conf`.

### Envoyer des fichiers depuis Windows

Le dossier `docs/` (créé à l'installation) appartient à ton utilisateur. Dans PowerShell :

```powershell
scp C:\Users\toi\Documents\fichier.pdf ofunkie@192.168.1.XX:/mnt/usbkey/docs/
scp -r C:\Users\toi\Documents\MonDossier ofunkie@192.168.1.XX:/mnt/usbkey/docs/
```

Ou avec WinSCP (SFTP). Quand la partition est verrouillée, le `scp` **échoue** : c'est voulu. Le point de montage est protégé par `chattr +i`, donc rien ne peut s'écrire en clair sur la carte SD.

## Désinstallation

```bash
sudo ./install.sh --uninstall           # retire le service, garde la clé auto
sudo ./install.sh --uninstall --purge   # retire aussi /etc/presence-luks
```

Les données restent sur la partition chiffrée. Avec `--purge`, seule ta passphrase LUKS les déverrouille.

## Dépannage

| Symptôme | Piste |
|---|---|
| Ne se déverrouille pas | `ping 192.168.1.11` et `ip neigh show 192.168.1.11` : la MAC doit correspondre à `PHONE_MAC` |
| « échec du verrouillage » | un processus utilise la partition : `sudo lsof /mnt/usbkey` (ferme les terminaux dans ce dossier) |
| Faux verrouillages à la maison | augmente `MAX_MISS`, ou désactive l'économie d'énergie wifi du tel |
| Ne verrouille jamais | le tel reste joignable (wifi pas vraiment coupé) : teste en mode avion |
| La MAC a changé | `ip neigh`, puis mets à jour `PHONE_MAC` dans la config et la réservation DHCP |

## Sécurité : ce que ça protège, et ce que ça ne protège pas

- ✔ Vol de la clé USB seule : illisible sans le Pi.
- ✔ Pi éteint ou hors de chez toi : la partition reste verrouillée.
- ✘ **Ce n'est pas une authentification forte.** Quelqu'un sur ton wifi qui usurpe l'IP et la MAC du tel peut déclencher le déverrouillage.
- ✘ **Le fichier clé est sur la carte SD du Pi** (`/etc/presence-luks/keyfile`, root uniquement). Vol du Pi entier avec la clé, puis démarrage chez toi avec le tel présent : accès possible. Pour aller plus loin : chiffrer aussi la SD, ou passer à un challenge SSH signé par le tel.
- Garde ta **passphrase** : c'est le seul accès si le fichier clé est perdu (SD morte).
- Sauvegarde l'en-tête LUKS, à stocker ailleurs que sur le Pi :
  `sudo cryptsetup luksHeaderBackup /dev/sda1 --header-backup-file usbkey-header.img`

## Fonctionnement

| Fichier | Rôle |
|---|---|
| `install.sh` | Installation, format, désinstallation |
| `presence-luks` | Démon (`run`), `lock`, `status` |
| `presence-luks.service` | Unité systemd (verrouille à l'arrêt via `ExecStopPost`) |

Présence = `ping` réussi **et** MAC correcte dans la table ARP. Le verrouillage attend `MAX_MISS` absences consécutives.

## Licence

MIT
