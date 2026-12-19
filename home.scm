;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; Guix Home configuration for the desktop user.

(use-modules (gnu home)
             (gnu home services)
             (gnu home services desktop)        ;home-dbus-service-type
             (gnu home services sound)          ;home-pipewire-service-type
             (gnu packages)
             (gnu services)
             (guix gexp)
             (nonguix transformations))

;; Grafts the NVIDIA driver into Steam, Wine, etc. in place of Mesa.
((nonguix-transformation-nvidia)
 (home-environment
   (packages (specifications->packages
              '("alacritty" "dmenu" "feh"
                ;; Gaming: steam is from nonguix.
                "steam" "mangohud" "gamemode" "wine64" "vulkan-tools")))

   (services
    (list (service home-dbus-service-type)
          (service home-pipewire-service-type)
          (service home-files-service-type
                   ;; What `startx' runs.  Replace alacritty with your
                   ;; window manager, and add it to `packages' above.
                   `((".xinitrc"
                      ,(plain-file "xinitrc" "exec alacritty\n"))))))))
