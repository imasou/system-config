;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; Guix Home configuration of every user.  configuration.scm includes it, so it
;;; takes effect with `guix system reconfigure' and at every start.

(use-modules (gnu home)
             (gnu home services)
             (gnu home services desktop)        ;home-dbus-service-type
             (gnu home services sound)          ;home-pipewire-service-type
             (gnu packages)
             (gnu services)
             (guix gexp)
             ((guix utils) #:select (current-source-directory))
             (nonguix transformations))

(define settings
  (call-with-input-file (string-append (current-source-directory)
                                       "/settings.scm")
    read #:encoding "UTF-8"))
(define desktop (assq-ref settings 'desktop))

;; What `startx' runs when there is no login screen.
(define session
  (or (assoc-ref '(("glasses" . "glasses-session")
                   ("i3" . "i3") ("awesome" . "awesome") ("bspwm" . "bspwm")
                   ("openbox" . "openbox-session") ("qtile" . "qtile start")
                   ("xfce" . "startxfce4") ("mate" . "mate-session")
                   ("lxqt" . "startlxqt") ("plasma" . "startplasma-x11")
                   ("enlightenment" . "enlightenment_start"))
                 desktop)
      "alacritty"))

;; Grafts the NVIDIA driver into Steam, Wine, etc. in place of Mesa.
((if (member (assq-ref settings 'graphics) '("nvidia" "nvidia-open"))
     (nonguix-transformation-nvidia)
     identity)
 (home-environment
   (packages (specifications->packages
              (append '("alacritty" "dmenu" "feh")
                      (if (member "gaming" (or (assq-ref settings 'features) '()))
                          ;; steam is from nonguix.
                          '("steam" "mangohud" "gamemode" "wine64"
                            "vulkan-tools")
                          '()))))

   (services
    (append (if (equal? (assq-ref settings 'audio) "pipewire")
                (list (service home-dbus-service-type)
                      (service home-pipewire-service-type))
                '())
            (list (service home-files-service-type
                           `((".xinitrc"
                              ,(plain-file "xinitrc"
                                           (string-append "exec " session
                                                          "\n"))))))))))
