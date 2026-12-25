#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Install Praxis from its live ISO (see INSTALL.md).  The ISO starts this
# on its first console.  Usage, as root:
#
#   ./install.sh [--dry-run] [--answers=FILE] [--credentials=FILE] [--unattended]
#   ./install.sh --resume
#
#   --dry-run      ask and check everything, but change no disk
#   --unattended   do not ask: ERASE the disks named in the answers at once
#   --resume       continue an installation that was interrupted
#
# By default, the system disk gets the ESP, the encrypted ext4 root and an encrypted
# ZFS pool for /home.  Storage disks form a second encrypted pool, mounted on
# /storage.  One passphrase unlocks everything.  Nothing is erased before the settings and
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
URL=https://github.com/imasou/system-config
OFFLINE=/etc/praxis-offline              # only on the offline ISO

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
  for cmd in cryptsetup cpio dialog parted mkfs.fat mkfs.ext4 mkfs.btrfs wipefs \
    blkid lsblk unshare guix herd; do
    command -v "$cmd" >/dev/null || die "'$cmd' not found; boot the live ISO (INSTALL.md)"
  done
  # Without its channels, Guix would have to download them, which often fails.
  [[ $(guix describe 2>/dev/null) == *praxis* ]] \
    || die "this Guix lacks the praxis channel; boot the live ISO (INSTALL.md)"
  [[ -d /sys/firmware/efi ]] || die "not booted in UEFI mode"
}

check_free() {
  ! mountpoint -q "$MNT" || die "$MNT is in use; restart, or run: $0 --resume"
}

server_works() {
  local attempt
  for attempt in 1 2 3; do
    ! timeout 30 guix repl -- "$REPO/installer/check-server.scm" "$1" || return 0
    sleep $((attempt * 5))
  done
  return 1
}

# Set SUBSTITUTE_URLS to the servers that work: Guix waits forever for a server
# that accepts connections but does not answer.
check_servers() {
  local server working=
  [[ ! -e $OFFLINE ]] || return 0
  step "Checking the download servers"
  for server in $SERVERS; do
    if server_works "$server"; then
      working+="$server "
    else
      echo "Going on without $server"
    fi
  done
  [[ -n $working ]] && server_works "$NONGUIX_SERVER" || return 1
  export SUBSTITUTE_URLS="$working$NONGUIX_SERVER"
}

# Copy the files that the offline ISO lacks for licence reasons from any connected
# disk.  They are only needed for the NVIDIA driver.
find_provided_files() { # directory with the answers
  local hash url name partition mounted=$1/mounted provided=$1/provided
  mkdir -p "$mounted" "$provided"
  ! grep -qF '(graphics . "mesa")' "$1/settings.scm" || return 0
  while read -r hash url; do
    name=${url##*/}
    step "Looking for $name"
    for partition in $(lsblk -nrpo PATH,FSTYPE | awk 'NF == 2 { print $1 }'); do
      mount -o ro "$partition" "$mounted" 2>/dev/null || continue
      if [[ -f $mounted/$name ]]; then
        echo "Found it on $partition"
        cp "$mounted/$name" "$provided"
      fi
      umount "$mounted"
      ! sha256sum --check --status <<< "$hash  $provided/$name" 2>/dev/null || continue 2
    done
    [[ ! -e $provided/$name ]] || echo "But it is damaged." >&2
    cat >&2 <<EOT

The NVIDIA driver is not on this ISO.  Download this file on another computer:
  $url
Copy it to a USB stick, not into a folder, and connect the stick.  Or choose
"mesa" as the graphics driver.
EOT
    return 1
  done < "$OFFLINE/provided"
}

# Compute the whole system from the answers in $1, with placeholders for the disks.
check_configuration() {
  local options=(--dry-run --no-grafts)
  step "Checking the configuration (takes a few minutes)"
  (
    # shellcheck source=/dev/null
    source "$1/plan.sh"
    write_configuration "$1/settings.scm" "$1/config.scm" \
      12345678-1234-1234-1234-123456789abc \
      12345678-1234-1234-1234-123456789abd ABCD-1234
  )
  if [[ -e $OFFLINE ]]; then
    options+=(--no-substitutes)
  else
    options+=(--substitute-urls="$SUBSTITUTE_URLS")
  fi
  if ! guix system build "${options[@]}" "$1/config.scm" \
    > "$1/check.log" 2>&1; then
    tail -n 30 "$1/check.log" >&2
    return 1
  fi
}

# --- Disks -------------------------------------------------------------------

# Write the configuration of the system, for the settings in $1 and the variables
# of plan.sh.
write_configuration() { # settings file luks-uuid root-uuid esp-uuid
  cat > "$2" <<EOF
;; Your system.  Apply changes with:
;;
;;   sudo guix system reconfigure /etc/config.scm
;;
;; Possible settings:
;;   kernel        "linux-lts", "linux", "linux-6.12", "linux-libre-lts",
;;                 "linux-cachyos", "linux-hardened"
;;   graphics      "nvidia", "nvidia-open", "mesa"
;;   audio         "pipewire", "pulseaudio", "none"
;;   login-screen  "gdm", "sddm", "lightdm", "tuigreet", "none"
;;   desktop       "none", "glasses", "gnome", "plasma", "xfce", "mate", "lxqt",
;;                 "enlightenment", "sway", "hyprland", "niri", "river", "labwc",
;;                 "i3", "awesome", "bspwm", "openbox", "qtile"
;;   features      bluetooth, printing, firewall, power, zram, ssh, fonts, gaming,
;;                 cleanup (of versions older than a month), snapshots
;;   packages      programs for all users; see \`guix search'
;;
;; To change anything else, name the system below and inherit from it:
;;
;;   (define base (praxis-system ...))
;;
;;   (operating-system
;;     (inherit base)
;;     (services (cons (service tor-service-type)
;;                     (operating-system-user-services base))))

(use-modules (gnu)
             (praxis system))

(praxis-system
 ;; Settings.
$(sed "/^;/d" "$1" | sed "1s/^/ '/; 2,\$s/^/  /")
 ;; Partitions, from the installation.
 '((luks . $([[ -z $ENCRYPT ]] && echo '#f' || echo "\"$3\""))
   (root . "$4")
   (root-type . "$ROOT_TYPE")
   (esp . "$5")
   (home-pool? . $([[ $HOME_ON == zfs ]] && echo '#t' || echo '#f'))
   (storage-pool? . $( ((${#STORAGE_DISKS[@]} > 0)) && echo '#t' || echo '#f'))
   (removable? . $([[ -n $SYSTEM_DISK ]] && echo '#t' || echo '#f'))))
EOF
}

# Have the new system create a pool when it starts: see (praxis system).  The
# live ISO has no ZFS, because it is disputed whether a kernel with the ZFS module
# may be distributed.  The new system builds the module itself.
create_pool_later() { # name mountpoint owner dataset-or-empty vdev...
  local name=$1 mountpoint=$2 owner=$3 dataset=$4 encryption='' device devices=()
  shift 4
  case $ENCRYPT in
    standard) encryption="-O encryption=aes-256-gcm -O keyformat=passphrase \\
  -O keylocation=file:///etc/zfs/passphrase" ;;
    strong) encryption="-O encryption=aes-256-gcm -O keyformat=raw \\
  -O keylocation=file:///etc/zfs/key" ;;
  esac
  for device in "$@"; do
    [[ $device != /dev/* ]] || devices+=("$device")
  done
  cat > "$MNT/etc/zfs/create-$name" <<EOF
# Written by install.sh.  The system runs this until it has worked once, and then
# deletes it.
set -e
for device in ${devices[*]}; do
  for second in 1 2 3 4 5 6 7 8 9 10; do
    [ -e "\$device" ] || sleep 1
  done
done
# These disks were empty: a pool on them is from an earlier try.
zpool import -f -N ${devices[*]/#/-d } $name 2>/dev/null ||
zpool create -f -m none -o ashift=12 -o autotrim=on $encryption \\
  -O compression=zstd -O atime=off -O xattr=sa -O acltype=posixacl $name $*
zfs load-key -r $name 2>/dev/null || true
# Not when creating the pool, which fails if files of an earlier start are there.
zfs set mountpoint=$mountpoint $name
zfs mount -a
chown $owner $mountpoint
EOF
  [[ -z $dataset ]] || cat >> "$MNT/etc/zfs/create-$name" <<EOF
zfs list $name/$dataset >/dev/null 2>&1 || zfs create $name/$dataset
EOF
}

# The disk and the number of partition $1, as arguments for parted.
partition_location() {
  echo "/dev/$(lsblk -dnro PKNAME "$1") $(cat "/sys/class/block/$(basename "$1")/partition")"
}

# Name partition $1, for unfinished_partition.
name_partition() { # partition name
  local disk number
  read -r disk number <<< "$(partition_location "$1")"
  parted -s "$disk" name "$number" "$2"
  settle
}

settle() {
  udevadm settle 2>/dev/null || sleep 3
}

# Erase SYSTEM_DISK and set ESP, ROOT and HOME_PARTITION to its new partitions.
partition_system_disk() {
  local end=100% home=()
  if [[ $HOME_ON == zfs ]]; then
    end=$((ROOT_GIB + 1))GiB
    home=(mkpart zfs "$end" 100%)
  fi
  parted -s "$SYSTEM_DISK" -- mklabel gpt \
    mkpart ESP fat32 1MiB 1GiB set 1 esp on \
    mkpart "$UNFINISHED" 1GiB "$end" "${home[@]}"
  settle
  ESP=$(partition "$SYSTEM_DISK" 1)
  ROOT=$(partition "$SYSTEM_DISK" 2)
  [[ $HOME_ON != zfs ]] || HOME_PARTITION=$(partition "$SYSTEM_DISK" 3)
}

# Set up the disks in plan.sh, erasing what it names, and mount them on $MNT.
prepare_disks() { # directory with the answers
  local work=$1 disk device luks='' root esp owner=0 vdevs=()
  local SYSTEM_DISK ROOT_GIB ESP ROOT HOME_PARTITION ROOT_TYPE HOME_ON ENCRYPT
  local pbkdf=(--pbkdf pbkdf2)
  local STORAGE_DISKS STORAGE_LAYOUT
  # shellcheck source=/dev/null
  source "$work/plan.sh"
  KEY_FILE=$work/passphrase

  step "Preparing the disks"
  # Partitions first: old file systems in them could confuse the new system.
  for disk in $SYSTEM_DISK "${STORAGE_DISKS[@]}"; do
    lsblk -nro PATH "$disk" | tac | xargs wipefs -a
  done
  if [[ -n $SYSTEM_DISK ]]; then
    partition_system_disk
  else
    name_partition "$ROOT" "$UNFINISHED"
  fi
  [[ -b $ESP && -b $ROOT && ( $HOME_ON != zfs || -b $HOME_PARTITION ) ]] \
    || die "partitions did not appear"
  # An earlier file system can start where a new partition does.
  # shellcheck disable=SC2086  # HOME_PARTITION may be empty
  wipefs -a "$ROOT" $HOME_PARTITION

  device=$ROOT
  if [[ -n $ENCRYPT ]]; then
    # Argon2id needs much memory for every guess, which makes guessing on graphics
    # cards slow.  GRUB computes it several times slower than Linux.
    [[ $ENCRYPT != strong ]] || pbkdf=(--pbkdf argon2id --pbkdf-memory 524288
      --pbkdf-parallel 1 --pbkdf-force-iterations 4)
    # The second key is random, so it needs no slow derivation.
    (umask 077; head -c 4096 /dev/urandom > "$work/key-file.bin")
    cryptsetup luksFormat --batch-mode --type luks2 --cipher aes-xts-plain64 \
      --key-size 512 "${pbkdf[@]}" \
      --key-file "$KEY_FILE" "$ROOT"
    cryptsetup luksAddKey --batch-mode --key-file "$KEY_FILE" \
      --pbkdf pbkdf2 --pbkdf-force-iterations 1000 \
      "$ROOT" "$work/key-file.bin"
    cryptsetup open --type luks --allow-discards --key-file "$KEY_FILE" \
      "$ROOT" "$MAPPED"
    device=/dev/mapper/$MAPPED
  fi

  # Keep the files of other systems in an existing ESP.
  [[ -z $SYSTEM_DISK && $(blkid -s TYPE -o value "$ESP") == vfat ]] \
    || mkfs.fat -F 32 "$ESP"
  "mkfs.$ROOT_TYPE" -q -L root "$device"
  mount "$device" "$MNT"
  mkdir -p "$MNT/efi" "$MNT/etc/zfs"
  mount "$ESP" "$MNT/efi"

  if [[ -n $ENCRYPT ]]; then
    if [[ $ENCRYPT == strong ]]; then
      # ZFS only has PBKDF2: with the passphrase, its pools would be the easier
      # target.
      (umask 077; head -c 32 /dev/urandom > "$MNT/etc/zfs/key")
    else
      install -m 400 "$KEY_FILE" "$MNT/etc/zfs/passphrase"
    fi
    (cd "$work" && echo key-file.bin | cpio --quiet -oH newc) > "$work/key-file.cpio"
    install -m 000 "$work/key-file.cpio" "$MNT/key-file.cpio"
  fi

  if [[ $HOME_ON == zfs ]]; then
    create_pool_later "$POOL" /ssd 0 home "$(stable_name "$HOME_PARTITION")"
  fi
  if ((${#STORAGE_DISKS[@]} > 0)); then
    [[ $STORAGE_LAYOUT == none ]] || vdevs=("$STORAGE_LAYOUT")
    for disk in "${STORAGE_DISKS[@]}"; do vdevs+=("$(stable_name "$disk")"); done
    # The first user gets the first ID.
    [[ $(wc -l < "$work/shadow") -lt 2 ]] || owner=1000
    create_pool_later "$STORAGE" /storage "$owner" '' "${vdevs[@]}"
  fi

  [[ -z $ENCRYPT ]] || luks=$(cryptsetup luksUUID "$ROOT")
  root=$(blkid -s UUID -o value "$device")
  esp=$(blkid -s UUID -o value "$ESP")
  write_configuration "$work/settings.scm" "$MNT/etc/config.scm" \
    "$luks" "$root" "$esp"

  # For initialize_system, also if it has to be resumed.  The first boot empties
  # /tmp.
  if [[ -e $work/provided ]]; then
    mkdir -p "$MNT/tmp"
    cp -R "$work/provided" "$MNT/tmp/provided"
  fi

  # The first boot takes over the passwords in this file.
  install -m 600 "$work/shadow" "$MNT/etc/shadow"
  if [[ -e $work/wifi.nmconnection ]]; then
    install -d -m 700 "$MNT/etc/NetworkManager/system-connections"
    install -m 600 "$work/wifi.nmconnection" \
      "$MNT/etc/NetworkManager/system-connections/wifi.nmconnection"
  fi
  sync                                  # --resume needs these files
}

# The root partition of an interrupted installation, if there is one.
unfinished_partition() {
  lsblk -nro PATH,PARTLABEL | awk -v name="$UNFINISHED" '$2 == name { print $1; exit }'
}

# Mount the disks of an interrupted installation again.
reopen_disks() {
  local device passphrase esp
  device=$(unfinished_partition)
  [[ -n $device ]] || die "found no interrupted installation"
  # After a failed attempt, they can still be mounted.
  release_disks || die "$MNT is in use; restart and try again"
  if cryptsetup isLuks "$device"; then
    if [[ ! -e /dev/mapper/$MAPPED ]]; then
      read -rsp "Disk passphrase: " passphrase; echo
      printf %s "$passphrase" | cryptsetup open --type luks --allow-discards \
        --key-file - "$device" "$MAPPED"
    fi
    device=/dev/mapper/$MAPPED
  fi
  mount "$device" "$MNT"
  if [[ ! -e $MNT/etc/shadow || ! -e $MNT/etc/config.scm ]]; then
    release_disks || true
    die "that installation stopped while preparing the disks; start again without --resume"
  fi
  esp=$(sed -n 's/^ *(*(esp \. "\(.*\)").*/\1/p' "$MNT/etc/config.scm")
  mount "/dev/disk/by-uuid/$esp" "$MNT/efi"
}

release_disks() {
  sync
  ! mountpoint -q "$MNT" || umount -R "$MNT" || return 1
  [[ ! -e /dev/mapper/$MAPPED ]] || cryptsetup close "$MAPPED"
}

# --- System ------------------------------------------------------------------

# Like `guix system init', but without a network if this is the offline ISO.
initialize_system() { # configuration target
  local file
  if [[ -e $OFFLINE ]]; then
    for file in "$2"/tmp/provided/*; do
      [[ ! -e $file ]] || guix download "file://$file" || return
    done
    guix repl -- "$REPO/offline/init.scm" "$1" "$2"
  else
    guix system init --substitute-urls="$SUBSTITUTE_URLS" "$1" "$2"
  fi
}

# Install the configuration on $1, with downloads and builds going there instead
# of to RAM.  Runs in a private mount namespace, like Guix's graphical installer:
# the `cow-store' service leaves its overlay mounted, which would keep the disks
# busy.  The store and database stay on the target after a failure, so that the
# next attempt continues where this one stopped.
install_system() { # target
  local rw=$1/tmp/guix-inst db=/var/guix/db live boot attempt restarted=
  mkdir -p "$1/tmp"
  chmod 1777 "$1/tmp"

  saver=                                # not local: the trap runs after the return
  herd stop guix-daemon
  trap '[[ -z $saver ]] || kill "$saver" || true
        herd stop guix-daemon || true; umount /var/guix/db || true
        herd start guix-daemon || true' EXIT

  live=$(readlink -f /run/current-system)
  boot=$(cat /proc/sys/kernel/random/boot_id)
  if [[ -e $rw/boot && $(cat "$rw/boot") != "$boot" ]]; then
    # After a power cut, go back to the last saved database, whose files are all
    # on the disk: see save-database.scm.  Copy the system from the start.
    rm -rf "$rw/db/db.sqlite"* "$rw/store/.links" "$rw/cache" "$1/gnu" "$1/var/guix"
    [[ ! -e $rw/saved.sqlite ]] || cp "$rw/saved.sqlite" "$rw/db/db.sqlite"
    mkdir "$rw/cache"
    restarted=yes
  fi
  # The files only fit the live system they were made on.
  if [[ $(cat "$rw/live-system" 2>/dev/null) != "$live" || ! -e $rw/db/db.sqlite ]]; then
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
  if [[ -n $restarted ]]; then
    guix repl -- "$REPO/installer/prune-database.scm" "$db/db.sqlite"
  fi
  herd start guix-daemon $$             # join this mount namespace

  export XDG_CACHE_HOME=$rw/cache
  echo "$boot" > "$rw/boot"
  guix repl -- "$REPO/installer/save-database.scm" \
    "$db/db.sqlite" "$rw/saved.sqlite" &
  saver=$!
  # The servers sometimes drop the connection: try again.
  for attempt in 1 2 3 4; do
    ! initialize_system "$1/etc/config.scm" "$1" || return 0
    [[ $attempt -lt 4 ]] || return 1
    echo "That failed.  Trying again in $attempt min; finished downloads are kept."
    sleep $((attempt * 60))
    check_servers || true               # another one may work now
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
  local answer
  rm -rf "$MNT/tmp/guix-inst"
  if [[ -z $UNATTENDED && -e $MNT/etc/zfs/key ]]; then
    step "Saving the key of the ZFS pools"
    echo "Without this key or the system disk, nobody can open the pools."
    until PRAXIS_KEY=$MNT/etc/zfs/key "$REPO/modules/praxis/praxis.sh" save-key; do
      read -rp "The key was not saved.  Try again? [Y/n]: " answer || break
      [[ $answer != [nN]* ]] || break
    done
  fi
  release_disks || die "installed, but could not release the disks; restart now"
  name_partition "$(unfinished_partition)" "$FINISHED"

  cat <<EOF

Done.  Restart with \`reboot', remove the USB stick and enter the disk passphrase.
Then log in with your user name and password.

To save the key of encrypted ZFS pools later, run \`sudo praxis save-key\`.

Your system is described in /etc/config.scm, and your own programs and settings
in ~/.config/guix/guix-home-config.scm.  To change them, see $URL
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
    if [[ -e $OFFLINE ]]; then
      find_provided_files "$WORK" || die "a file is missing; no disk was changed"
    fi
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
