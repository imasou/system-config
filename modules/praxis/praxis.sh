#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Look after a Praxis system.  (praxis system) installs this as the command
# `praxis', and the installer uses its save-key.

set -euo pipefail

LABEL=praxis-backup
PASSWORD=/etc/praxis-backup-password
MOUNTED=/run/praxis-backup
REPOSITORY=$MOUNTED/restic
KEY=${PRAXIS_KEY:-/etc/zfs/key}
STATE=/var/lib/praxis                   # when the timers last did their work

usage() {
  cat <<EOF
Usage: sudo praxis COMMAND

  save-key [PARTITION]     copy the key of the ZFS pools to a USB stick
  backup-setup PARTITION   keep encrypted backups of /home on this partition
  backup                   make a backup now
  backups                  list the backups
  restore DIRECTORY [ID]   copy the latest backup, or the one with this ID, to a
                           new DIRECTORY
  clean                    delete versions of the system and of programs that are
                           older than a month
EOF
}

die() { echo "error: $*" >&2; exit 1; }

# Partitions with a file system that Linux can write to and that are not in use.
list_partitions() {
  lsblk -npo PATH,SIZE,FSTYPE,LABEL,MOUNTPOINT,PKNAME -P | while read -r line; do
    [[ $line == *'MOUNTPOINT=""'* && $line =~ FSTYPE=\"(vfat|exfat|ext4)\" ]] || continue
    sed 's/ MOUNTPOINT="" PKNAME="[^"]*"//; s/[A-Z]*="\([^"]*\)"/\1/g' <<< "$line"
  done
}

save_key() { # partition-or-empty
  local partition=${1:-} directory copy
  [[ -e $KEY ]] || die "there is no $KEY: the disk passphrase opens the pools"
  if [[ -z $partition ]]; then
    echo "Connect a USB stick.  These partitions can hold the key:"
    sleep 2
    list_partitions
    read -rp "Partition, such as /dev/sdb1 (empty to skip): " partition
    [[ -n $partition ]] || return 1
  fi
  [[ -b $partition ]] || die "$partition is not a partition"
  directory=$(mktemp -d)
  mount "$partition" "$directory" || { rmdir "$directory"; die "cannot mount $partition"; }
  copy=praxis-zfs-key-$(date +%Y-%m-%d)
  if cp "$KEY" "$directory/$copy" && sync && cmp -s "$KEY" "$directory/$copy"; then
    echo "Saved as $copy.  Keep the stick in a safe place: with it and your"
    echo "disks, anyone can read your files."
  else
    copy=
  fi
  umount "$directory"
  rmdir "$directory"
  [[ -n $copy ]] || die "could not write to $partition"
}

# The partition with the backups, if it is connected.
backup_disk() { blkid -c /dev/null -L "$LABEL" || true; }

open_backups() {
  local disk
  [[ -e $PASSWORD ]] || die "first run: praxis backup-setup PARTITION"
  disk=$(backup_disk)
  [[ -n $disk ]] || die "the backup disk is not connected"
  # One at a time: the timer could be at work.
  exec 9> /run/praxis-backup.lock
  flock 9
  mkdir -p "$MOUNTED"
  mountpoint -q "$MOUNTED" || mount "$disk" "$MOUNTED"
  trap 'umount "$MOUNTED"' EXIT
}

run_restic() {
  restic --repo "$REPOSITORY" --password-file "$PASSWORD" \
    --cache-dir /var/cache/praxis-backup "$@"
}

read_password() {
  local first second
  read -rsp "Password for the backups: " first; echo
  [[ ${#first} -ge 8 ]] || die "use at least 8 characters"
  read -rsp "Again: " second; echo
  [[ $first == "$second" ]] || die "the passwords differ"
  (umask 077; printf %s "$first" > "$PASSWORD.new")
}

backup_setup() { # partition
  local partition=${1:?PARTITION is missing} answer
  [[ -b $partition ]] || die "$partition is not a partition"
  ! findmnt -n "$partition" >/dev/null || die "$partition is in use"
  if [[ $(blkid -s LABEL -o value "$partition") == "$LABEL" ]]; then
    echo "$partition already has backups.  Type the password they were made with."
    read_password
  else
    echo "This ERASES $partition:"
    lsblk -o PATH,SIZE,FSTYPE,LABEL,MODEL "$partition"
    read -rp "Type 'erase' to go on: " answer
    [[ $answer == erase ]] || die "nothing was changed"
    read_password
    mkfs.ext4 -q -F -L "$LABEL" "$partition"
  fi
  [[ ! -e $PASSWORD ]] || mv "$PASSWORD" "$PASSWORD.old"
  mv "$PASSWORD.new" "$PASSWORD"
  open_backups
  if [[ -e $REPOSITORY/config ]] && ! run_restic cat config >/dev/null; then
    rm "$PASSWORD"
    [[ ! -e $PASSWORD.old ]] || mv "$PASSWORD.old" "$PASSWORD"
    die "that is not the password of these backups"
  fi
  rm -f "$PASSWORD.old"
  [[ -e $REPOSITORY/config ]] || run_restic init
  echo "Ready.  While the disk is connected, a backup is made once a day.  Without"
  echo "the password, nobody can read the backups, so keep a note of it."
}

backup() {
  local paths=(/home /etc/config.scm)
  [[ ! -e $KEY ]] || paths+=("$KEY")
  open_backups
  run_restic backup --exclude-caches --exclude '/home/*/.cache' "${paths[@]}"
  run_restic forget --keep-daily 7 --keep-weekly 4 --keep-monthly 12 --prune
  done_now backup
}

done_now() { mkdir -p "$STATE"; touch "$STATE/$1"; }

# Whether $1 was last done more than $2 hours ago.  The computer is not always on, so
# the timers check every hour.
is_due() {
  [[ -z $(find "$STATE/$1" -mmin "-$(($2 * 60))" 2>/dev/null) ]]
}

backup_if_due() {
  [[ -e $PASSWORD && -n $(backup_disk) ]] || return 0
  ! is_due backup 20 || backup
}

clean_if_due() { ! is_due clean 168 || clean; }

restore() { # directory snapshot
  local directory=${1:?DIRECTORY is missing}
  [[ ! -e $directory ]] || die "$directory exists; choose a new directory"
  open_backups
  run_restic restore "${2:-latest}" --target "$directory"
}

clean() {
  local profile
  guix system delete-generations 1m || true
  for profile in /var/guix/profiles/per-user/*/{guix-home,guix-profile,current-guix}; do
    [[ ! -L $profile ]] || guix package -p "$profile" --delete-generations=1m || true
  done
  guix gc --free-space=20G
  done_now clean
}

main() {
  local command=${1:-help}
  shift || true
  case $command in
    help | --help) usage; return ;;
    save-key | backup-setup | backup | backup-if-due | backups | restore | clean | \
      clean-if-due) ;;
    *) usage >&2; exit 1 ;;
  esac
  [[ $EUID -eq 0 ]] || die "run this with sudo"
  case $command in
    save-key) save_key "$@" ;;
    backup-setup) backup_setup "$@" ;;
    backup) backup ;;
    backup-if-due) backup_if_due ;;
    backups) open_backups; run_restic snapshots ;;
    restore) restore "$@" ;;
    clean) clean ;;
    clean-if-due) clean_if_due ;;
  esac
}

main "$@"
