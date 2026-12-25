;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; Live installer ISO: the standard Guix installation image plus the
;;; nonguix kernel and firmware, nonguix substitutes, the Guix that builds
;;; it with its channels, and this repository in /etc/system-config.  It starts
;;; install.sh on the first console.  Build from this directory, with the
;;; channels in channels.scm, with:
;;;
;;;   guix system image -t iso9660 live.scm

(use-modules (gnu)
             (gnu packages base)                ;coreutils
             (gnu packages bash)
             (gnu packages cpio)
             (gnu packages linux)               ;kbd
             (gnu packages ncurses)             ;dialog
             (gnu packages package-management)  ;guix-for-channels
             (gnu system install)               ;installation-os
             (guix channels)
             (guix describe)                    ;current-channels
             (guix packages)
             ((guix utils) #:select (current-source-directory))
             (nongnu packages linux)            ;linux-lts, linux-firmware
             (nonguix channels)
             (srfi srfi-1))

;; The Guix of the ISO.  Having all channels, it can install the system without
;; downloading them.  The Guix running now has already authenticated them.
(define guix-with-channels
  (package
    (inherit (guix-for-channels (current-channels)))
    (arguments
     (list #:channels (remove (lambda (channel)
                                (eq? 'guix (channel-name channel)))
                              (current-channels))
           #:authenticate? #f))))

;; What the first console runs instead of a login: the installer, then a shell.
(define installer-console
  (program-file
   "installer-console"
   #~(begin
       (setenv "HOME" "/root")
       (setenv "USER" "root")
       (setenv "TERM" "linux")
       (chdir "/root")
       (execl #$(file-append bash "/bin/bash") "bash" "--login" "-c" "\
/etc/system-config/install.sh
echo
echo 'To run the installer again: /etc/system-config/install.sh'
exec bash --login"))))

(define live-services
  (modify-services (remove (lambda (service)
                             ;; Its other installer, which needs a second Guix.
                             (eq? 'installer-program-profile
                                  (service-type-name (service-kind service))))
                           (operating-system-user-services installation-os))
    ;; Guix's own installer, which knows neither ZFS nor this configuration.
    (delete kmscon-service-type)
    ;; Keeps a minimal system of its own on the ISO.
    (delete gc-root-service-type)
    (guix-service-type
     config => (guix-configuration
                 (inherit config)
                 (guix guix-with-channels)))))

(operating-system
  (inherit installation-os)
  (kernel linux-lts)
  (firmware (cons linux-firmware (operating-system-firmware installation-os)))
  (packages (cons* cpio dialog kbd
                   (operating-system-packages installation-os)))
  (services
   (cons* (service mingetty-service-type
                   (mingetty-configuration
                     (tty "tty1")
                     (auto-login "root")
                     (login-program installer-console)))
          (extra-special-file "/usr/bin/env"          ;for install.sh
                              (file-append coreutils "/bin/env"))
          (simple-service 'nonguix-substitutes guix-service-type
                          (guix-extension
                            (authorized-keys %nonguix-keys)
                            (substitute-urls %nonguix-substitute-urls)))
          (simple-service 'system-config etc-service-type
                          `(("system-config"
                             ,(local-file "." "system-config"
                                          #:recursive? #t
                                          ;; No history, and no links to
                                          ;; previous builds: with those, no
                                          ;; two builds would be the same.
                                          #:select?
                                          (lambda (file stat)
                                            (not (or (string-suffix? "/.git" file)
                                                     (eq? 'symlink
                                                          (stat:type stat)))))))
                            ;; The lists that the installer offers.
                            ("system-config-installer"
                             ,(primitive-load
                               (string-append (current-source-directory)
                                              "/installer/data.scm")))))
          live-services)))
