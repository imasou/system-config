#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Install system-config from its live ISO (see INSTALL.md).  The ISO starts this
# on its first console.  Usage, as root:
#
#   ./install.sh [--dry-run] [--answers=FILE] [--credentials=FILE] [--unattended]
#   ./install.sh --resume
#
#   --dry-run      ask and check everything, but change no disk
#   --unattended   do not ask: ERASE the disks named in the answers at once
#   --resume       continue an installation that was interrupted
#
# The system disk gets the ESP, the encrypted ext4 root and an encrypted ZFS pool
# for /home.  Storage disks form a second encrypted pool, mounted on /storage.
# One passphrase unlocks everything.  Nothing is erased before the settings and
# the download servers have been checked.

set -euo pipefail

POOL=ssd
STORAGE=storage
MNT=/mnt
MAPPED=cryptroot
# The name of the root partition tells whether an installation was completed.
UNFINISHED=guix-installing
FINISHED=guix-root
REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)  # /etc links to the store
SERVERS="https://bordeaux.guix.gnu.org https://ci.guix.gnu.org"
NONGUIX_SERVER=https://substitutes.nonguix.org

die() { echo "error: $*" >&2; exit 1; }
step() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }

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

# --- Checks ------------------------------------------------------------------

check_machine() {
  local cmd
  [[ $EUID -eq 0 ]] || die "run as root"
  for cmd in zpool zfs cryptsetup cpio dialog parted mkfs.fat mkfs.ext4 wipefs \
    blkid lsblk unshare guix herd; do
    command -v "$cmd" >/dev/null || die "'$cmd' not found; boot the live ISO (INSTALL.md)"
  done
  # Without its channels, Guix would have to download them, which often fails.
  guix describe 2>/dev/null | grep -q nonguix \
    || die "this Guix lacks the nonguix channel; boot the live ISO (INSTALL.md)"
  [[ -d /sys/firmware/efi ]] || die "not booted in UEFI mode"
  modprobe zfs
}

check_free() {
  local pool
  ! mountpoint -q "$MNT" || die "$MNT is in use; restart, or run: $0 --resume"
  for pool in "$POOL" "$STORAGE"; do
    ! zpool list "$pool" &>/dev/null || die "a pool named '$pool' is already imported"
  done
}

server_works() {
  local attempt
  for attempt in 1 2 3; do
    ! guix repl -- "$REPO/installer/check-server.scm" "$1" || return 0
    sleep $((attempt * 5))
  done
  return 1
}

check_servers() {
  local server working=
  step "Checking the download servers"
  for server in $SERVERS; do
    if server_works "$server"; then working=yes; fi
  done
  [[ -n $working ]] && server_works "$NONGUIX_SERVER"
}

# Compute the whole system from the answers in $1, with placeholders for the disks.
check_configuration() {
  step "Checking the configuration (takes a few minutes)"
  cp -R --no-preserve=mode "$REPO" "$1/check"   # the store copy is read-only
  cp "$1/settings.scm" "$1/check/settings.scm"
  cp "$1/check/examples/disks.scm" "$1/check/disks.scm"
  if ! guix system build --dry-run --no-grafts "$1/check/configuration.scm" \
    > "$1/check.log" 2>&1; then
    tail -n 30 "$1/check.log" >&2
    return 1
  fi
  rm -r "$1/check"
}

# --- Disks -------------------------------------------------------------------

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

# Erase and set up the disks in plan.sh, and mount them on $MNT.
prepare_disks() { # directory with the answers
  local work=$1 disk vdevs=() SYSTEM_DISK ROOT_GIB STORAGE_DISKS STORAGE_LAYOUT
  # shellcheck source=/dev/null
  source "$work/plan.sh"
  KEY_FILE=$work/passphrase

  step "Preparing the disks"
  # Partitions first: old file systems in them could confuse the new system.
  for disk in "$SYSTEM_DISK" "${STORAGE_DISKS[@]}"; do
    lsblk -nro PATH "$disk" | tac | xargs wipefs -a
  done
  parted -s "$SYSTEM_DISK" -- mklabel gpt \
    mkpart ESP fat32 1MiB 1GiB set 1 esp on \
    mkpart "$UNFINISHED" 1GiB "$((ROOT_GIB + 1))GiB" \
    mkpart zfs "$((ROOT_GIB + 1))GiB" 100%
  udevadm settle 2>/dev/null || sleep 3

  local esp luks zpart
  esp=$(partition "$SYSTEM_DISK" 1)
  luks=$(partition "$SYSTEM_DISK" 2)
  zpart=$(partition "$SYSTEM_DISK" 3)
  [[ -b $esp && -b $luks && -b $zpart ]] || die "partitions did not appear"

  # GRUB can only unlock LUKS2 with PBKDF2 keys.  The second key is random, so
  # it needs no slow derivation.
  (umask 077; head -c 4096 /dev/urandom > "$work/key-file.bin")
  cryptsetup luksFormat --batch-mode --type luks2 --pbkdf pbkdf2 \
    --key-file "$KEY_FILE" "$luks"
  cryptsetup luksAddKey --batch-mode --key-file "$KEY_FILE" \
    --pbkdf pbkdf2 --pbkdf-force-iterations 1000 \
    "$luks" "$work/key-file.bin"
  cryptsetup open --type luks --allow-discards --key-file "$KEY_FILE" \
    "$luks" "$MAPPED"

  mkfs.fat -F 32 "$esp"
  mkfs.ext4 -q -L root "/dev/mapper/$MAPPED"
  mount "/dev/mapper/$MAPPED" "$MNT"
  mkdir -p "$MNT/efi" "$MNT/etc/zfs"
  mount "$esp" "$MNT/efi"

  install -m 400 "$KEY_FILE" "$MNT/etc/zfs/passphrase"
  (cd "$work" && echo key-file.bin | cpio --quiet -oH newc) > "$work/key-file.cpio"
  install -m 000 "$work/key-file.cpio" "$MNT/key-file.cpio"

  create_pool "$POOL" /ssd "$(stable_name "$zpart")"
  zfs create "$POOL/home"
  if ((${#STORAGE_DISKS[@]} > 0)); then
    [[ $STORAGE_LAYOUT == none ]] || vdevs=("$STORAGE_LAYOUT")
    for disk in "${STORAGE_DISKS[@]}"; do vdevs+=("$(stable_name "$disk")"); done
    create_pool "$STORAGE" /storage "${vdevs[@]}"
    # The first user, who gets the first ID.
    [[ $(wc -l < "$work/shadow") -lt 2 ]] || chown 1000 "$MNT/storage"
  fi

  # Keep a configured copy on the new system for later changes.
  cp -R --no-preserve=mode "$REPO" "$MNT/etc/system-config"
  cp "$work/settings.scm" "$MNT/etc/system-config/settings.scm"
  cat > "$MNT/etc/system-config/disks.scm" <<EOF
;; Written by install.sh, read by configuration.scm.
((luks . "$(cryptsetup luksUUID "$luks")")
 (esp . "$(blkid -s UUID -o value "$esp")"))
EOF

  # The first boot takes over the passwords in this file.
  install -m 600 "$work/shadow" "$MNT/etc/shadow"
  if [[ -e $work/wifi.nmconnection ]]; then
    install -d -m 700 "$MNT/etc/NetworkManager/system-connections"
    install -m 600 "$work/wifi.nmconnection" \
      "$MNT/etc/NetworkManager/system-connections/wifi.nmconnection"
  fi
}

# The root partition of an interrupted installation, if there is one.
unfinished_partition() {
  lsblk -nro PATH,PARTLABEL | awk -v name="$UNFINISHED" '$2 == name { print $1; exit }'
}

# Mount the disks of an interrupted installation again.
reopen_disks() {
  local luks passphrase disk
  ! mountpoint -q "$MNT" || return 0            # they are still mounted
  luks=$(unfinished_partition)
  [[ -n $luks ]] || die "found no interrupted installation"
  disk=/dev/$(lsblk -dnro PKNAME "$luks")
  if [[ ! -e /dev/mapper/$MAPPED ]]; then
    read -rsp "Disk passphrase: " passphrase; echo
    printf %s "$passphrase" | cryptsetup open --type luks --allow-discards \
      --key-file - "$luks" "$MAPPED"
  fi
  mount "/dev/mapper/$MAPPED" "$MNT"
  mount "$(partition "$disk" 1)" "$MNT/efi"
  [[ -e $MNT/etc/shadow && -e $MNT/etc/system-config/disks.scm ]] \
    || die "that installation stopped while preparing the disks; start again without --resume"
  zpool import -f -N -R "$MNT" "$POOL"
  # There may be no storage disks.
  zpool import -f -N -R "$MNT" "$STORAGE" 2>/dev/null || true
  zfs load-key -a -L "file://$MNT/etc/zfs/passphrase"
  zfs mount -a
}

release_disks() {
  sync
  zpool export -a && umount -R "$MNT" && cryptsetup close "$MAPPED"
}

# --- System ------------------------------------------------------------------

# Install the configuration on $1, with downloads and builds going there instead
# of to RAM.  Runs in a private mount namespace, like Guix's graphical installer:
# the `cow-store' service leaves its overlay mounted, which would keep the disks
# busy.  The store and database stay on the target after a failure, so that the
# next attempt continues where this one stopped.
install_system() { # target
  local rw=$1/tmp/guix-inst db=/var/guix/db live attempt
  chmod 1777 "$1/tmp"

  herd stop guix-daemon
  trap 'herd stop guix-daemon || true; umount /var/guix/db || true
        herd start guix-daemon || true' EXIT

  # They only fit the live system they were made on.
  live=$(readlink -f /run/current-system)
  if [[ $(cat "$rw/live-system" 2>/dev/null) != "$live" ]]; then
    rm -rf "$rw"
    mkdir -p "$rw/store" "$rw/work" "$rw/cache"
    chown 0:30000 "$rw/store"           # guixbuild, as Guix's installer does
    chmod 1775 "$rw/store"
    cp -a "$db" "$rw/db"
    echo "$live" > "$rw/live-system"
  fi
  mount --bind "$1/tmp" /tmp
  mount --bind "$rw/db" "$db"
  mount -t overlay \
    -o "lowerdir=/gnu/store,upperdir=$rw/store,workdir=$rw/work" \
    none /gnu/store
  herd start guix-daemon $$             # join this mount namespace

  export XDG_CACHE_HOME=$rw/cache
  # The servers sometimes drop the connection: try again.
  for attempt in 1 2 3 4; do
    ! guix system init "$1/etc/system-config/configuration.scm" "$1" || return 0
    [[ $attempt -lt 4 ]] || return 1
    echo "That failed.  Trying again in $attempt min; finished downloads are kept."
    sleep $((attempt * 60))
  done
}

# Run install_system in its namespace, as often as the user wants.
install_or_retry() {
  local answer
  step "Installing the system (20 minutes or more)"
  # shellcheck disable=SC2016  # expanded by the inner bash
  until unshare --mount --propagation private bash -euo pipefail -c \
    'source "$1"; install_system "$2"' install "$REPO/install.sh" "$MNT"; do
    answer=quit
    if [[ -z $UNATTENDED ]]; then
      cat <<EOF

The installation stopped; see the messages above.  Your disks are set up and
nothing is lost: finished downloads are kept.
EOF
      read -rp "Try again, open a shell first, or quit? [Try/shell/quit]: " answer || answer=quit
    fi
    case $answer in
      s*) echo "Type 'exit' to return here."; bash -l || true ;;
      q*)
        release_disks || true
        die "not installed.  To continue later, boot this ISO and run: $REPO/install.sh --resume"
        ;;
    esac
  done
}

# Remove the secrets, and free the disks if setting them up was interrupted.
clean_up() {
  rm -rf "$WORK"
  [[ -z $PREPARING ]] || release_disks || true
}

finish() {
  local luks
  luks=$(cryptsetup status "$MAPPED" | awk '$1 == "device:" { print $2 }')
  rm -rf "$MNT/tmp/guix-inst"
  # Export the pools, or the new system refuses to import them.
  release_disks \
    || die "installed, but could not release the disks. Boot this ISO again and run:
  zpool import -f -N -a && zpool export -a"
  parted -s "/dev/$(lsblk -dnro PKNAME "$luks")" name 2 "$FINISHED"

  cat <<EOF

Done.  Restart with \`reboot', remove the USB stick and enter the disk passphrase.
Then log in with your user name and password.

The configuration is in /etc/system-config.  To add your programs, run:
  guix home reconfigure /etc/system-config/home.scm
EOF
}

main() {
  local argument dry_run='' resume='' menu=()
  UNATTENDED=''
  PREPARING=''
  for argument in "$@"; do
    case $argument in
      --dry-run) dry_run=yes ;;
      --resume) resume=yes ;;
      --unattended) UNATTENDED=yes; menu+=("$argument") ;;
      --answers=* | --credentials=*) menu+=("$argument") ;;
      *) die "unknown argument: $argument" ;;
    esac
  done
  check_machine

  if [[ -z $resume && -z $dry_run && -z $UNATTENDED && -n $(unfinished_partition) ]]; then
    read -rp "Continue the interrupted installation on $(unfinished_partition)? [Y/n]: " argument
    [[ $argument == [nN]* ]] || resume=yes
  fi

  if [[ -n $resume ]]; then
    reopen_disks
    check_servers || die "cannot reach the download servers; check the network"
  else
    check_free
    # The live system runs from RAM: the secrets do not reach a disk.
    WORK=$(mktemp -d)
    trap clean_up EXIT
    guix repl -- "$REPO/installer/menu.scm" "$WORK" "${menu[@]}" \
      || die "stopped before changing any disk"
    check_servers \
      || die "cannot reach the download servers; no disk was changed. Check the network and try again"
    check_configuration "$WORK" \
      || die "the configuration does not work; no disk was changed"
    if [[ -n $dry_run ]]; then
      step "Dry run: this would be installed"
      cat "$WORK/plan.sh" "$WORK/settings.scm"
      return
    fi
    PREPARING=yes
    prepare_disks "$WORK"
    PREPARING=
  fi
  install_or_retry
  finish
}

# Allow `source install.sh' to load the functions above.
[[ ${BASH_SOURCE[0]} != "$0" ]] || main "$@"
