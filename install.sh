#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Install system-config from its live ISO (see INSTALL.md).  WIPES the given
# disks.  Run as root from this repository:
#
#   ./install.sh /dev/nvme0n1 [/dev/sda ...]
#
# The first disk gets the ESP, the encrypted ext4 root and an encrypted ZFS
# pool for /home.  Any other disks form a second encrypted pool, mounted on
# /storage.  One passphrase unlocks everything.

set -euo pipefail

POOL=ssd
STORAGE=storage
MNT=/mnt
REPO=$(cd "$(dirname "$0")" && pwd -P)  # resolve /etc symlink into the store

die() { echo "error: $*" >&2; exit 1; }
ask() { local v; read -rp "$1 [$2]: " v; echo "${v:-$2}"; }

# Fill the REPLACE-ME values and host settings in a configuration.scm.
fill_config() { # file luks-uuid esp-uuid user host timezone
  sed -i \
    -e "s|\"REPLACE-ME-LUKS\"|\"$2\"|" \
    -e "s|\"REPLACE-ME-ESP\"|\"$3\"|" \
    -e "s|\"REPLACE-ME-USER\"|\"$4\"|" \
    -e "s|(host-name \"[^\"]*\")|(host-name \"$5\")|" \
    -e "s|(timezone \"[^\"]*\")|(timezone \"$6\")|" \
    "$1"
  ! grep -q "\"REPLACE-ME" "$1" || die "unfilled REPLACE-ME left in $1"
  local value
  for value in "${@:2}"; do
    grep -q "\"$value\"" "$1" || die "could not set '$value' in $1"
  done
}

# Partition number $2 of disk $1: nvme0n1 -> nvme0n1p1, sda -> sda1.
partition() {
  if [[ $1 =~ [0-9]$ ]]; then echo "${1}p$2"; else echo "$1$2"; fi
}

# A name for block device $1 that does not change between boots.
stable_name() {
  local link
  for link in /dev/disk/by-id/* /dev/disk/by-partuuid/*; do
    if [[ $(readlink -f "$link") == "$1" ]]; then echo "$link"; return; fi
  done
  echo "$1"
}

# Create an encrypted pool, unlocked by $KEY_FILE.
create_pool() { # name mountpoint vdev...
  local name=$1 mountpoint=$2
  shift 2
  zpool create -f -o ashift=12 -o autotrim=on \
    -O encryption=on -O keyformat=passphrase -O "keylocation=file://$KEY_FILE" \
    -O compression=zstd -O atime=off -O xattr=sa -O acltype=posixacl \
    -O "mountpoint=$mountpoint" -R "$MNT" \
    "$name" "$@"
  # Where the installed system finds the key.
  zfs set keylocation=file:///etc/zfs/passphrase "$name"
}

# Pull the channels and install, with store writes going to the target disk
# instead of RAM.  Runs in a private mount namespace, like Guix's graphical
# installer: the `cow-store' service leaves its overlay mounted, which would
# keep the pool busy and block `zpool export'.
install_system() { # target config channels
  local rw=$1/tmp/guix-inst db=/var/guix/db
  mkdir -p "$rw/store" "$rw/work" "$rw/cache"
  chmod 1777 "$1/tmp"
  chown 0:30000 "$rw/store"             # guixbuild, as Guix's installer does
  chmod 1775 "$rw/store"

  herd stop guix-daemon
  cp "$db/db.sqlite" "$db/db.save"
  # Runs on failure too: put the live system's daemon back as it was.
  trap 'herd stop guix-daemon || true
        mv /var/guix/db/db.save /var/guix/db/db.sqlite
        rm -f /var/guix/db/db.sqlite-wal /var/guix/db/db.sqlite-shm
        herd start guix-daemon || true' EXIT

  mount --bind "$1/tmp" /tmp
  mount -t overlay \
    -o "lowerdir=/gnu/store,upperdir=$rw/store,workdir=$rw/work" \
    none /gnu/store
  herd start guix-daemon $$             # join this mount namespace

  export XDG_CACHE_HOME=$rw/cache
  # The servers sometimes drop the connection: try again.
  local attempt
  for attempt in 1 2 3 4; do
    guix pull -C "$3" && break
    [[ $attempt -lt 4 ]] || return 1
    sleep 60
  done
  "$HOME/.config/guix/current/bin/guix" system init "$2" "$1"
}

# Allow `source install.sh' to load the functions above.
[[ ${BASH_SOURCE[0]} == "$0" ]] || return 0

# --- Checks ------------------------------------------------------------------

[[ $EUID -eq 0 ]] || die "run as root"
[[ $# -ge 1 ]] || die "usage: $0 /dev/SYSTEM-DISK [/dev/STORAGE-DISK ...]"
for cmd in zpool zfs cryptsetup cpio parted mkfs.fat mkfs.ext4 wipefs blkid \
  unshare guix herd; do
  command -v "$cmd" >/dev/null || die "'$cmd' not found; boot the live ISO (INSTALL.md)"
done
DISKS=()
for disk in "$@"; do
  disk=$(readlink -f "$disk")           # resolve /dev/disk/by-id/... links
  [[ -b $disk && $(lsblk -dnro TYPE "$disk") == disk ]] \
    || die "$disk is not a whole disk"
  [[ -z $(lsblk -nro MOUNTPOINTS "$disk" | tr -d "[:space:]") ]] \
    || die "$disk has mounted partitions"
  [[ " ${DISKS[*]} " != *" $disk "* ]] || die "$disk is given twice"
  DISKS+=("$disk")
done
SYSTEM_DISK=${DISKS[0]}
STORAGE_DISKS=("${DISKS[@]:1}")
modprobe zfs
[[ -d /sys/firmware/efi ]] || die "not booted in UEFI mode"
for pool in "$POOL" "$STORAGE"; do
  ! zpool list "$pool" &>/dev/null || die "a pool named '$pool' is already imported"
done

getent hosts git.guix.gnu.org >/dev/null || die "no network connection"

USER_NAME=$(ask "User name" "user")
[[ $USER_NAME =~ ^[a-z_][a-z0-9_-]*$ ]] || die "invalid user name: $USER_NAME"
HOST=$(ask "Host name" "guix-desktop")
[[ $HOST =~ ^[A-Za-z0-9-]+$ ]] || die "invalid host name: $HOST"
TZ_NAME=$(ask "Timezone" "Europe/Berlin")
[[ $TZ_NAME =~ ^[A-Za-z_]+(/[A-Za-z0-9_+-]+)*$ ]] \
  || die "invalid timezone: $TZ_NAME"

DISK_GIB=$(($(lsblk -bdnro SIZE "$SYSTEM_DISK") / 1024 ** 3))
ROOT_GIB=$(ask "Size of the system partition in GiB (the disk has $DISK_GIB)" 150)
[[ $ROOT_GIB =~ ^[1-9][0-9]*$ ]] || die "invalid size: $ROOT_GIB"
((ROOT_GIB >= 40)) || die "the system partition needs at least 40 GiB"
((ROOT_GIB + 11 <= DISK_GIB)) || die "that leaves no room for /home on $SYSTEM_DISK"

# How the storage disks are combined.
STORAGE_TYPE=()
case ${#STORAGE_DISKS[@]} in
  0 | 1) ;;
  *)
    echo "The storage disks can survive a failure at the cost of space:"
    echo "  mirror  every disk holds a copy of everything"
    echo "  raidz1  one disk may fail (3 disks or more)"
    echo "  raidz2  two disks may fail (4 disks or more)"
    echo "  none    all the space; ALL files are lost if any disk fails"
    if ((${#STORAGE_DISKS[@]} == 2)); then default=mirror; else default=raidz1; fi
    layout=$(ask "Storage layout" "$default")
    case $layout in
      mirror) ;;
      raidz1) ((${#STORAGE_DISKS[@]} >= 3)) || die "raidz1 needs 3 disks" ;;
      raidz2) ((${#STORAGE_DISKS[@]} >= 4)) || die "raidz2 needs 4 disks" ;;
      none) ;;
      *) die "unknown layout: $layout" ;;
    esac
    [[ $layout == none ]] || STORAGE_TYPE=("$layout")
    ;;
esac

echo "Choose the disk passphrase (asked once at every boot, US keyboard layout):"
read -rsp "Passphrase: " PASSPHRASE; echo
read -rsp "Again: " again; echo
[[ $PASSPHRASE == "$again" ]] || die "the passphrases differ"
((${#PASSPHRASE} >= 8)) || die "use at least 8 characters"
if printf %s "$PASSPHRASE" | LC_ALL=C grep -q '[^ -~]'; then
  die "use only ASCII characters"
fi

lsblk "${DISKS[@]}"
echo "ALL DATA ON ${DISKS[*]} WILL BE LOST."
read -rp "Type 'erase' to continue: " confirm
[[ $confirm == erase ]] || die "aborted"

# --- Disks -------------------------------------------------------------------

for disk in "${DISKS[@]}"; do
  wipefs -a "$disk"
done
parted -s "$SYSTEM_DISK" -- mklabel gpt \
  mkpart ESP fat32 1MiB 1GiB set 1 esp on \
  mkpart root 1GiB "$((ROOT_GIB + 1))GiB" \
  mkpart zfs "$((ROOT_GIB + 1))GiB" 100%
udevadm settle 2>/dev/null || sleep 3

ESP=$(partition "$SYSTEM_DISK" 1)
LUKS=$(partition "$SYSTEM_DISK" 2)
ZPART=$(partition "$SYSTEM_DISK" 3)
[[ -b $ESP && -b $LUKS && -b $ZPART ]] || die "partitions did not appear"

# The live system runs from RAM: the secrets do not reach a disk.
SECRETS=$(mktemp -d)
trap 'rm -rf "$SECRETS"' EXIT
KEY_FILE=$SECRETS/passphrase
(umask 077
 printf %s "$PASSPHRASE" > "$KEY_FILE"
 head -c 4096 /dev/urandom > "$SECRETS/key-file.bin")

# GRUB can only unlock LUKS2 with PBKDF2 keys.  The second key is random, so
# it needs no slow derivation.
cryptsetup luksFormat --batch-mode --type luks2 --pbkdf pbkdf2 \
  --key-file "$KEY_FILE" "$LUKS"
cryptsetup luksAddKey --batch-mode --key-file "$KEY_FILE" \
  --pbkdf pbkdf2 --pbkdf-force-iterations 1000 \
  "$LUKS" "$SECRETS/key-file.bin"
cryptsetup open --type luks --allow-discards --key-file "$KEY_FILE" \
  "$LUKS" cryptroot

mkfs.fat -F 32 "$ESP"
mkfs.ext4 -q -L root /dev/mapper/cryptroot
mount /dev/mapper/cryptroot "$MNT"
mkdir -p "$MNT/efi" "$MNT/etc/zfs"
mount "$ESP" "$MNT/efi"

install -m 400 "$KEY_FILE" "$MNT/etc/zfs/passphrase"
(cd "$SECRETS" && echo key-file.bin | cpio --quiet -oH newc) \
  > "$SECRETS/key-file.cpio"
install -m 000 "$SECRETS/key-file.cpio" "$MNT/key-file.cpio"

create_pool "$POOL" /ssd "$(stable_name "$ZPART")"
zfs create "$POOL/home"
if ((${#STORAGE_DISKS[@]} > 0)); then
  vdevs=()
  for disk in "${STORAGE_DISKS[@]}"; do vdevs+=("$(stable_name "$disk")"); done
  create_pool "$STORAGE" /storage "${STORAGE_TYPE[@]}" "${vdevs[@]}"
fi

# --- System ------------------------------------------------------------------

# Keep a configured copy on the new system for later reconfigures.
mkdir -p "$MNT/etc"
cp -R --no-preserve=mode "$REPO" "$MNT/etc/system-config"  # store copy is read-only
CONFIG=$MNT/etc/system-config/configuration.scm
fill_config "$CONFIG" "$(cryptsetup luksUUID "$LUKS")" \
  "$(blkid -s UUID -o value "$ESP")" "$USER_NAME" "$HOST" "$TZ_NAME"

# shellcheck disable=SC2016  # expanded by the inner bash
unshare --mount --propagation private bash -euo pipefail -c \
  'source "$1"; install_system "$2" "$3" "$4"' \
  install "$REPO/install.sh" "$MNT" "$CONFIG" "$MNT/etc/system-config/channels.scm"
rm -rf "$MNT/tmp/guix-inst"

# Export the pools, or the new system refuses to import them.
sync
if ! { zpool export -a && umount -R "$MNT" && cryptsetup close cryptroot; }; then
  die "installed, but could not release the disks. Boot this ISO again and run:
  zpool import -f -N -a && zpool export -a"
fi

cat <<EOF

Done.  Reboot, enter the disk passphrase, log in as root (no password) and run:
  passwd && passwd $USER_NAME
EOF
((${#STORAGE_DISKS[@]} == 0)) || echo "  chown $USER_NAME /storage"
echo "The configured repository is in /etc/system-config; see INSTALL.md."
