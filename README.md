# system-config

[![Build](https://github.com/imasou/system-config/actions/workflows/build.yml/badge.svg?branch=main)](https://github.com/imasou/system-config/actions/workflows/build.yml)

GNU Guix System and Guix Home configuration for a gaming desktop.

- **Encrypted disks, one passphrase**: ext4 for the system, ZFS for `/home` and
  any extra disks
- **Guided installer** for users, disks, desktop, graphics driver, programs and
  services
- **NVIDIA proprietary driver** via the [nonguix](https://gitlab.com/nonguix/nonguix) channel, or Mesa for other hardware
- **Gaming**: Steam, Wine, MangoHud, GameMode, Vulkan

> **Status: installs in a virtual machine, not on real hardware yet.** NVIDIA,
> `startx`, Steam and Wi-Fi are untested. The installer erases the disks you
> choose, so back up their contents first.

## Files

| File | Purpose |
|------|---------|
| `channels.scm` | Channels: official Guix, nonguix, and one with glasses and stream, pinned |
| `configuration.scm` | Operating system: disks, ZFS, NVIDIA, programs, services |
| `settings.scm`, `disks.scm` | Settings of one machine, written by the installer; see `examples/` |
| `home.scm` | PipeWire and `~/.xinitrc` of every user |
| `install.sh` | Installer, started by the live ISO |
| `installer/` | Its menu and the lists that the menu offers |
| `live.scm` | Live installer ISO with the pinned Guix and this repository built in |
| `netboot.scm`, `netboot/` | Small ISO that loads the live ISO over the network |
| `offline.scm`, `offline/` | Live ISO that installs without a network |
| `deploy.scm` | Optional `guix deploy` to a remote machine |
| `.github/` | Workflow that builds the configurations on GitHub Actions |
| `tests/` | Checks of the installer, including an install in a virtual machine |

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
random key in `/etc/zfs/key` instead. **Copy that file to a safe place:** without
it or the system disk, nobody can open the pools.

Besides official Guix, there are two channels.
[nonguix](https://gitlab.com/nonguix/nonguix) has the NVIDIA driver, Steam, the
other kernels and firmware. [guix-channel](https://github.com/imasou/guix-channel)
has packages that are built on your computer: the default window manager,
[glasses](https://github.com/imasou/glasses), its compositor,
[stream](https://github.com/imasou/stream), and the CachyOS and hardened kernels.
`guix pull` checks the signatures of Guix and nonguix. The other channel has none,
so it warns about that; the pinned commit fixes its content.

## Kernels

Set `kernel` in `settings.scm` to one of these:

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

## Usage

New install: get the live ISO, boot it, and follow the menu. See
[INSTALL.md](INSTALL.md).

Existing system, from `/etc/system-config`:

```bash
sudo guix system reconfigure configuration.scm
```

This also applies `home.scm` to every user. A new system uses the Guix it was installed with, so this needs no `guix pull`.
On another Guix machine, run `guix pull -C channels.scm` first, and copy the
files in `examples/` to this directory and edit them.

The desktops are listed in `configuration.scm`; to add a window manager, add its
packages there and in `installer/menu.scm`, and its start command in `home.scm`.

### Updating

`channels.scm` pins each channel to a commit, so every build uses the same
package versions. To update, replace each `commit` with the latest one of its
branch, then pull and reconfigure as above:

```bash
git ls-remote https://git.guix.gnu.org/guix.git master
git ls-remote https://gitlab.com/nonguix/nonguix master
guix pull -C channels.scm
```

The first pull downloads the history of Guix. If the server drops the connection
with an error such as 504, run it again later; the system keeps working.

## Automated builds

GitHub Actions builds the system, the home environment and the live ISO on
pushes to `main` and on pull requests, with the settings in `examples/`. The
live ISO is skipped unless `live.scm`, `netboot.scm`, `netboot/`,
`installer/data.scm`, `channels.scm` or `.github/` changed; start the workflow by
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
  not support new kernels right away. Before updating to a newer kernel, check
  that `guix system build configuration.scm` works.
- GRUB reads the passphrase with the US keyboard layout. Use a long passphrase.

## To do

Before the first real install:

- [x] Build the system: `guix system build configuration.scm`
- [x] Build the home environment: `guix home build home.scm`
- [x] Build the ISO: `guix system image -t iso9660 live.scm`
- [x] Run `install.sh` from the ISO in a UEFI virtual machine
- [x] Confirm that the installed system asks for the passphrase once, mounts
      `/home` and `/storage`, and boots
- [ ] On real hardware, confirm that the desktop works with the NVIDIA driver, and
      that Steam and Wi-Fi work

## License

GPL-3.0-or-later. See [LICENSE](LICENSE).
