;; Your own Guix Home configuration: programs, settings and services of only your
;; user.  Change it, and apply it without sudo:
;;
;;   guix home reconfigure ~/.config/guix/home.scm
;;
;; Until you do this for the first time, the system applies
;; /etc/system-config/home.scm at every start.  To undo a change, run
;; `guix home roll-back'.

(use-modules (gnu)
             (gnu home)
             (gnu home services)
             (gnu home services shells))

;; What every user gets: the sound server, and what `startx' starts.
(define base
  (load "/etc/system-config/home.scm"))

(home-environment
  (inherit base)
  ;; Search with `guix search WORDS'.  With the NVIDIA driver, add programs that
  ;; use 3D graphics to `packages' in /etc/system-config/settings.scm instead.
  (packages
   (specifications->packages
    (list ;; "htop"
          ;; "git"
          )))
  (services
   (append
    (list
     ;; Let Guix Home write ~/.bashrc and ~/.bash_profile.
     ;; (service home-bash-service-type
     ;;          (home-bash-configuration
     ;;            (aliases '(("ll" . "ls -l")))))

     ;; Variables of your session.
     ;; (simple-service 'variables home-environment-variables-service-type
     ;;                 '(("EDITOR" . "nano")))

     ;; Link a file that is next to this one to ~/.config/foot/foot.ini.
     ;; (simple-service 'files home-xdg-configuration-files-service-type
     ;;                 `(("foot/foot.ini" ,(local-file "foot.ini"))))
     )
    (home-environment-user-services base))))
