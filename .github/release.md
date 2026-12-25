Installers for Guix System with this configuration. See [INSTALL.md](https://github.com/imasou/system-config/blob/@COMMIT@/INSTALL.md).

| File | Use it for |
|------|------------|
| `live.iso` | The regular installer, which downloads the system while installing |
| `netboot.iso` | A small installer, which loads `live.iso` into memory over a wired network |
| `offline.iso.part*` | The installer that needs no network, in parts: `cat offline.iso.part* > offline.iso` |

Compare the files with `SHA256SUMS`: `sha256sum --check --ignore-missing SHA256SUMS`

To install the NVIDIA driver from the offline ISO, also copy [this file from NVIDIA](@URL@) to another USB stick (SHA-256 `@SHA256@`).

### Licences and sources

The ISOs consist of free software and of firmware whose makers allow sharing it. `firmware-licences.tar.gz` has the licences of the firmware. The ISOs contain neither the ZFS kernel module nor any part of the NVIDIA driver or Steam.

They are built from [this commit](https://github.com/imasou/system-config/tree/@COMMIT@), whose `.guix-channel` pins the exact package definitions. `guix build --sources=transitive PACKAGE`, run with those channels, gets the source code of any package on them.
