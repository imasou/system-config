;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; A small system with its root on ZFS.  The test starts it in a virtual machine.

(use-modules (gnu)
             (gnu bootloader grub)
             (praxis zfs-root))

(zfs-root-operating-system
 (operating-system
   (host-name "zfs-root")
   (timezone "Etc/UTC")
   (locale "en_US.utf8")
   (kernel-arguments '("console=tty0" "console=ttyS0"))
   (bootloader (bootloader-configuration
                 (bootloader grub-efi-removable-bootloader)
                 (targets '("/boot"))))
   (users (cons (user-account
                  (name "alice")
                  (group "users"))
                %base-user-accounts))
   (file-systems %base-file-systems))
 "rpool/root"
 #:boot (file-system-label "BOOT"))
