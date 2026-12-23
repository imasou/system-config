# system-config

[![Build](https://github.com/imasou/system-config/actions/workflows/build.yml/badge.svg?branch=main)](https://github.com/imasou/system-config/actions/workflows/build.yml)

GNU Guix System and Guix Home configuration for a gaming desktop.

- **Encrypted ZFS root**: native ZFS encryption, passphrase asked at boot
- **NVIDIA proprietary driver** via the [nonguix](https://gitlab.com/nonguix/nonguix) channel
- **Gaming**: Steam, Wine, MangoHud, GameMode, Vulkan
- **X11 without a display manager**: log in on a tty, run `startx`

> **Status: builds, but not installed yet.** The system, home environment and ISO
> build with Guix, but none of them has been booted or run.
> `install.sh` wipes the target disk, so try it in a virtual machine first.
> See the [to-do list](#to-do).

## Files

| File | Purpose |
|------|---------|
| `channels.scm` | Channels: Guix (ZFS fork), nonguix, rosenthal |
| `configuration.scm` | Operating system: ZFS, NVIDIA, limine, services |
| `home.scm` | User packages, PipeWire, `~/.xinitrc` |
| `install.sh` | Installer to run inside the live ISO; wipes the target disk |
| `live.scm` | Live installer ISO with ZFS and this repository built in |
| `deploy.scm` | Optional `guix deploy` to a remote machine |
| `.github/` | Workflow that builds the configurations on GitHub Actions |
| `tests/` | `tests/fill-config.sh` checks the installer's config filling |

## Why these channels

Upstream Guix cannot boot from ZFS yet. ZFS root support is in review as
[guix/guix#8346](https://codeberg.org/guix/guix/pulls/8346). Until it is merged,
`channels.scm` pulls Guix from the PR author's fork, which needs
`--disable-authentication`. The
[rosenthal](https://codeberg.org/hako/rosenthal) channel provides the limine
bootloader. Limine boots kernel images stored on the unencrypted EFI partition,
so the bootloader never has to read the encrypted pool. The setup follows the
`dorphine` machine in [hako/testament](https://codeberg.org/hako/testament).

## Usage

New install: build the ISO, boot it, and run
`/etc/system-config/install.sh /dev/DISK`. See [INSTALL.md](INSTALL.md).

Existing system, from this directory:

```bash
guix pull -C channels.scm --disable-authentication
sudo guix system reconfigure configuration.scm
guix home reconfigure home.scm
```

No window manager is included: `startx` opens a terminal. To use one, add it to
`packages` in `home.scm` and start it from the `.xinitrc` entry there.

### Updating

`channels.scm` pins each channel to a commit, so every build uses the same
package versions. To update, replace each `commit` with the latest one of its
branch, then pull and reconfigure as above:

```bash
git ls-remote https://codeberg.org/hako/guix.git trunk
git ls-remote https://gitlab.com/nonguix/nonguix master
git ls-remote https://codeberg.org/hako/rosenthal.git trunk
```

## Automated builds

GitHub Actions builds the system, the home environment and the live ISO on
pushes to `main` and on pull requests, with example values in place of
`REPLACE-ME`. The live ISO is skipped unless `live.scm`, `channels.scm` or
`.github/` changed; start the workflow by hand to build it anyway. The run
summary lists the channel commits used. Nothing built is published, because the
ZFS module may not be distributed in binary form.

## Known limitations

- `guix system roll-back` and `switch-generation` do not update the limine
  menu. Pick an older generation from the boot menu instead.
- The ZFS kernel module may not be distributed in binary form, so it is always
  built locally.
- The default kernel is nonguix's `linux-lts`, which ZFS supports. To use the
  CachyOS kernel (Zen 4 CPUs only), see the comment in `configuration.scm`.

## To do

Before the first real install:

- [x] Build the system: `guix system build configuration.scm`
- [x] Build the home environment: `guix home build home.scm`
- [x] Build the ISO: `guix system image -t iso9660 live.scm`
- [ ] Run `install.sh` from the ISO in a UEFI virtual machine
- [ ] Confirm that the installed system asks for the passphrase, imports the
      pool and boots
- [ ] On real hardware, confirm that `startx` works with the NVIDIA driver and
      that Steam starts

Improvements:

- [ ] Choose a window manager and start it from `.xinitrc` in `home.scm`
- [ ] Set the root and user passwords in `install.sh` instead of at first boot
- [ ] Pin channel commits once a working set is known

Waiting on others:

- [ ] Return to the official Guix channel, with authentication, once
      [guix/guix#8346](https://codeberg.org/guix/guix/pulls/8346) is merged

## License

GPL-3.0-or-later. See [LICENSE](LICENSE).
