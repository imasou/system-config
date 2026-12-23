;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; Live installer ISO: the standard Guix installation image plus the
;;; nonguix kernel and firmware, ZFS, nonguix substitutes, and this
;;; repository in /etc/system-config.  Build from this directory with:
;;;
;;;   guix system image -t iso9660 live.scm
;;;
;;; Boot it, then run: /etc/system-config/install.sh /dev/DISK

(use-modules (gnu)
             (gnu packages file-systems)        ;zfs
             (gnu packages base)                ;coreutils
             (gnu packages cpio)
             (gnu system install)               ;installation-os
             (nongnu packages linux)            ;linux-lts, linux-firmware
             (nonguix channels))

(operating-system
  (inherit installation-os)
  (kernel linux-lts)
  (kernel-loadable-modules (list `(,zfs "module")))
  (firmware (cons linux-firmware (operating-system-firmware installation-os)))
  (packages (cons* zfs cpio (operating-system-packages installation-os)))
  (services
   (cons* (extra-special-file "/usr/bin/env"          ;for install.sh
                              (file-append coreutils "/bin/env"))
          (simple-service 'nonguix-substitutes guix-service-type
                          (guix-extension
                            (authorized-keys %nonguix-keys)
                            (substitute-urls %nonguix-substitute-urls)))
          (simple-service 'system-config etc-service-type
                          `(("system-config"
                             ,(local-file "." "system-config"
                                          #:recursive? #t
                                          #:select?
                                          (lambda (file stat)
                                            (not (string-suffix? "/.git" file)))))))
          (operating-system-user-services installation-os))))
