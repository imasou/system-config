# Installation

## Quick install

1. **Get a live ISO with ZFS.** Either option works:
   - Build this repository's ISO on any Guix machine. The repository ends up
     in `/etc/system-config` on the ISO.
     ```bash
     guix pull -C channels.scm --disable-authentication
     guix system image -t iso9660 live.scm
     ```
   - Or download the **minimal** ISO from
     [hako/testament](https://codeberg.org/hako/testament/src/branch/master/config/live/README.org)
     and clone this repository once booted.
2. Boot the ISO in UEFI mode and connect to the network. If the graphical Guix
   installer appears, leave it and switch to a root shell with Ctrl+Alt+F3.
3. Run the installer as root:
   ```bash
   /etc/system-config/install.sh /dev/nvme0n1   # or ./install.sh from a clone
   ```
   It asks for your user name, host name, timezone and pool passphrase. It
   then wipes the disk, creates the ESP and the encrypted pool, installs the
   system, and copies the configured repository to `/etc/system-config`.
4. Continue with [step 6](#6-first-boot).

## Manual install

These are the steps `install.sh` automates. The official Guix installer has
no ZFS support, so use one of the ISOs above.

The examples use `/dev/nvme0n1`. Replace it with your disk. For the pool, a
`/dev/disk/by-id/...` path is more reliable.

## 1. Partition

```bash
parted /dev/nvme0n1 -- mklabel gpt \
  mkpart ESP fat32 1MiB 1GiB set 1 esp on \
  mkpart zfs 1GiB 100%
mkfs.fat -F 32 /dev/nvme0n1p1
```

## 2. Create the encrypted pool

```bash
zpool create -o ashift=12 \
  -O encryption=on -O keyformat=passphrase -O keylocation=prompt \
  -O compression=zstd -O atime=off -O xattr=sa -O acltype=posixacl \
  -O mountpoint=none \
  rpool /dev/nvme0n1p2

zfs create -o mountpoint=legacy rpool/root
zfs create -o mountpoint=legacy rpool/home
```

Do not set `normalization` or `utf8only`: they break the reproducibility of
`/gnu/store`.

## 3. Mount

```bash
mount -t zfs rpool/root /mnt
mkdir -p /mnt/home /mnt/efi
mount -t zfs rpool/home /mnt/home
mount /dev/nvme0n1p1 /mnt/efi
herd start cow-store /mnt
```

## 4. Configure

```bash
git clone https://github.com/imasou/system-config system-config
cd system-config
blkid /dev/nvme0n1p1        # UUID for the ESP
```

In `configuration.scm`, replace each `REPLACE-ME` with your value (the ESP
UUID and your user name). Also set `host-name`, `timezone` and `locale`.

## 5. Install

```bash
guix pull -C channels.scm --disable-authentication
hash guix
guix system init configuration.scm /mnt
```

The initrd may refuse a pool that the live ISO did not export, and
`cow-store` keeps the pool busy until the ISO shuts down. So reboot **into the
live ISO again**, export the pool there, and then boot the new system:

```bash
zpool import -f -N rpool
zpool export rpool
reboot
```

`install.sh` avoids this extra reboot by using a private mount namespace.

## 6. First boot

At the prompt, enter the pool passphrase. Then log in as `root`, which has no
password yet, and set passwords:

```bash
passwd
passwd <user>
```

Log in as your user and finish the setup. If you used `install.sh`, the
configured repository is in `/etc/system-config`. Copy it to your home
directory:

```bash
cp -r /etc/system-config ~/system-config
cd ~/system-config
guix pull -C channels.scm --disable-authentication
guix home reconfigure home.scm
startx
```
