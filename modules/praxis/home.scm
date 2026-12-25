;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; What every user gets from Guix Home, and the first
;;; ~/.config/guix/guix-home-config.scm of new users.

(define-module (praxis home)
  #:use-module (gnu home services)
  #:use-module (gnu home services desktop)      ;home-dbus-service-type
  #:use-module (gnu home services sound)        ;home-pipewire-service-type
  #:use-module (gnu services)
  #:use-module (guix gexp)
  #:export (praxis-home-services
            home-configuration-file))

;; What `startx' runs when there is no login screen.
(define (desktop-session desktop)
  (or (assoc-ref '(("glasses" . "glasses-session")
                   ("i3" . "i3") ("awesome" . "awesome") ("bspwm" . "bspwm")
                   ("openbox" . "openbox-session") ("qtile" . "qtile start")
                   ("xfce" . "startxfce4") ("mate" . "mate-session")
                   ("lxqt" . "startlxqt") ("plasma" . "startplasma-x11")
                   ("enlightenment" . "enlightenment_start"))
                 desktop)
      "alacritty"))

;; Programs are in (praxis system).  There, the NVIDIA driver replaces Mesa in
;; the whole system at once.  A home environment with its own replacement makes
;; Guix compute forever when most packages are still missing, as in a new system.
(define* (praxis-home-services #:key (desktop "none") (audio "none"))
  "Return the home services for DESKTOP and AUDIO, as in /etc/config.scm: the
sound server, and ~/.xinitrc."
  (append (if (equal? audio "pipewire")
              (list (service home-dbus-service-type)
                    (service home-pipewire-service-type))
              '())
          (list (simple-service 'xinitrc home-files-service-type
                                `((".xinitrc"
                                   ,(plain-file "xinitrc"
                                                (string-append
                                                 "exec "
                                                 (desktop-session desktop)
                                                 "\n"))))))))

(define* (home-configuration-file #:key (desktop "none") (audio "none"))
  "Return a Guix Home configuration to start from, for DESKTOP and AUDIO."
  (plain-file "guix-home-config.scm" (string-append "\
;; Your Guix Home configuration: programs, settings and services of only your
;; user.  Change it, and apply it without sudo:
;;
;;   guix home reconfigure ~/.config/guix/guix-home-config.scm
;;
;; Guix keeps a copy of the files that it replaces.  To undo a change, run
;; `guix home roll-back'.

(use-modules (gnu)
             (gnu home)
             (gnu home services)
             (gnu home services shells)
             (praxis home))

(home-environment
  ;; Search with `guix search WORDS'.  With the NVIDIA driver, add programs that
  ;; use 3D graphics to `packages' in /etc/config.scm instead.
  (packages
   (specifications->packages
    (list ;; \"htop\"
          ;; \"git\"
          )))
  (services
   (append
    (list
     ;; Bash, with the variables below.
     (service home-bash-service-type
              (home-bash-configuration
                (aliases '(;; (\"update\" . \"guix pull\")
                           ))))

     (simple-service 'variables home-environment-variables-service-type
                     '((\"EDITOR\" . \"nano\")))

     ;; Settings of programs, in ~/.config.  This links ~/.config/foot/foot.ini to
     ;; the file foot.ini next to this one, where you can edit it at any time.
     ;; With (local-file \"foot.ini\") instead, Guix keeps a read-only copy, which
     ;; `guix home roll-back' also brings back.
     ;; (simple-service 'settings home-xdg-configuration-files-service-type
     ;;                 `((\"foot/foot.ini\"
     ;;                    ,(symlink-to (string-append
     ;;                                  (getenv \"HOME\")
     ;;                                  \"/.config/guix/foot.ini\")))))
     )
    ;; The sound server, and what `startx' starts.
    (praxis-home-services #:desktop " (object->string desktop) "
                             #:audio " (object->string audio) ")
    %base-home-services)))
")))
