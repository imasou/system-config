;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; Guix System configuration for a desktop: encrypted ZFS root,
;;; proprietary NVIDIA driver, X11 started from a tty with `startx'.
;;;
;;; Needs the channels in channels.scm (see README.md).  Replace every
;;; REPLACE-ME value before use.

(use-modules (gnu)
             (gnu packages file-systems)        ;zfs
             (gnu services linux)               ;zfs-service-type (hako/guix fork)
             (gnu services xorg)                ;startx-command-service-type
             (nongnu packages linux)            ;linux-lts, linux-firmware
             (nongnu packages nvidia)           ;nvda
             (nongnu system linux-initrd)       ;microcode-initrd
             (nonguix channels)                 ;%nonguix-keys, %nonguix-substitute-urls
             (nonguix transformations)          ;nonguix-transformation-nvidia
             (rosenthal bootloader limine))     ;limine-efi-removable-bootloader
(use-service-modules desktop)

;; Pool name used by INSTALL.md.
(define %pool "rpool")

(define (zfs-file-system dataset mount-point)
  (file-system
    (type "zfs")
    (device (zfs-dataset %pool dataset))
    (mount-point mount-point)
    (check? #f)))

((nonguix-transformation-nvidia)
 (operating-system
   (host-name "guix-desktop")
   (timezone "Europe/Berlin")
   (locale "en_US.UTF-8")
   (keyboard-layout (keyboard-layout "us"))

   ;; LTS kernel: the ZFS module tracks LTS releases.  For CachyOS, use
   ;; `linux-cachyos-bore-zen4' from (rosenthal packages linux) instead
   ;; (built for Zen 4 CPUs only).
   (kernel linux-lts)
   (kernel-loadable-modules (list `(,zfs "module")))
   (initrd microcode-initrd)
   (firmware (list linux-firmware))

   ;; Limine boots unified kernel images written to the ESP, so the
   ;; encrypted pool never has to be readable by the bootloader.
   (bootloader (bootloader-configuration
                 (bootloader limine-efi-removable-bootloader)
                 (targets '("/efi"))))

   ;; All datasets use mountpoint=legacy; the initrd asks for the pool
   ;; passphrase (keylocation=prompt).
   (file-systems (cons* (file-system
                          (type "vfat")
                          (device (uuid "REPLACE-ME" 'fat)) ;ESP, from `blkid'
                          (mount-point "/efi"))
                        (zfs-file-system "root" "/")
                        (zfs-file-system "home" "/home")
                        %base-file-systems))

   (users (cons (user-account
                  (name "REPLACE-ME")
                  (group "users")
                  (supplementary-groups '("wheel" "netdev" "audio" "video" "input")))
                %base-user-accounts))

   (packages (cons* (specification->package "git")
                    (specification->package "vim")
                    %base-packages))

   (services
    (cons* (service zfs-service-type)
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
