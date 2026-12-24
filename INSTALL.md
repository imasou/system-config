# Installation

The live ISO starts a guided installer. **It erases the disks you choose**, but
only after you have answered everything, it has checked your settings and the
download servers, and you have typed `erase`.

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
2. **Boot it in UEFI mode**, with Secure Boot turned off. The installer appears
   on the first console. To start it again, run
   `/etc/system-config/install.sh`; Ctrl+Alt+F3 opens another shell.
3. **Fill in the menu**, in any order:

   | Entry | Notes |
   |-------|-------|
   | Keyboard | Choose this first: it applies to the passwords you type |
   | Network | Only needed for Wi-Fi, which the new system then uses too |
   | Disks | One disk for the system and `/home`; optionally others for `/storage` |
   | Disk passphrase | Unlocks all disks at every start. Always typed with the US layout |
   | Host name | Name of the computer on the network |
   | Users | One or more, with passwords. Administrators can use `sudo` |
   | Root password | Off by default, because administrators do not need it |
   | Desktop | A desktop environment, a window manager, or none |
   | Login screen | With `none`, log in as text and start the desktop by hand |
   | Graphics | Chosen from your hardware; change it if you like |
   | Audio | PipeWire, PulseAudio or none |
   | Features | Gaming programs, fonts, firewall, compressed swap, Bluetooth, printing and so on |
   | Packages | Search all packages of Guix and nonguix, and add some |
   | Time zone, Language | Of the new system |
   | Answers | Saves your answers to a USB stick, or loads them |
4. **Choose Install.** It takes 20 minutes or more. If a download fails, the
   installer tries again by itself, and then lets you retry, open a shell or
   quit.
5. **Restart**, enter the disk passphrase, and log in as your user. Without a
   login screen, start an X11 desktop with `startx`, and a Wayland one by its
   name, for example `sway`.

The configuration is in `/etc/system-config`, with your answers in
`settings.scm`. To change the desktop, the features or the packages, edit that
file and run
`sudo guix system reconfigure /etc/system-config/configuration.scm`.

## After an interruption

If the installation stopped after it erased the disks, for example because of a
power cut, boot the same ISO again. The installer offers to continue, and keeps
the finished downloads. You can also start this by hand:

```bash
/etc/system-config/install.sh --resume
```

## Without questions

`install.sh` can read its answers from files. The menu entry Answers writes them,
and [tests/answers.scm](tests/answers.scm) and
[tests/credentials.scm](tests/credentials.scm) are examples:

```bash
install.sh --answers=FILE --credentials=FILE                # start from these answers
install.sh --answers=FILE --credentials=FILE --unattended   # ERASES without asking
install.sh --dry-run                                        # changes no disk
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
