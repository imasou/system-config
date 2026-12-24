;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; Guix System configuration for a desktop: encrypted ext4 root, encrypted
;;; ZFS for /home and any other disks, proprietary NVIDIA driver, X11 started
;;; from a tty with `startx'.
;;;
;;; Needs the channels in channels.scm (see README.md), and two files that the
;;; installer writes: settings.scm and disks.scm.  There are examples of both in
;;; examples/.

(use-modules (gnu)
             (gnu packages file-systems)        ;zfs
             (gnu services shepherd)
             (gnu services xorg)                ;startx-command-service-type
             (nongnu packages linux)            ;linux-lts, linux-firmware
             (nongnu packages nvidia)           ;nvda
             (nongnu system linux-initrd)       ;microcode-initrd
             (nonguix channels)                 ;%nonguix-keys, %nonguix-substitute-urls
             (nonguix transformations)          ;nonguix-transformation-nvidia
             ((guix describe) #:select (current-profile))
             ((guix utils) #:select (current-source-directory)))
(use-service-modules desktop)

(define (read-file name)
  "Return the alist in the file NAME of this directory."
  (call-with-input-file (string-append (current-source-directory) "/" name)
    read #:encoding "UTF-8"))

(define %settings (read-file "settings.scm"))
(define %disks (read-file "disks.scm"))

(define %keyboard-layout
  (apply keyboard-layout (assq-ref %settings 'keyboard-layout)))

(define %users
  (map (lambda (user)
         (user-account
           (name (assq-ref user 'name))
           (comment (or (assq-ref user 'comment) ""))
           (group "users")
           (supplementary-groups
            `(,@(if (assq-ref user 'admin?) '("wheel") '())
              "netdev" "audio" "video" "input"))))
       (assq-ref %settings 'users)))

;; Keep the Guix that builds this system, with its channels, in /etc/system-guix,
;; and use it until a user runs `guix pull'.  This way a new system can be
;; reconfigured without fetching the channels, which takes long and may fail.
(define (system-guix-link profile)
  (computed-file "system-guix" #~(symlink #$profile #$output)))

(define system-guix-services
  (let ((profile (and=> (current-profile) canonicalize-path)))
    (if profile
        (list (simple-service 'system-guix etc-service-type
                              `(("system-guix" ,(system-guix-link profile))))
              (simple-service 'system-guix-path etc-profile-d-service-type
                              (list (plain-file "system-guix.sh" "\
if [ ! -e \"$HOME/.config/guix/current\" ]; then
  export PATH=\"/etc/system-guix/bin:$PATH\"
fi
"))))
        '())))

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
   (host-name (assq-ref %settings 'host-name))
   (timezone (assq-ref %settings 'timezone))
   (locale (assq-ref %settings 'locale))
   (keyboard-layout %keyboard-layout)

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
            (source (uuid (assq-ref %disks 'luks)))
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
                          (device (uuid (assq-ref %disks 'esp) 'fat))
                          (mount-point "/efi"))
                        (file-system
                          (type "none")
                          (device %home-dataset)
                          (mount-point "/home")
                          (flags '(bind-mount))
                          (check? #f)
                          (shepherd-requirements '(zfs)))
                        %base-file-systems))

   (users (append %users %base-user-accounts))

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
           (append system-guix-services
                   (modify-services %desktop-services
                     (delete gdm-service-type)))))))
