;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; Guix System configuration for a desktop: encrypted ext4 root, encrypted
;;; ZFS for /home and any other disks, proprietary NVIDIA driver, X11 started
;;; from a tty with `startx'.
;;;
;;; Needs the channels in channels.scm (see README.md).  Replace every
;;; REPLACE-ME value before use.

(use-modules (gnu)
             (gnu packages file-systems)        ;zfs
             (gnu services shepherd)
             (gnu services xorg)                ;startx-command-service-type
             (nongnu packages linux)            ;linux-lts, linux-firmware
             (nongnu packages nvidia)           ;nvda
             (nongnu system linux-initrd)       ;microcode-initrd
             (nonguix channels)                 ;%nonguix-keys, %nonguix-substitute-urls
             (nonguix transformations))         ;nonguix-transformation-nvidia
(use-service-modules desktop)

;; Where ZFS mounts the dataset for /home.  Created by install.sh.
(define %home-dataset "/ssd/home")

;; Import all ZFS pools, unlock them with the key in /etc/zfs, and mount their
;; datasets.  This always succeeds: a missing disk must not stop the boot.
(define zfs-service
  (simple-service
   'zfs shepherd-root-service-type
   (list
    (shepherd-service
      (documentation "Import, unlock and mount the ZFS pools.")
      (provision '(zfs))
      (requirement '(root-file-system udev))
      (modules `((guix build utils)
                 (ice-9 rdelim)
                 ,@%default-modules))
      (start
       (with-imported-modules '((guix build utils))
         #~(lambda _
             (let ((modprobe (call-with-input-file "/proc/sys/kernel/modprobe"
                               read-line))
                   (zpool #$(file-append zfs "/sbin/zpool"))
                   (zfs #$(file-append zfs "/sbin/zfs")))
               (system* modprobe "--" "zfs")
               (system* zpool "import" "-a" "-N")
               (system* zfs "load-key" "-a")
               (system* zfs "mount" "-a")
               (mkdir-p #$%home-dataset)
               #t))))
      (stop
       #~(lambda _
           (system* #$(file-append zfs "/sbin/zpool") "export" "-a")
           #f))))))

((nonguix-transformation-nvidia)
 (operating-system
   (host-name "guix-desktop")
   (timezone "Europe/Berlin")
   (locale "en_US.UTF-8")
   (keyboard-layout (keyboard-layout "us"))

   ;; LTS kernel: the ZFS module tracks LTS releases.
   (kernel linux-lts)
   (kernel-loadable-modules (list `(,zfs "module")))
   (initrd microcode-initrd)
   (firmware (list linux-firmware))

   ;; GRUB asks for the disk passphrase.  The extra initrd holds a key for the
   ;; same partition, so that Linux does not ask again.
   (bootloader (bootloader-configuration
                 (bootloader grub-efi-removable-bootloader)
                 (targets '("/efi"))
                 (keyboard-layout keyboard-layout)
                 (extra-initrd "/key-file.cpio")))
   (mapped-devices
    (list (mapped-device
            (source (uuid "REPLACE-ME-LUKS"))   ;from `cryptsetup luksUUID'
            (target "cryptroot")
            (type luks-device-mapping)
            (arguments '(#:key-file "/key-file.bin"
                         #:allow-discards? #t)))))

   (file-systems (cons* (file-system
                          (type "ext4")
                          (device "/dev/mapper/cryptroot")
                          (mount-point "/")
                          (dependencies mapped-devices))
                        (file-system
                          (type "vfat")
                          (device (uuid "REPLACE-ME-ESP" 'fat)) ;from `blkid'
                          (mount-point "/efi"))
                        (file-system
                          (type "none")
                          (device %home-dataset)
                          (mount-point "/home")
                          (flags '(bind-mount))
                          (check? #f)
                          (shepherd-requirements '(zfs)))
                        %base-file-systems))

   (users (cons (user-account
                  (name "REPLACE-ME-USER")
                  (group "users")
                  (supplementary-groups '("wheel" "netdev" "audio" "video" "input")))
                %base-user-accounts))

   (packages (cons* zfs
                    (specification->package "git")
                    (specification->package "vim")
                    %base-packages))

   (services
    (cons* zfs-service
           ;; `startx' runs ~/.xinitrc, installed by home.scm.
           (service startx-command-service-type
                    (xorg-configuration
                      (modules (cons nvda %default-xorg-modules))
                      (keyboard-layout keyboard-layout)))
           (simple-service 'nonguix-substitutes guix-service-type
                           (guix-extension
                             (authorized-keys %nonguix-keys)
                             (substitute-urls %nonguix-substitute-urls)))
           ;; No display manager: log in on a tty and run `startx'.
           (modify-services %desktop-services
             (delete gdm-service-type))))))
