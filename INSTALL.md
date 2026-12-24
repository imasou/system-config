# Installation

`install.sh` does the whole installation. **It wipes every disk you give it.**

1. **Get the live ISO.** It includes ZFS and this repository, in
   `/etc/system-config`. On GitHub, open Actions > Build > Run workflow, and
   download `live-iso` from the finished run. Or build it on a Guix machine:
   ```bash
   guix pull -C channels.scm
   guix system image -t iso9660 live.scm
   ```
   Unzip the download, find the USB stick with `lsblk -o NAME,SIZE,MODEL`, and
   write the ISO to it. **This wipes the stick.**
   ```bash
   sudo dd if=live.iso of=/dev/sdX bs=4M status=progress conv=fsync
   ```
2. **Boot it in UEFI mode**, with Secure Boot turned off, and connect to the
   network. If the graphical Guix installer appears, leave it and switch to a
   root shell with Ctrl+Alt+F3.
3. **Find your disks** with `lsblk -o NAME,SIZE,MODEL`.
4. **Run the installer** as root. The first disk is for the system and `/home`,
   so give the SSD first. Any other disks become the `storage` pool:
   ```bash
   /etc/system-config/install.sh /dev/nvme0n1 /dev/sda /dev/sdb
   ```
   It asks for your user name, host name, timezone, the size of the system
   partition, how to combine the storage disks, and one passphrase for
   everything.
5. **Reboot** and enter the passphrase. Then log in as `root`, which has no
   password yet:
   ```bash
   passwd
   passwd <user>
   chown <user> /storage       # if you have storage disks
   ```
6. **Log in as your user** and finish the setup:
   ```bash
   cp -r /etc/system-config ~/system-config
   cd ~/system-config
   guix pull -C channels.scm
   guix home reconfigure home.scm
   startx
   ```

See the [disk layout](README.md#disk-layout) for what the installer creates.

## Adding a disk later

Create an encrypted pool on it with the same key. The system imports and mounts
every pool at boot, so `configuration.scm` needs no change:

```bash
sudo zpool create -o ashift=12 -o autotrim=on \
  -O encryption=on -O keyformat=passphrase \
  -O keylocation=file:///etc/zfs/passphrase \
  -O compression=zstd -O atime=off -O xattr=sa -O acltype=posixacl \
  -O mountpoint=/games games /dev/disk/by-id/DISK
sudo chown "$USER" /games
```

## Recovery

If a pool is missing after boot, log in as `root` and see what ZFS reports:

```bash
herd status zfs
zpool import
zpool status
```

To open the disks from the live ISO:

```bash
cryptsetup open /dev/nvme0n1p2 cryptroot
mount /dev/mapper/cryptroot /mnt
zpool import -f -R /mnt ssd
zfs load-key -L prompt ssd
zfs mount -a
```

Afterwards run `zpool export -a`, or the installed system will not import the
pools.
