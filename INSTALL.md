# Installation

The live ISO starts a guided installer. **It erases the disks you choose**, but
only after you have answered everything, it has checked your settings and the
download servers, and you have typed `erase`.

1. **Get an ISO:**

   | ISO | Network | Notes |
   |-----|---------|-------|
   | `live.iso` | Wired or Wi-Fi | The regular installer |
   | `netboot.iso` | Wired, or a phone that shares its connection over USB | Small. Loads `live.iso` into memory at every start, so it needs about 8 GB of memory |
   | `offline.iso` | None | Needs a USB stick of 16 GB. Has no gaming programs, extra packages or NVIDIA driver; see [below](#without-a-network) |

   On GitHub, open Actions > Build > Run workflow, and download one from the
   finished run. Or build it on a Guix machine:
   ```bash
   guix pull -C channels.scm
   guix system image -t iso9660 -L modules live.scm        # or offline.scm
   guix build -L modules -f netboot.scm
   ```
   Unzip the download, find the USB stick with `lsblk -o NAME,SIZE,MODEL`, and
   write the ISO to it. **This wipes the stick.**
   ```bash
   sudo dd if=live.iso of=/dev/sdX bs=4M status=progress conv=fsync
   ```
2. **Boot it in UEFI mode**, with Secure Boot turned off. The installer appears
   on the first console. To start it again, run
   `/etc/praxis/install.sh`; Ctrl+Alt+F3 opens another shell.
3. **Fill in the menu**, in any order:

   | Entry | Notes |
   |-------|-------|
   | Keyboard | Choose this first: it applies to the passwords you type |
   | Network | Only needed for Wi-Fi, which the new system then uses too |
   | Disks | A whole disk, or existing partitions next to another system; optionally other disks for `/storage` |
   | File systems | ext4 or Btrfs for the system; `/home` on its own ZFS pool or with the system |
   | Encryption | One passphrase unlocks all disks at every start. Always typed with the US layout. "Strong" makes it harder to guess, but needs a [backup of a key](README.md#disk-layout) |
   | Host name | Name of the computer on the network |
   | Users | One or more, with passwords. Administrators can use `sudo` |
   | Root password | Off by default, because administrators do not need it |
   | Desktop | The [glasses](https://github.com/imasou/glasses) window manager by default; or another one, a desktop environment, or none |
   | Login screen | GDM, SDDM, LightDM or tuigreet, which runs in text mode. With `none`, log in as text and start the desktop by hand |
   | Kernel | Long-term support, newest, an older one, only free software, tuned for speed (CachyOS), or [hardened](README.md#kernels). The last two are compiled on your computer, which takes hours, and are not on the offline ISO |
   | Graphics | Chosen from your hardware; change it if you like |
   | Audio | PipeWire, PulseAudio or none |
   | Features | Gaming programs, fonts, firewall, compressed swap, Bluetooth, printing, cleaning up old versions and so on |
   | Packages | Search all packages of Guix and nonguix, and add some |
   | Time zone, Language | Of the new system |
   | Answers | Saves your answers to a USB stick, or loads them |
4. **Choose Install.** It takes 20 minutes or more. If a download fails, the
   installer tries again by itself, and then lets you retry, open a shell or
   quit.
5. **Restart**, enter the disk passphrase, and log in as your user. Without a
   login screen, start an X11 desktop with `startx`, and a Wayland one by its
   name, for example `sway`.

Your answers are in `/etc/config.scm`, and your own programs and settings belong in
`~/.config/guix/guix-home-config.scm`. See
[On an installed system](README.md#on-an-installed-system) for how to change them.

## Without a network

The offline ISO installs every desktop and driver that the menu offers. It builds
some parts on your computer, such as the ZFS module, which takes longer.

NVIDIA's driver is not on it. If you want it, download the file that the installer
names, which the page of the ISO's download also links, on another computer. Copy
it to a second USB stick, not into a folder, and connect that stick before you
choose Install. If the file is missing or damaged, the installer says so before it
changes a disk.

To add Steam or other packages later, connect the new system to a network, edit
`/etc/config.scm` and reconfigure.

## With the netboot ISO

Its menu loads the live ISO that was published with it. The last entry asks for an
address instead, for example of a computer in your network that has `live.iso`:

```bash
python3 -m http.server      # then type http://ADDRESS-OF-THAT-COMPUTER:8000/live.iso
```

It accepts only the `live.iso` that was built together with it.

## Next to another system

Choose Disks, then Keep. This needs an EFI boot partition, whose files are kept,
and one free partition of at least 40 GiB, plus one for `/home` if it is on ZFS.
To make them:

1. In the other system, shrink its partition. In Windows, use Disk Management.
2. In the installer, choose Disks, then Edit, and create the partitions in the
   free space with `cfdisk`.

At a start, choose the system in the boot menu of your computer's firmware.

## Snapshots

With the Snapshots feature, ZFS keeps hourly copies of `/home` for a week. Find
old files in `/ssd/home/.zfs/snapshot/`.

## After an interruption

If the installation stopped after it erased the disks, for example because of a
power cut, boot the same ISO again. The installer offers to continue, and keeps
the finished downloads. You can also start this by hand:

```bash
/etc/praxis/install.sh --resume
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
every pool at boot, so `/etc/config.scm` needs no change. With strong
encryption, use `keyformat=raw` and `/etc/zfs/key` instead:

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

To open the system partition from the live ISO:

```bash
cryptsetup open /dev/nvme0n1p2 cryptroot
mount /dev/mapper/cryptroot /mnt
```

The live ISO has no ZFS. Use another live system that has it to open the pools:

```bash
zpool import -f -R /mnt ssd
zfs load-key -L prompt ssd
zfs mount -a
```

Afterwards run `zpool export -a`, or the installed system will not import the
pools.
