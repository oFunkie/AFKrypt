#!/usr/bin/env bash
# presence-luks : installation / désinstallation
# Voir ./install.sh --help
set -euo pipefail

SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONF_DIR="/etc/presence-luks"
CONF_FILE="$CONF_DIR/presence-luks.conf"
BIN="/usr/local/bin/presence-luks"
UNIT="/etc/systemd/system/presence-luks.service"
LEGACY_KEY="/etc/luks-keys/usbkey.key"

DEVICE=""; PHONE_IP=""; PHONE_MAC=""; RUN_USER="${SUDO_USER:-}"
MAPPER_NAME="usbkey"; MOUNT_POINT="/mnt/usbkey"; KEY_FILE="$CONF_DIR/keyfile"
MAX_MISS=5; INTERVAL=30
FORMAT=0; ASSUME_YES=0; UNINSTALL=0; PURGE=0
PASS=""; PART=""
ORIG_ARGS=("$@")

c_red=$'\e[31m'; c_grn=$'\e[32m'; c_ylw=$'\e[33m'; c_off=$'\e[0m'
info() { echo "==> $*"; }
ok()   { echo "${c_grn}✔${c_off} $*"; }
warn() { echo "${c_ylw}!${c_off} $*" >&2; }
die()  { echo "${c_red}✘ $*${c_off}" >&2; exit 1; }

usage() {
  cat <<'EOF'
presence-luks — déverrouille une partition LUKS quand ton téléphone est sur le wifi.

INSTALLATION
  sudo ./install.sh --device /dev/sda --phone-ip 192.168.1.11 \
                    --phone-mac 06:ee:0b:f5:3c:95 --format

OPTIONS OBLIGATOIRES
  -d, --device DEV       Clé / partition à utiliser (ex : /dev/sda ou /dev/sda1)
  -i, --phone-ip IP      IP fixe du téléphone (réservation DHCP conseillée)

OPTIONS
  -m, --phone-mac MAC    MAC du téléphone (fortement conseillé : évite l'usurpation d'IP)
      --format           EFFACE le périphérique, crée une partition LUKS2 + ext4
                         (sans --format, DEV doit déjà être une partition LUKS)
  -u, --user USER        Utilisateur propriétaire du dossier docs/ (défaut : l'utilisateur sudo)
  -n, --name NAME        Nom du mapper LUKS                       (défaut : usbkey)
      --mount PATH       Point de montage                         (défaut : /mnt/usbkey)
      --max-miss N       Absences consécutives avant verrouillage (défaut : 5)
      --interval SEC     Secondes entre deux vérifications        (défaut : 30)
  -y, --yes              Ne demande pas de confirmation pour --format
  -h, --help             Cette aide

DÉSINSTALLATION
  sudo ./install.sh --uninstall           # supprime le service (garde la clé auto)
  sudo ./install.sh --uninstall --purge   # supprime aussi /etc/presence-luks (clé auto incluse)
EOF
}

arg() { [[ $# -ge 2 && -n $2 && $2 != -* ]] || die "$1 attend une valeur"; printf '%s' "$2"; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    -d|--device)    DEVICE="$(arg "$@")"; shift 2 ;;
    -i|--phone-ip)  PHONE_IP="$(arg "$@")"; shift 2 ;;
    -m|--phone-mac) PHONE_MAC="$(arg "$@")"; shift 2 ;;
    -u|--user)      RUN_USER="$(arg "$@")"; shift 2 ;;
    -n|--name)      MAPPER_NAME="$(arg "$@")"; shift 2 ;;
    --mount)        MOUNT_POINT="$(arg "$@")"; shift 2 ;;
    --max-miss)     MAX_MISS="$(arg "$@")"; shift 2 ;;
    --interval)     INTERVAL="$(arg "$@")"; shift 2 ;;
    --format)       FORMAT=1; shift ;;
    -y|--yes)       ASSUME_YES=1; shift ;;
    --uninstall)    UNINSTALL=1; shift ;;
    --purge)        PURGE=1; shift ;;
    -h|--help)      usage; exit 0 ;;
    *)              usage >&2; die "Option inconnue : $1" ;;
  esac
done

if [[ $EUID -ne 0 ]]; then
  command -v sudo >/dev/null || die "Lance ce script en root."
  exec sudo -E bash "$0" "${ORIG_ARGS[@]}"
fi

# ---------------------------------------------------------------- désinstallation
do_uninstall() {
  info "Désinstallation"
  local mp=""
  if [[ -r $CONF_FILE ]]; then mp="$(. "$CONF_FILE"; echo "${MOUNT_POINT:-}")"; fi
  systemctl disable --now presence-luks.service 2>/dev/null || true   # verrouille via ExecStopPost
  rm -f "$UNIT" "$BIN"
  systemctl daemon-reload
  [[ -n $mp && -d $mp ]] && chattr -i "$mp" 2>/dev/null || true
  if (( PURGE )); then
    rm -rf "$CONF_DIR"
    warn "Clé automatique supprimée : seule ta passphrase LUKS déverrouille désormais la partition."
  else
    ok "Config et clé conservées dans $CONF_DIR (--purge pour les supprimer)."
  fi
  ok "presence-luks désinstallé."
}

if (( UNINSTALL )); then do_uninstall; exit 0; fi

# ---------------------------------------------------------------- validation
[[ -n $DEVICE ]]   || { usage >&2; die "--device est obligatoire"; }
[[ -n $PHONE_IP ]] || { usage >&2; die "--phone-ip est obligatoire"; }
[[ -b $DEVICE ]]   || die "$DEVICE n'est pas un périphérique bloc (voir : lsblk)"
[[ $PHONE_IP =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || die "IP invalide : $PHONE_IP"
[[ $MAX_MISS =~ ^[0-9]+$ && $MAX_MISS -ge 1 ]]   || die "--max-miss doit être un entier >= 1"
[[ $INTERVAL =~ ^[0-9]+$ && $INTERVAL -ge 1 ]]   || die "--interval doit être un entier >= 1"
[[ $MOUNT_POINT == /* ]] || die "--mount doit être un chemin absolu"
[[ $MAPPER_NAME =~ ^[A-Za-z0-9_.-]+$ ]] || die "--name invalide (lettres, chiffres, _ . - uniquement)"

if [[ -n $PHONE_MAC ]]; then
  PHONE_MAC="${PHONE_MAC,,}"; PHONE_MAC="${PHONE_MAC//-/:}"
  [[ $PHONE_MAC =~ ^([0-9a-f]{2}:){5}[0-9a-f]{2}$ ]] || die "MAC invalide : $PHONE_MAC"
  case "${PHONE_MAC:1:1}" in
    2|6|a|e) warn "Cette MAC est « aléatoire » : elle reste stable tant que tu ne supprimes pas le réseau wifi du téléphone." ;;
  esac
else
  warn "Sans --phone-mac, n'importe quel appareil prenant cette IP déverrouillera la partition."
fi

if [[ -z $RUN_USER ]] || ! id "$RUN_USER" >/dev/null 2>&1; then
  RUN_USER="$(getent passwd 1000 | cut -d: -f1 || true)"
fi
[[ -n $RUN_USER ]] || die "Utilisateur introuvable, précise --user"
RUN_GROUP="$(id -gn "$RUN_USER")"

# ---------------------------------------------------------------- dépendances
install_deps() {
  local missing=() pair cmd pkg
  for pair in cryptsetup:cryptsetup parted:parted ip:iproute2 ping:iputils-ping mkfs.ext4:e2fsprogs; do
    cmd="${pair%%:*}"; pkg="${pair##*:}"
    command -v "$cmd" >/dev/null || missing+=("$pkg")
  done
  (( ${#missing[@]} )) || return 0
  command -v apt-get >/dev/null || die "Paquets manquants (${missing[*]}), installe-les puis relance."
  info "Installation des paquets : ${missing[*]}"
  apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${missing[@]}"
}

# ---------------------------------------------------------------- anciens services
stop_existing() {
  if systemctl list-unit-files presence-lock.service 2>/dev/null | grep -q presence-lock; then
    warn "Ancien service « presence-lock » détecté : il est remplacé."
    systemctl disable --now presence-lock.service 2>/dev/null || true
    rm -f /etc/systemd/system/presence-lock.service /usr/local/bin/presence-lock.sh
  fi
  systemctl stop presence-luks.service 2>/dev/null || true
  systemctl daemon-reload
  mountpoint -q "$MOUNT_POINT" && umount "$MOUNT_POINT" || true
  [[ -e /dev/mapper/$MAPPER_NAME ]] && cryptsetup close "$MAPPER_NAME" || true
}

# ---------------------------------------------------------------- passphrase
ask_pass() {  # $1 = 1 pour demander confirmation
  local p1 p2
  while true; do
    read -rsp "Passphrase LUKS (accès de secours, à noter) : " p1; echo
    if [[ ${1:-0} -eq 1 ]]; then
      read -rsp "Confirme la passphrase : " p2; echo
      [[ -n $p1 && $p1 == "$p2" ]] || { warn "Vide ou différente, recommence."; continue; }
    fi
    [[ -n $p1 ]] && break
  done
  PASS="$p1"
  (( ${#PASS} >= 8 )) || warn "Passphrase courte (< 8 caractères)."
}

# ---------------------------------------------------------------- format / vérification
prepare_device() {
  local type
  type="$(lsblk -dno TYPE "$DEVICE")"

  if (( ! FORMAT )); then
    cryptsetup isLuks "$DEVICE" || die "$DEVICE n'est pas une partition LUKS. Utilise --format pour la créer (efface tout)."
    PART="$DEVICE"
    return
  fi

  lsblk -nlo MOUNTPOINT "$DEVICE" | grep -qE '^(/|/boot.*|\[SWAP\])$' \
    && die "$DEVICE contient le système (/, /boot ou swap). Refus."

  echo; lsblk -o NAME,SIZE,MODEL,TRAN,FSTYPE,MOUNTPOINT "$DEVICE"; echo
  warn "TOUT le contenu de $DEVICE va être définitivement EFFACÉ."
  if (( ! ASSUME_YES )); then
    local confirm
    read -rp "Tape le chemin du périphérique pour confirmer ($DEVICE) : " confirm
    [[ $confirm == "$DEVICE" ]] || die "Annulé."
  fi
  ask_pass 1

  while read -r m; do [[ -n $m ]] && umount "$m" 2>/dev/null || true; done < <(lsblk -nlo MOUNTPOINT "$DEVICE")

  case "$type" in
    disk)
      lsblk -nlo PATH,TYPE "$DEVICE" | awk '$2=="part"{print $1}' | xargs -r wipefs -a >/dev/null
      wipefs -a "$DEVICE" >/dev/null
      parted -s "$DEVICE" mklabel gpt mkpart "$MAPPER_NAME" 1MiB 100%
      partprobe "$DEVICE" || true
      udevadm settle || true
      for _ in 1 2 3 4 5; do
        PART="$(lsblk -nlo PATH,TYPE "$DEVICE" | awk '$2=="part"{print $1; exit}')"
        [[ -n $PART ]] && break; sleep 1
      done
      [[ -n $PART ]] || die "Partition introuvable après partitionnement."
      ;;
    part) PART="$DEVICE"; wipefs -a "$PART" >/dev/null ;;
    *)    die "Type de périphérique non géré : $type" ;;
  esac

  info "Chiffrement LUKS2 de $PART"
  printf '%s' "$PASS" | cryptsetup luksFormat --batch-mode --type luks2 --key-file=- "$PART"
  ok "Partition chiffrée"
}

# ---------------------------------------------------------------- clé automatique
key_valid() {
  [[ -s $KEY_FILE ]] && cryptsetup open --test-passphrase --key-file "$KEY_FILE" "$PART" 2>/dev/null
}

setup_key() {
  install -d -m 700 "$CONF_DIR"
  if [[ ! -s $KEY_FILE && -s $LEGACY_KEY ]] \
     && cryptsetup open --test-passphrase --key-file "$LEGACY_KEY" "$PART" 2>/dev/null; then
    install -m 400 "$LEGACY_KEY" "$KEY_FILE"
    ok "Clé automatique existante réutilisée"
  fi
  if key_valid; then ok "Clé automatique valide"; return; fi

  [[ -n $PASS ]] || ask_pass 0
  (umask 077; head -c 64 /dev/urandom > "$KEY_FILE.new")
  if ! printf '%s' "$PASS" | cryptsetup luksAddKey "$PART" "$KEY_FILE.new" --key-file=-; then
    rm -f "$KEY_FILE.new"; die "Passphrase incorrecte."
  fi
  chmod 400 "$KEY_FILE.new"; mv -f "$KEY_FILE.new" "$KEY_FILE"
  ok "Clé automatique créée : $KEY_FILE"
}

# ---------------------------------------------------------------- système de fichiers
prepare_fs() {
  mkdir -p "$MOUNT_POINT"
  chattr -i "$MOUNT_POINT" 2>/dev/null || true
  cryptsetup open "$PART" "$MAPPER_NAME" --key-file "$KEY_FILE"
  if ! blkid -p "/dev/mapper/$MAPPER_NAME" >/dev/null 2>&1; then
    info "Création du système de fichiers ext4"
    mkfs.ext4 -q -L "$MAPPER_NAME" "/dev/mapper/$MAPPER_NAME"
  fi
  mount "/dev/mapper/$MAPPER_NAME" "$MOUNT_POINT"
  install -d -o "$RUN_USER" -g "$RUN_GROUP" "$MOUNT_POINT/docs"
  umount "$MOUNT_POINT"
  cryptsetup close "$MAPPER_NAME"
  chattr +i "$MOUNT_POINT"     # empêche d'écrire en clair sur la SD quand la clé est verrouillée
  ok "Dossier $MOUNT_POINT/docs prêt (propriétaire : $RUN_USER)"
}

# ---------------------------------------------------------------- service
install_service() {
  local uuid
  uuid="$(blkid -s UUID -o value "$PART")"
  [[ -n $uuid ]] || die "UUID introuvable pour $PART"

  install -d -m 700 "$CONF_DIR"
  cat > "$CONF_FILE" <<EOF
# Généré par install.sh — modifie puis : sudo systemctl restart presence-luks
PHONE_IP="$PHONE_IP"
PHONE_MAC="$PHONE_MAC"
DEVICE_UUID="$uuid"
MAPPER_NAME="$MAPPER_NAME"
MOUNT_POINT="$MOUNT_POINT"
KEY_FILE="$KEY_FILE"
MAX_MISS=$MAX_MISS
INTERVAL=$INTERVAL
EOF
  chmod 600 "$CONF_FILE"

  install -m 755 "$SRC_DIR/presence-luks" "$BIN"
  install -m 644 "$SRC_DIR/presence-luks.service" "$UNIT"
  systemctl daemon-reload
  systemctl enable --now presence-luks.service >/dev/null 2>&1
  ok "Service presence-luks activé (démarre au boot)"
}

wait_unlock() {
  info "Vérification (jusqu'à $(( INTERVAL + 15 )) s)…"
  for _ in $(seq 1 $(( INTERVAL + 15 ))); do
    mountpoint -q "$MOUNT_POINT" && { ok "Partition déverrouillée : le téléphone est détecté."; return; }
    sleep 1
  done
  warn "Pas encore déverrouillée. Le téléphone est-il sur le wifi ? Voir : journalctl -u presence-luks -f"
}

# ---------------------------------------------------------------- main
install_deps
stop_existing
prepare_device
setup_key
prepare_fs
install_service
wait_unlock

cat <<EOF

Terminé.
  État      : presence-luks status
  Logs      : journalctl -u presence-luks -f
  Fichiers  : scp fichier.pdf $RUN_USER@$(hostname -I | awk '{print $1}'):$MOUNT_POINT/docs/
EOF
