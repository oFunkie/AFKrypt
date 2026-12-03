# presence-luks

Auto-unlock a LUKS-encrypted partition (USB drive, disk) on a Raspberry Pi / Linux **while your phone is on your home Wi-Fi**, and lock it again **when the phone leaves**.

```
phone on Wi-Fi     →  ping + MAC verified  →  cryptsetup open + mount
phone gone ~3 min  →  umount + cryptsetup close
```

## Quick install

```bash
git clone <repo-url> presence-luks
cd presence-luks

sudo ./install.sh \
  --device /dev/sda \
  --phone-ip 192.168.1.11 \
  --phone-mac 06:ee:0b:f5:3c:95 \
  --format
```

`--format` **erases** the device, creates a LUKS2 + ext4 partition and asks for a recovery passphrase (write it down!). Without `--format`, `--device` must already be a LUKS partition (e.g. `/dev/sda1`): the installer then only adds the automatic key and the service.

Before you start:

1. **Identify the drive**: `lsblk -o NAME,SIZE,MODEL,TRAN,MOUNTPOINT` (look for `TRAN = usb`).
2. **Fixed IP** for the phone: DHCP reservation in your router (static DHCP leases).
3. **Stable MAC**: with "random MAC" Wi-Fi, Android keeps one fixed MAC per network, but it changes if you forget the network. For the real MAC: Wi-Fi → network → Privacy → "Use device MAC".

## Options

| Option | Purpose | Default |
|---|---|---|
| `-d, --device` | Device or partition (required) | |
| `-i, --phone-ip` | Phone IP address (required) | |
| `-m, --phone-mac` | Phone MAC address (recommended) | no MAC check |
| `--format` | Erase and create LUKS2 + ext4 | off |
| `-u, --user` | Owner of the `docs/` folder | sudo user |
| `-n, --name` | LUKS mapper name | `usbkey` |
| `--mount` | Mount point | `/mnt/usbkey` |
| `--max-miss` | Missed checks before locking | `5` |
| `--interval` | Seconds between checks | `30` |
| `-y, --yes` | Skip the `--format` confirmation | off |

Lock delay ≈ `max-miss × (interval + ~3 s)`, about 3 minutes by default. Raise `--max-miss` if your phone's Wi-Fi sleeps and causes false locks.

The installer is **idempotent**: re-run it to change a setting. It also replaces the old `presence-lock` service if present, and reuses `/etc/luks-keys/usbkey.key` if it still works.

## Usage

```bash
presence-luks status                 # service, phone and partition state
journalctl -u presence-luks -f       # live logs
sudo systemctl restart presence-luks # after editing the config
```

Config file: `/etc/presence-luks/presence-luks.conf`.

### Copying files from Windows

The `docs/` folder (created at install time) belongs to your user. In PowerShell:

```powershell
scp C:\Users\you\Documents\file.pdf ofunkie@192.168.1.XX:/mnt/usbkey/docs/
scp -r C:\Users\you\Documents\MyFolder ofunkie@192.168.1.XX:/mnt/usbkey/docs/
```

WinSCP (SFTP) works too. While the partition is locked, `scp` **fails**, on purpose: the mount point is protected with `chattr +i`, so nothing can be written unencrypted to the SD card.

## Uninstall

```bash
sudo ./install.sh --uninstall           # remove the service, keep the auto key
sudo ./install.sh --uninstall --purge   # also remove /etc/presence-luks
```

Your data stays on the encrypted partition. After `--purge`, only your LUKS passphrase can unlock it.

## Troubleshooting

| Symptom | What to check |
|---|---|
| Never unlocks | `ping 192.168.1.11` and `ip neigh show 192.168.1.11`: the MAC must match `PHONE_MAC` |
| Log says "échec du verrouillage" (lock failed) | A process is using the partition: `sudo lsof /mnt/usbkey` (close terminals inside that folder) |
| False locks while at home | Raise `MAX_MISS`, or disable Wi-Fi power saving on the phone |
| Never locks | The phone is still reachable (Wi-Fi not really off): test with airplane mode |
| MAC changed | Run `ip neigh`, then update `PHONE_MAC` in the config and the DHCP reservation |

Note: the daemon's log messages are currently in French (`déverrouillé` = unlocked, `verrouillé` = locked).

## Security: what this does and doesn't protect

- ✔ Theft of the USB drive alone: unreadable without the Pi.
- ✔ Pi powered off or away from your home network: the partition stays locked.
- ✘ **This is not strong authentication.** Someone on your Wi-Fi who spoofs the phone's IP and MAC can trigger the unlock.
- ✘ **The key file lives on the Pi's SD card** (`/etc/presence-luks/keyfile`, root-only). If the whole Pi is stolen together with its key and booted at your place while the phone is present, access is possible. To go further: encrypt the SD card too, or move to a signed SSH challenge from the phone.
- Keep your **passphrase**: it is the only way in if the key file is lost (dead SD card).
- Back up the LUKS header and store it somewhere other than the Pi:
  `sudo cryptsetup luksHeaderBackup /dev/sda1 --header-backup-file usbkey-header.img`

## How it works

| File | Role |
|---|---|
| `install.sh` | Install, format, uninstall |
| `presence-luks` | Daemon (`run`), `lock`, `status` |
| `presence-luks.service` | systemd unit (locks on stop via `ExecStopPost`) |

Presence = successful `ping` **and** the correct MAC in the ARP table. Locking waits for `MAX_MISS` consecutive misses.

## License

MIT
