#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Install system-config from a ZFS-capable Guix live ISO (see INSTALL.md).
# WIPES the target disk.  Run as root from this repository:
#
#   ./install.sh /dev/nvme0n1
#
# Steps: partition (ESP + ZFS), create an encrypted pool, fill in
# configuration.scm, pull the channels, run `guix system init', and
# export the pool.

set -euo pipefail

POOL=rpool
MNT=/mnt
REPO=$(cd "$(dirname "$0")" && pwd -P)  # resolve /etc symlink into the store

die() { echo "error: $*" >&2; exit 1; }
ask() { local v; read -rp "$1 [$2]: " v; echo "${v:-$2}"; }

# Fill the REPLACE-ME values and host settings in a configuration.scm.
fill_config() { # file esp-uuid user host timezone
  sed -i \
    -e "s|(uuid \"REPLACE-ME\" 'fat)|(uuid \"$2\" 'fat)|" \
    -e "s|(name \"REPLACE-ME\")|(name \"$3\")|" \
    -e "s|(host-name \"[^\"]*\")|(host-name \"$4\")|" \
    -e "s|(timezone \"[^\"]*\")|(timezone \"$5\")|" \
    "$1"
  ! grep -q "\"REPLACE-ME\"" "$1" || die "unfilled REPLACE-ME left in $1"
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
  guix pull -C "$3" --disable-authentication
  "$HOME/.config/guix/current/bin/guix" system init "$2" "$1"
}

# Allow `source install.sh' to load the functions above.
[[ ${BASH_SOURCE[0]} == "$0" ]] || return 0

# --- Checks ------------------------------------------------------------------

[[ $EUID -eq 0 ]] || die "run as root"
[[ $# -eq 1 ]] || die "usage: $0 /dev/DISK"
DISK=$(readlink -f "$1")                # resolve /dev/disk/by-id/... links
[[ -b $DISK && $(lsblk -dnro TYPE "$DISK") == disk ]] \
  || die "$DISK is not a whole disk"
for cmd in zpool zfs parted mkfs.fat wipefs blkid unshare guix herd; do
  command -v "$cmd" >/dev/null || die "'$cmd' not found; boot the ZFS live ISO (INSTALL.md)"
done
[[ -d /sys/firmware/efi ]] || die "not booted in UEFI mode"
if [[ -n $(lsblk -nro MOUNTPOINTS "$DISK" | tr -d "[:space:]") ]]; then
  die "$DISK has mounted partitions"
fi
if zpool list "$POOL" &>/dev/null; then
  die "a pool named '$POOL' is already imported"
fi

getent hosts codeberg.org >/dev/null || die "no network connection"

USER_NAME=$(ask "User name" "user")
[[ $USER_NAME =~ ^[a-z_][a-z0-9_-]*$ ]] || die "invalid user name: $USER_NAME"
HOST=$(ask "Host name" "guix-desktop")
[[ $HOST =~ ^[A-Za-z0-9-]+$ ]] || die "invalid host name: $HOST"
TZ_NAME=$(ask "Timezone" "Europe/Berlin")
[[ $TZ_NAME =~ ^[A-Za-z_]+(/[A-Za-z0-9_+-]+)*$ ]] \
  || die "invalid timezone: $TZ_NAME"

lsblk "$DISK"
read -rp "ALL DATA ON $DISK WILL BE LOST. Type the disk path to continue: " confirm
[[ $confirm == "$DISK" ]] || die "aborted"

# --- Disk ------------------------------------------------------------------

wipefs -a "$DISK"
parted -s "$DISK" -- mklabel gpt \
  mkpart ESP fat32 1MiB 1GiB set 1 esp on \
  mkpart zfs 1GiB 100%
udevadm settle 2>/dev/null || sleep 3

# nvme0n1 -> nvme0n1p1, sda -> sda1
[[ $DISK =~ [0-9]$ ]] && PART=${DISK}p || PART=$DISK
ESP=${PART}1
ZPART=/dev/disk/by-partuuid/$(blkid -s PARTUUID -o value "${PART}2")
[[ -b $ESP && -b $ZPART ]] || die "partitions did not appear"

mkfs.fat -F 32 "$ESP"
ESP_UUID=$(blkid -s UUID -o value "$ESP")

echo "Choose the pool passphrase (asked at every boot):"
zpool create -f -o ashift=12 \
  -O encryption=on -O keyformat=passphrase -O keylocation=prompt \
  -O compression=zstd -O atime=off -O xattr=sa -O acltype=posixacl \
  -O mountpoint=none -R "$MNT" \
  "$POOL" "$ZPART"
zfs create -o mountpoint=legacy "$POOL/root"
zfs create -o mountpoint=legacy "$POOL/home"

mount -t zfs "$POOL/root" "$MNT"
mkdir -p "$MNT/home" "$MNT/efi"
mount -t zfs "$POOL/home" "$MNT/home"
mount "$ESP" "$MNT/efi"

# --- System ------------------------------------------------------------------

# Keep a configured copy on the new system for later reconfigures.
mkdir -p "$MNT/etc"
cp -R --no-preserve=mode "$REPO" "$MNT/etc/system-config"  # store copy is read-only
CONFIG=$MNT/etc/system-config/configuration.scm
fill_config "$CONFIG" "$ESP_UUID" "$USER_NAME" "$HOST" "$TZ_NAME"

# shellcheck disable=SC2016  # expanded by the inner bash
unshare --mount --propagation private bash -euo pipefail -c \
  'source "$1"; install_system "$2" "$3" "$4"' \
  install "$REPO/install.sh" "$MNT" "$CONFIG" "$MNT/etc/system-config/channels.scm"
rm -rf "$MNT/tmp/guix-inst"

# The installed initrd refuses a pool that this ISO did not export.
if ! { umount -R "$MNT" && zpool export "$POOL"; }; then
  die "installed, but could not export the pool. Boot this ISO again and run:
  zpool import -f -N $POOL && zpool export $POOL"
fi

cat <<EOF

Done.  Reboot, enter the pool passphrase, log in as root (no password) and run:
  passwd && passwd $USER_NAME
The configured repository is in /etc/system-config; see INSTALL.md, step 6.
EOF
