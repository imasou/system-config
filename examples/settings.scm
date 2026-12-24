;; Answers of install.sh, read by configuration.scm.  The installer writes this
;; file; to configure a machine by hand, copy it to ../settings.scm and edit it.
((host-name . "guix-desktop")
 (timezone . "Europe/Berlin")
 (locale . "en_US.utf8")
 (keyboard-layout "us")                 ;layout, and optionally a variant
 (desktop . "none")                     ;see %desktops in configuration.scm
 (login-screen . "none")                ;"gdm", "sddm", "lightdm" or "none"
 (graphics . "nvidia")                  ;"nvidia", "nvidia-open" or "mesa"
 (audio . "pipewire")                   ;"pipewire", "pulseaudio" or "none"
 ;; Any of bluetooth, printing, firewall, power, zram, ssh, fonts, gaming and
 ;; snapshots.
 (features "snapshots" "firewall" "zram" "fonts" "gaming")
 (packages "vim" "git")                 ;for all users
 (users ((name . "user")
         (comment . "")
         (admin? . #t))))
