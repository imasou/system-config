# Root on ZFS (experimental)

Starts Guix System from an encrypted ZFS dataset, with official Guix and its `zfs`
package. The installer does not use this: its default is still an ext4 root with
ZFS for the other data. Do not use it on a computer whose data you need.

## How it works

- **Initrd:** it imports the pool, asks for the passphrase and mounts the root
  dataset. It waits up to 20 seconds for all disks of the pool.
- **GRUB:** it cannot read all ZFS pools reliably, so it does not have to. Kernels,
  initrds and the rest of what GRUB needs are copied to a FAT partition on `/boot`,
  which is also the EFI system partition. If an update is interrupted before
  everything is copied, GRUB uses the last complete configuration.
- **Other datasets:** those with a mount point, such as `/home`, are mounted before
  the home directories are created.

The code is part of the Praxis channel: `zfs-root-operating-system` in
[`(praxis zfs-root)`](../modules/praxis/zfs-root.scm) applies it to an existing
`operating-system`, as in `example.scm`, and
[`(gnu bootloader boot-partition)`](../modules/gnu/bootloader/boot-partition.scm)
is the GRUB wrapper, which does not depend on ZFS.

## Installing

You need a system with ZFS to install from. The installer ISOs have none, because
ZFS modules cannot be shared freely. `test.py` has the exact commands. In short:

1. Create a FAT partition for `/boot`, of 1 GiB or more, and one for the pool.
2. Create the pool with `encryption=on`, `keyformat=passphrase` and
   `mountpoint=none`, a root dataset with `mountpoint=legacy`, and any others with
   their mount point.
3. Mount them below `/mnt`, and run
   `guix system init -L modules zfs-root/example.scm /mnt`.
4. Unmount everything and export the pool.

## Limits

- UEFI only, and the kernel and initrd on `/boot` are not encrypted.
- `guix system roll-back`, `switch-generation` and `delete-generations` only work
  with a `guix` that has the Praxis channel. They write a new menu but copy
  nothing, so copies of deleted systems stay until the next `reconfigure`.
- No hibernation: resuming could damage the pool.
- If another computer used the pool last and did not export it, the start stops.
  Add `zfs.force` to the kernel arguments in GRUB once, after making sure that the
  other computer no longer uses it.

## Testing

`test.py` installs `example.scm` on a disk image and starts it in a virtual machine.
It checks a wrong passphrase, restarts, an interrupted update, and a pool that
another computer used. GitHub runs it for each pull request that changes these
files.
