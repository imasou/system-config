# Praxis

[![Build](https://github.com/imasou/system-config/actions/workflows/build.yml/badge.svg?branch=main)](https://github.com/imasou/system-config/actions/workflows/build.yml)

A desktop system built on GNU Guix, with a guided installer.

- **Encrypted disks, one passphrase**: ext4 for the system, ZFS for `/home` and
  any extra disks
- **Guided installer** for users, disks, desktop, graphics driver, programs and
  services
- **NVIDIA proprietary driver** via the [nonguix](https://gitlab.com/nonguix/nonguix) channel, or Mesa for other hardware
- **Gaming**: Steam, Wine, MangoHud, GameMode, Vulkan

> **Status: early.** It installs in virtual machines and on a laptop with Mesa. The
> NVIDIA driver and Steam are untested on real hardware. The installer erases the
> disks you choose, so back up their contents first.

## On an installed system

Nothing of this repository is copied to the system. It is a Guix channel, a source
of packages and system parts that Guix itself manages. The system has these files:

| File | Purpose |
|------|---------|
| `/etc/config.scm` | The system: settings from the installer, and partitions |
| `/etc/guix/channels.scm` | Where `guix pull` gets updates; written by the system |
| `~/.config/guix/guix-home-config.scm` | Guix Home: programs, settings and services of one user |

### The system

Edit `/etc/config.scm`, whose comments list the possible settings, and apply it:

```bash
sudo guix system reconfigure /etc/config.scm
```

A new system uses the Guix it was installed with, so this needs no `guix pull`. If
something does not work, choose an older version in the boot menu, or run
`sudo guix system roll-back`.

### Your programs and settings

Every new user has a Guix Home configuration. Edit and apply it, without `sudo`:

```bash
guix home reconfigure ~/.config/guix/guix-home-config.scm
```

Until then, the system sets up only the sound server and `~/.xinitrc` for the user.

Files that Guix Home creates are read-only. For settings that you change often, use
`symlink-to`, as shown in the file, or leave them out.

### Updating

```bash
guix pull
sudo guix system reconfigure /etc/config.scm
guix home reconfigure ~/.config/guix/guix-home-config.scm
```

This gets the versions of Guix and the other channels that Praxis was tested with.
The first pull downloads the history of Guix. If the server drops the connection
with an error such as 504, run it again later; the system keeps working.

To use other versions, give channels with a `commit` in
`~/.config/guix/channels.scm`; those take precedence.

With the Cleanup feature, versions of the system and of programs that are older than
a month are deleted every week. To do it now, run `sudo praxis clean`.

### Backups

`sudo praxis backup-setup PARTITION` prepares a partition of an external disk, which
**erases it**, and asks for a password. While that disk is connected, the system
then backs up `/home`, `/etc/config.scm` and the ZFS key once a day, encrypted with
[restic](https://restic.net). It keeps 7 daily, 4 weekly and 12 monthly backups.

```bash
sudo praxis backup              # make one now
sudo praxis backups             # list them
sudo praxis restore DIRECTORY   # copy the latest to a new directory
```

On a newly installed system, `backup-setup` with the same partition and password
connects to the backups that are there, without erasing them. `/storage` is not
included.

### From an existing Guix System

Save this as `~/.config/guix/channels.scm`, and run `guix pull`:

```scheme
(list (channel
        (name 'praxis)
        (url "https://github.com/imasou/system-config")
        (branch "main")))
```

Then write `/etc/config.scm` after [examples/config.scm](examples/config.scm). To
take over the settings of an earlier version of this project, which kept them in
`/etc/system-config`, run:

```bash
cd /etc/system-config
{ echo "(use-modules (gnu) (praxis system))"
  echo "(praxis-system '"; cat settings.scm; echo "'"; cat disks.scm; echo ")"
} | sudo tee /etc/config.scm
```

After reconfiguring and a restart, `/etc/system-config` and
`~/.config/guix/channels.scm` are no longer needed. Copy
`/etc/skel/.config/guix/guix-home-config.scm` to `~/.config/guix` to start with
Guix Home.

## Disk layout

This is the default. The installer can also use existing partitions, Btrfs instead
of ext4, `/home` without ZFS, and no encryption.

| Where | File system | Contents |
|-------|-------------|----------|
| System disk, 1 GiB | FAT | GRUB |
| System disk, 150 GiB by default | ext4 on LUKS2 | `/`, including `/gnu/store` |
| System disk, the rest | ZFS pool `ssd`, encrypted | `/home` |
| Other disks, if any | ZFS pool `storage`, encrypted | `/storage` |

Guix cannot boot from ZFS yet, so the system is on ext4 and Guix's own
generations take the place of snapshots there. GRUB asks for the passphrase
once. The key for the pools is in `/etc/zfs/passphrase` on the encrypted root,
and is the same passphrase, so the pools can also be unlocked on another
machine. If a pool is missing, the system still boots, without its files.

With strong encryption, the passphrase uses Argon2id instead of PBKDF2, which
makes each guess need 512 MiB of memory. ZFS only has PBKDF2, so its pools get a
random key in `/etc/zfs/key` instead. **Copy that file to a safe place,**
which the installer offers and `sudo praxis save-key` does later: without it or the
system disk, nobody can open the pools.

Besides official Guix, there are two channels.
[nonguix](https://gitlab.com/nonguix/nonguix) has the NVIDIA driver, Steam, the
other kernels and firmware. [guix-channel](https://github.com/imasou/guix-channel)
has packages that are built on your computer: the default window manager,
[glasses](https://github.com/imasou/glasses), its compositor,
[stream](https://github.com/imasou/stream), and the CachyOS and hardened kernels.
`guix pull` checks the signatures of Guix and nonguix. Praxis and guix-channel have
none, so it warns about them. Praxis fixes the content of guix-channel with a
commit.

## Kernels

Set `kernel` in `/etc/config.scm` to one of these:

| Kernel | Description |
|--------|-------------|
| `linux-lts` | Long-term support, the default |
| `linux` | Newest |
| `linux-6.12` | Older long-term support |
| `linux-libre-lts` | Only free software; does not work with the NVIDIA driver |
| `linux-cachyos` | Long-term support, with the patches and settings of [CachyOS](https://github.com/CachyOS/linux-cachyos) for speed |
| `linux-hardened` | Long-term support, with the [linux-hardened](https://github.com/anthraxx/linux-hardened) patch against attacks |

Nobody offers prebuilt packages of the last two, so your computer compiles them,
at the first installation and at each kernel update. This takes hours.

With `linux-hardened`, only root can create user namespaces. Programs with their
own sandbox, such as Chromium and Flatpak, need them, and so does
`guix shell --container`. The `gaming` feature allows them for all users, because
Steam needs them.

## Installing

Get the live ISO, boot it, and follow the menu. See [INSTALL.md](INSTALL.md).

## In this repository

| File | Purpose |
|------|---------|
| `.guix-channel` | Makes this a channel, and pins the channels it builds on |
| `modules/praxis/` | The system and the home environment |
| `examples/` | Example of `/etc/config.scm` |
| `install.sh`, `installer/` | Installer, started by the live ISO |
| `live.scm` | Live ISO with the installer and all channels built in |
| `netboot.scm`, `netboot/` | Small ISO that loads the live ISO over the network |
| `offline.scm`, `offline/` | Live ISO that installs without a network |
| `channels.scm` | The pinned channels, to work on this repository |
| `tests/` | Checks of the installer, including installs in virtual machines |
| `.github/` | Workflow that builds and tests on GitHub Actions |

To build a system from a copy of the repository instead of the channel:

```bash
guix pull -C channels.scm
guix system build -L modules examples/config.scm
```

The desktops are listed in `modules/praxis/system.scm`. To add a window manager, add
its packages there, itself in `installer/menu.scm`, and its start command in
`modules/praxis/home.scm`.

Every Monday, a workflow raises the pinned channels to commits a few days old, tests
them with installs in virtual machines, and opens a pull request. To do this by hand,
run `.github/update-channels.py`, or replace each `commit` in `.guix-channel` with the
latest one of its branch, but not those in an `introduction`:

```bash
git ls-remote https://git.guix.gnu.org/guix.git master
git ls-remote https://gitlab.com/nonguix/nonguix master
```

## Automated builds

GitHub Actions builds the system, the home environment and the live ISO on
pushes to `main` and on pull requests, with the settings in `examples/`. The
live ISO is skipped unless `live.scm`, `netboot.scm`, `netboot/`,
`installer/data.scm`, `.guix-channel` or `.github/` changed; start the workflow by
hand to build it anyway. The summary on the page of each run shows the results,
downloads and versions.

When started by hand, the workflow also builds the netboot and offline ISOs, and
saves all three on the run page for 3 days. With `release`, it publishes them,
and the netboot ISO then knows the address of its live ISO.

No ISO contains the ZFS module, the NVIDIA driver or Steam, because of their
licenses, and the workflow checks this. The regular installer downloads the
sources and the driver. For the offline ISO, the user downloads the driver from
NVIDIA. The new system creates its ZFS pools when it first starts.

When started by hand with `install-test`, the workflow also tests the ISOs in
virtual machines (`tests/install-vm.py`). It installs with the live ISO, cuts the
power halfway, continues, and boots the result; installs next to another system;
installs with the offline ISO and no network; and starts the netboot ISO.

## Known limitations

- Guix does not offer a prebuilt ZFS kernel module, for license reasons, so
  installing and updating build it locally.
- Long-term support kernels are the safest choice: ZFS and the NVIDIA driver do
  not support new kernels right away. If a build fails, the system stays as it is.
- GRUB reads the passphrase with the US keyboard layout. Use a long passphrase.

## License

GPL-3.0-or-later. See [LICENSE](LICENSE).
