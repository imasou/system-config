;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; Live installer ISO: the standard Guix installation image plus the
;;; nonguix kernel and firmware, nonguix substitutes, the Guix that builds
;;; it with its channels and this one, and this repository in /etc/praxis.  It
;;; starts install.sh on the first console.  Build from this directory, with the
;;; channels in channels.scm, with:
;;;
;;;   guix system image -t iso9660 -L modules live.scm
;;;
;;; New systems use the channel as of the last commit, so commit changes first.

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
             (guix git)                         ;url-cache-directory
             (guix packages)
             ((guix build utils) #:select (mkdir-p))
             ((guix utils) #:select (current-source-directory))
             (praxis channels)
             (nongnu packages linux)            ;linux-lts, linux-firmware
             (nonguix channels)
             (srfi srfi-1))

;; This repository as a channel, at its last commit.  Put that into Guix's cache,
;; as it may not be on the server yet.
(define this-channel
  (let ((directory (url-cache-directory (channel-url %praxis-channel)))
        (repository (current-source-directory)))
    (define (git . arguments)
      (unless (zero? (apply system* "git" "-C" directory arguments))
        (error "git failed:" arguments)))

    (mkdir-p directory)
    (git "init" "--quiet")
    (git "fetch" "--quiet" "--depth=1" (string-append "file://" repository) "HEAD")
    (git "checkout" "--quiet" "--force" "--detach" "FETCH_HEAD")
    (channel
      (inherit %praxis-channel)
      (commit (channel-commit (repository->guix-channel directory))))))

;; The Guix of the ISO.  Having all channels, it can install the system without
;; downloading them.  The Guix running now has already authenticated the others.
(define guix-with-channels
  (package
    (inherit (guix-for-channels (current-channels)))
    (arguments
     (list #:channels (cons this-channel
                            (remove (lambda (channel)
                                      (memq (channel-name channel)
                                            '(guix praxis)))
                                    (current-channels)))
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
/etc/praxis/install.sh
echo
echo 'To run the installer again: /etc/praxis/install.sh'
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
          (simple-service 'praxis etc-service-type
                          `(("praxis"
                             ,(local-file "." "praxis"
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
                            ("praxis-installer"
                             ,(primitive-load
                               (string-append (current-source-directory)
                                              "/installer/data.scm")))))
          live-services)))
