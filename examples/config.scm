;; Your system.  Apply changes with:
;;
;;   sudo guix system reconfigure /etc/config.scm

(use-modules (gnu)
             (praxis system))

(praxis-system
 ;; Settings.
 '((host-name . "guix-desktop")
   (timezone . "Europe/Berlin")
   (locale . "en_US.utf8")
   (keyboard-layout "us")               ;layout, and optionally a variant
   (desktop . "glasses")                ;see %desktops in (praxis system)
   (login-screen . "lightdm")           ;or "gdm", "sddm", "tuigreet", "none"
   (kernel . "linux-lts")               ;or "linux", "linux-6.12",
                                        ;"linux-libre-lts", "linux-cachyos",
                                        ;"linux-hardened"
   (graphics . "nvidia")                ;or "nvidia-open", "mesa"
   (audio . "pipewire")                 ;or "pulseaudio", "none"
   ;; Any of bluetooth, printing, firewall, power, zram, ssh, fonts, gaming,
   ;; cleanup and snapshots.
   (features "snapshots" "cleanup" "firewall" "zram" "fonts" "gaming")
   (packages "vim" "git")               ;for all users
   (users ((name . "user")
           (comment . "")
           (admin? . #t))))
 ;; Partitions, which the installer fills in.
 '((luks . "12345678-1234-1234-1234-123456789abc") ;or #f without encryption
   (root . "12345678-1234-1234-1234-123456789abc") ;used without encryption
   (root-type . "ext4")                            ;or "btrfs"
   (esp . "ABCD-1234")
   (home-pool? . #t)                               ;is /home on the pool "ssd"?
   (storage-pool? . #t)                            ;is there a pool "storage"?
   (removable? . #t)))                             ;is this the only system?
