;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; Guix System configuration for a desktop: encrypted ext4 root, encrypted
;;; ZFS for /home and any other disks, and the desktop, graphics driver and
;;; services chosen in /etc/config.scm.  See examples/config.scm.

(define-module (praxis system)
  #:use-module (gnu)
  #:use-module (gnu home)
  #:use-module (gnu packages base)                ;coreutils
  #:use-module (gnu packages backup)              ;restic
  #:use-module (gnu packages bash)
  #:use-module (gnu packages admin)               ;tuigreet
  #:use-module (gnu packages file-systems)        ;zfs
  #:use-module (gnu packages freedesktop)         ;elogind
  #:use-module ((gnu packages linux) #:select (linux-libre-lts))
  #:use-module (gnu services cups)
  #:use-module (gnu services guix)                ;guix-home-service-type
  #:use-module (gnu services lightdm)
  #:use-module (gnu services linux)               ;zram-device-service-type
  #:use-module (gnu services networking)          ;nftables-service-type
  #:use-module (gnu services pm)                  ;power-profiles-daemon
  #:use-module (gnu services sddm)
  #:use-module (gnu services shepherd)
  #:use-module (gnu services sysctl)
  #:use-module (gnu services xorg)                ;startx-command-service-type
  #:use-module (gnu system shadow)                ;default-skeletons
  #:use-module ((imasou packages linux) #:select (linux-cachyos linux-hardened))
  #:use-module (nongnu packages linux)            ;kernels, linux-firmware
  #:use-module (nongnu packages nvidia)           ;nvda
  #:use-module (nongnu system linux-initrd)       ;microcode-initrd
  #:use-module (nonguix channels)                 ;%nonguix-keys
  #:use-module (nonguix transformations)          ;nonguix-transformation-nvidia
  #:use-module (guix build-system trivial)
  #:use-module (guix gexp)
  #:use-module ((guix licenses) #:prefix license:)
  #:use-module ((guix describe) #:select (current-profile))
  #:use-module (guix packages)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:use-module (gnu services desktop)
  #:use-module (gnu services sound)
  #:use-module (gnu services ssh)
  #:use-module (praxis channels)
  #:use-module (praxis home)
  #:export (praxis-system))

;; Keep the Guix that builds this system, with its channels, in /etc/system-guix,
;; and use it until a user runs `guix pull'.  This way a new system can be
;; reconfigured without fetching the channels, which takes long and may fail.
(define (system-guix-link profile)
  (computed-file "system-guix" #~(symlink #$profile #$output)))

(define (system-guix-services)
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

;; The session of the glasses window manager on the stream compositor, for the
;; login screens and for `startx' (see (praxis home)).
(define (glasses-session)
  (let ((glasses (specification->package "glasses"))
        (stream (specification->package "stream")))
    (package
      (inherit glasses)
      (name "glasses-session")
      (source #f)
      (build-system trivial-build-system)
      (arguments
       (list
        #:builder
        (with-imported-modules '((guix build utils))
          #~(begin
              (use-modules (guix build utils))
              (let ((program (string-append #$output "/bin/glasses-session"))
                    (sessions (string-append #$output "/share/xsessions")))
                (mkdir-p (dirname program))
                (mkdir-p sessions)
                ;; The Vulkan backend of stream does not work with the NVIDIA
                ;; driver yet.
                (call-with-output-file program
                  (lambda (port)
                    (format port "#!~a~%~a --backend=xrender &~%exec ~a~%"
                            #$(file-append bash-minimal "/bin/sh")
                            #$(file-append stream "/bin/stream")
                            #$(file-append glasses "/bin/glasses"))))
                (chmod program #o755)
                (call-with-output-file (string-append sessions
                                                      "/glasses.desktop")
                  (lambda (port)
                    (format port "[Desktop Entry]~%Type=Application~%~
Name=glasses~%Comment=Tiling window manager~%Exec=~a~%" program))))))))
      (native-inputs '())
      (inputs '())
      (synopsis "Session of glasses on the stream compositor"))))

;; Where ZFS mounts the dataset for /home.  Created by install.sh.
(define %home-dataset "/ssd/home")

;; Tell users who log in as text when a pool could not be created.
(define zfs-warning-service
  (simple-service 'zfs-warning etc-profile-d-service-type
                  (list (plain-file "zfs-warning.sh" "\
for script in /etc/zfs/create-*; do
  if [ -e \"$script\" ]; then
    echo \"Warning: the ZFS pool '${script#/etc/zfs/create-}' could not be created.\"
    echo 'The next start tries again.  Until then, its files are on the system disk.'
  fi
done >&2
"))))

;; Every hour, take a snapshot of /home and delete those older than a week.
(define snapshot-service
  (simple-service
   'zfs-snapshots shepherd-root-service-type
   (list
    (shepherd-service
      (documentation "Take hourly snapshots of /home.")
      (provision '(zfs-snapshots))
      (requirement '(zfs user-processes))
      (modules '((shepherd service timer)))
      (start
       #~(make-timer-constructor
          (calendar-event #:minutes '(0))
          (command
           '(#$(program-file
                "zfs-snapshots"
                #~(begin
                    (use-modules (ice-9 popen)
                                 (ice-9 rdelim)
                                 (srfi srfi-19))
                    (define zfs #$(file-append zfs "/sbin/zfs"))
                    (define dataset "ssd/home")
                    (define prefix (string-append dataset "@hourly-"))
                    (define (name time)
                      ;; These names sort by time.
                      (string-append prefix
                                     (date->string (time-utc->date time 0)
                                                   "~Y-~m-~d-~H~M")))
                    (define now (current-time time-utc))
                    (define oldest
                      (name (subtract-duration
                             now (make-time time-duration 0 (* 7 24 3600)))))
                    (system* zfs "snapshot" (name now))
                    (let ((port (open-pipe* OPEN_READ zfs "list" "-H" "-o" "name"
                                            "-t" "snapshot" "-d" "1" dataset)))
                      (let loop ()
                        (let ((snapshot (read-line port)))
                          (unless (eof-object? snapshot)
                            (when (and (string-prefix? prefix snapshot)
                                       (string<? snapshot oldest))
                              (system* zfs "destroy" snapshot))
                            (loop))))
                      (close-pipe port))))))))
      (stop #~(make-timer-destructor))))))

;; The command `praxis': backups, and cleaning up old versions.
(define praxis-command
  (package
    (name "praxis")
    (version "1")
    (source (local-file (search-path %load-path "praxis/praxis.sh")))
    (build-system trivial-build-system)
    (arguments
     (list
      #:builder
      (with-imported-modules '((guix build utils))
        #~(begin
            (use-modules (guix build utils))
            (let ((program (string-append #$output "/bin/praxis")))
              (mkdir-p (dirname program))
              (call-with-output-file program
                (lambda (port)
                  (format port "#!~a~%export PATH=~a:$PATH~%exec ~a ~a \"$@\"~%"
                          #$(file-append bash-minimal "/bin/sh")
                          (string-join
                           (map (lambda (directory)
                                  (string-append directory "/bin"))
                                '(#$restic #$coreutils #$findutils #$sed))
                           ":")
                          #$(file-append bash-minimal "/bin/bash")
                          #$source)))
              (chmod program #o755))))))
    (home-page "https://github.com/imasou/system-config")
    (synopsis "Look after a Praxis system")
    (description "This command backs up @file{/home} to an external disk, saves
the key of the ZFS pools, and deletes old versions of the system.")
    (license license:gpl3+)))

;; Run a subcommand of `praxis' at the times of EVENT, a gexp.
(define (praxis-timer name documentation event subcommand)
  (simple-service
   name shepherd-root-service-type
   (list
    (shepherd-service
      (documentation documentation)
      (provision (list name))
      (requirement '(user-processes))
      (modules '((shepherd service timer)))
      (start
       #~(make-timer-constructor
          #$event
          (command '(#$(file-append praxis-command "/bin/praxis") #$subcommand)
                   #:environment-variables
                   '("HOME=/root"
                     "PATH=/etc/system-guix/bin:/run/setuid-programs:\
/run/current-system/profile/bin:/run/current-system/profile/sbin"))))
      (stop #~(make-timer-destructor))))))

(define cleanup-service
  (praxis-timer 'cleanup "Delete old versions of the system every week."
                #~(calendar-event #:minutes '(45))
                "clean-if-due"))

;; This does nothing until `praxis backup-setup' has prepared a disk.
(define backup-service
  (praxis-timer 'backup "Back up /home daily, if the backup disk is there."
                #~(calendar-event #:minutes '(15))
                "backup-if-due"))

(define (praxis-system %settings %disks)
  "Return the operating system for %SETTINGS and %DISKS, two alists that the
installer writes.  See examples/config.scm."
  (define* (setting key #:optional default)
    (match (assq key %settings)
      ((_ . value) value)
      (#f default)))

  (define nvidia?
    (->bool (member (setting 'graphics) '("nvidia" "nvidia-open"))))

  (define* (disk-setting key #:optional default)
    (match (assq key %disks)
      ((_ . value) value)
      (#f default)))

  ;; UUID of the LUKS partition with the root, or #f if it is not encrypted.
  (define %luks (disk-setting 'luks))
  ;; Whether /home is on the ZFS pool "ssd", and whether there is any pool.
  (define home-pool? (disk-setting 'home-pool? #t))
  (define zfs? (or home-pool? (disk-setting 'storage-pool? #t)))

  ;; The ZFS module supports kernels up to a certain version, so check that it
  ;; still builds when updating to a newer one.
  (define libre? (string=? "linux-libre-lts" (setting 'kernel "linux-lts")))
  (define %kernel
    (match (setting 'kernel "linux-lts")
      ("linux-lts" linux-lts)
      ("linux" linux)
      ("linux-6.12" linux-6.12)
      ("linux-cachyos" linux-cachyos)
      ("linux-hardened" linux-hardened)
      ("linux-libre-lts" linux-libre-lts)))

  (define (feature? name)
    (member name (setting 'features '())))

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

  ;; The desktops that SETTINGS can name: the service of a desktop environment,
  ;; or the packages of a window manager.
  (define %desktops
    `(("none")
      ("glasses" ,(glasses-session) "glasses" "stream" "wezterm" "dmenu")
      ("gnome" ,(service gnome-desktop-service-type))
      ("plasma" ,(service plasma-desktop-service-type))
      ("xfce" ,(service xfce-desktop-service-type))
      ("mate" ,(service mate-desktop-service-type))
      ("lxqt" ,(service lxqt-desktop-service-type))
      ("enlightenment" ,(service enlightenment-desktop-service-type))
      ("sway" "sway" "foot" "fuzzel" "waybar" "xdg-desktop-portal-wlr")
      ("hyprland" "hyprland" "kitty" "fuzzel" "waybar")
      ("niri" "niri" "alacritty" "fuzzel" "waybar")
      ("river" "river" "foot" "fuzzel" "waybar" "xdg-desktop-portal-wlr")
      ("labwc" "labwc" "foot" "fuzzel" "waybar" "xdg-desktop-portal-wlr")
      ("i3" "i3-wm" "i3status" "dmenu" "alacritty")
      ("awesome" "awesome" "dmenu" "alacritty")
      ("bspwm" "bspwm" "sxhkd" "dmenu" "alacritty")
      ("openbox" "openbox" "dmenu" "alacritty")
      ("qtile" "qtile" "dmenu" "alacritty")))

  (define %desktop
    (or (assoc-ref %desktops (setting 'desktop "none"))
        (error "unknown desktop:" (setting 'desktop))))

  (define desktop-services (filter service? %desktop))
  (define desktop-packages
    (append (filter package? %desktop)
            (map specification->package (filter string? %desktop))))

  (define %xorg
    (xorg-configuration
      (keyboard-layout %keyboard-layout)))

  (define %login-screen (setting 'login-screen "none"))

  ;; `startx', for the login screens that do not start X11 themselves.
  (define startx-service
    (service startx-command-service-type
             (if nvidia?
                 (xorg-configuration
                   (inherit %xorg)
                   (modules (cons nvda %default-xorg-modules)))
                 %xorg)))

  ;; Start the X11 session given as arguments, from tuigreet.  The arguments of
  ;; `startx' are for the X server, so pass the session on in a variable.
  (define x11-session
    (program-file
     "x11-session"
     #~(begin
         (setenv "X11_SESSION" (string-join (cdr (command-line))))
         (setenv "XINITRC"
                 #$(mixed-text-file "xinitrc"
                                    "exec " (xinitrc) " $X11_SESSION\n"))
         (execl "/run/current-system/profile/bin/startx" "startx"))))

  (define tuigreet-command
    (program-file
     "tuigreet"
     #~(let ((tuigreet #$(file-append tuigreet "/bin/tuigreet"))
             (sessions "/run/current-system/profile/share/")
             (loginctl #$(file-append elogind "/bin/loginctl")))
         (execl tuigreet tuigreet
                "--time" "--asterisks" "--remember" "--remember-user-session"
                "--sessions" (string-append sessions "wayland-sessions")
                "--xsessions" (string-append sessions "xsessions")
                "--xsession-wrapper" #$x11-session
                "--power-shutdown" (string-append loginctl " poweroff")
                "--power-reboot" (string-append loginctl " reboot")
                ;; Without a desktop, log in to a shell.
                #$@(if (string=? "none" (setting 'desktop "none"))
                       '("--cmd" "bash --login")
                       '())))))

  (define tuigreet-services
    (list startx-service
          (service greetd-service-type
                   (greetd-configuration
                     (terminals
                      (list (greetd-terminal-configuration
                              (terminal-vt "7")
                              (terminal-switch #t)
                              (default-session-command tuigreet-command))))))
          ;; Where it remembers the last user and session.
          (simple-service 'tuigreet-cache activation-service-type
                          #~(let ((greeter (getpwnam "greeter"))
                                  (directory "/var/cache/tuigreet"))
                              (mkdir-p directory)
                              (chown directory (passwd:uid greeter)
                                     (passwd:gid greeter))))))

  (define login-screen-services
    (match %login-screen
      ("none" (list startx-service))
      ("tuigreet" tuigreet-services)
      ("gdm" (list (service gdm-service-type
                            (gdm-configuration (xorg-configuration %xorg)))))
      ("sddm" (list (service sddm-service-type
                             (sddm-configuration (xorg-configuration %xorg)))))
      ("lightdm" (list (service lightdm-service-type
                                (lightdm-configuration
                                  (xorg-configuration %xorg)))))))

  (define login-screen-service-type
    (match %login-screen
      ((or "none" "tuigreet") #f)
      ("gdm" gdm-service-type)
      ("sddm" sddm-service-type)
      ("lightdm" lightdm-service-type)))

  (define feature-services
    (append
     (if (feature? "bluetooth") (list (service bluetooth-service-type)) '())
     (if (feature? "printing")
         (list (service cups-service-type
                        (cups-configuration (web-interface? #t))))
         '())
     ;; The default rules refuse all incoming connections except SSH and ping.
     (if (feature? "firewall") (list (service nftables-service-type)) '())
     (if (feature? "power")
         (list (service power-profiles-daemon-service-type))
         '())
     (if (feature? "zram")
         (list (service zram-device-service-type
                        (zram-device-configuration
                          (size "8G")
                          (compression-algorithm 'zstd)
                          (priority 100))))
         '())
     ;; Steam's containers need user namespaces, which linux-hardened leaves to
     ;; root by default.
     (if (and (feature? "gaming")
              (string=? "linux-hardened" (setting 'kernel "linux-lts")))
         (list (simple-service 'user-namespaces sysctl-service-type
                               '(("kernel.unprivileged_userns_clone" . "1"))))
         '())
     (if (feature? "ssh")
         (list (service openssh-service-type
                        (openssh-configuration (permit-root-login #f))))
         '())))

  (define feature-packages
    (map specification->package
         (append
          (if (feature? "fonts")
              '("font-google-noto" "font-google-noto-emoji"
                "font-google-noto-sans-cjk" "font-liberation" "font-dejavu")
              '())
          ;; steam is from nonguix.
          (if (feature? "gaming")
              '("steam" "mangohud" "gamemode" "wine64" "vulkan-tools")
              '()))))

  ;; The Guix Home configuration for every user until they run `guix home
  ;; reconfigure'.  Applied at boot.
  (define home-services
    (let ((home (home-environment
                  (services (append (praxis-home-services
                                     #:desktop (setting 'desktop "none")
                                     #:audio (setting 'audio "none"))
                                    %base-home-services)))))
      (define (unless-own-home user)
        ;; Do not replace the home environment that USER has made.
        (file-union
         "home"
         `(("activate"
            ,(program-file
              "activate"
              #~(unless (file-exists? #$(string-append
                                         "/var/guix/profiles/per-user/" user
                                         "/guix-home"))
                  (execl #$(file-append home "/activate") "activate")))))))

      (list (service guix-home-service-type
                     (map (lambda (user)
                            (let ((name (user-account-name user)))
                              (list name (unless-own-home name))))
                          %users)))))

  ;; The first files in the home directory of a new user.
  (define %skeletons
    `((".config/guix/guix-home-config.scm"
       ,(home-configuration-file #:desktop (setting 'desktop "none")
                                 #:audio (setting 'audio "none")))
      ,@(alist-delete "guix-home-config.scm" (default-skeletons))))

  ;; Import all ZFS pools, unlock them with the key in /etc/zfs, and mount their
  ;; datasets.  At the first start, create the pools with the scripts that
  ;; install.sh left in /etc/zfs.  This always succeeds: a missing disk must not
  ;; stop the boot.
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
                 (for-each (lambda (pool)
                             (let ((script (string-append "/etc/zfs/create-"
                                                          pool)))
                               ;; Shepherd's 'system*' does not pass on 'setenv'.
                               (when (and (file-exists? script)
                                          (zero? (system*
                                                  #$(file-append coreutils "/bin/env")
                                                  (string-append
                                                   "PATH="
                                                   #$(file-append zfs "/sbin") ":"
                                                   #$(file-append coreutils "/bin"))
                                                  #$(file-append bash "/bin/bash")
                                                  script)))
                                 (delete-file script))))
                           '("ssd" "storage"))
                 (system* zpool "import" "-a" "-N")
                 (system* zfs "load-key" "-a")
                 (system* zfs "mount" "-a")
                 ;; Without its pool, /home is on the system disk.
                 #$@(if home-pool?
                        #~((mkdir-p #$%home-dataset))
                        #~())
                 #t))))
        (stop
         #~(lambda _
             (system* #$(file-append zfs "/sbin/zpool") "export" "-a")
             #f))))))

  ;; ZFS mounts the dataset elsewhere, so that /home is also there without the pool.
  (define %home-file-systems
    (if home-pool?
        (list (file-system
                (type "none")
                (device %home-dataset)
                (mount-point "/home")
                (flags '(bind-mount))
                (check? #f)
                (shepherd-requirements '(zfs))))
        '()))

  (define transform
    (if nvidia?
        (nonguix-transformation-nvidia
         #:open-source-kernel-module? (string=? "nvidia-open" (setting 'graphics))
         #:configure-xorg? login-screen-service-type)
        identity))

  (transform
   (operating-system
     (host-name (assq-ref %settings 'host-name))
     (timezone (assq-ref %settings 'timezone))
     (locale (assq-ref %settings 'locale))
     (keyboard-layout %keyboard-layout)

     (kernel %kernel)
     (kernel-loadable-modules (if zfs? (list `(,zfs "module")) '()))
     (initrd (if libre? base-initrd microcode-initrd))
     (firmware (if libre? %base-firmware (list linux-firmware)))

     ;; GRUB asks for the disk passphrase.  The extra initrd holds a key for the
     ;; same partition, so that Linux does not ask again.  The "removable" GRUB
     ;; starts on any machine, but takes the place of other systems' fallback.
     (bootloader (bootloader-configuration
                   (bootloader (if (disk-setting 'removable? #t)
                                   grub-efi-removable-bootloader
                                   grub-efi-bootloader))
                   (targets '("/efi"))
                   (keyboard-layout keyboard-layout)
                   (extra-initrd (and %luks "/key-file.cpio"))))
     (mapped-devices
      (if %luks
          (list (mapped-device
                  (source (uuid %luks))
                  (target "cryptroot")
                  (type luks-device-mapping)
                  (arguments '(#:key-file "/key-file.bin"
                               #:allow-discards? #t))))
          '()))

     (file-systems
      (append
       (list (file-system
               (type (disk-setting 'root-type "ext4"))
               (device (if %luks
                           "/dev/mapper/cryptroot"
                           (uuid (disk-setting 'root))))
               (mount-point "/")
               (options (and (equal? "btrfs" (disk-setting 'root-type))
                             "compress=zstd"))
               (dependencies mapped-devices))
             (file-system
               (type "vfat")
               (device (uuid (disk-setting 'esp) 'fat))
               (mount-point "/efi")
               ;; Guix does not wait for a file system with Shepherd requirements
               ;; before it creates the home directories, but for this one.
               (dependencies %home-file-systems)))
       %home-file-systems
       %base-file-systems))

     (users (append %users %base-user-accounts))
     (skeletons %skeletons)

     (packages (delete-duplicates
                (append (if zfs? (list zfs) '())
                        (list praxis-command)
                        desktop-packages
                        feature-packages
                        (map specification->package
                             (append '("alacritty" "dmenu" "feh")
                                     (setting 'packages '())))
                        %base-packages)
                eq?))

     (services
      (append (if zfs? (list zfs-service zfs-warning-service) '())
              (list backup-service)
              (if (feature? "cleanup") (list cleanup-service) '())
              (if (and home-pool? (feature? "snapshots"))
                  (list snapshot-service)
                  '())
              (list (simple-service 'channels guix-service-type
                                    (guix-extension
                                      (authorized-keys %nonguix-keys)
                                      (substitute-urls %nonguix-substitute-urls)
                                      ;; For `guix pull'.
                                      (channels (list %praxis-channel)))))
              (system-guix-services)
              home-services
              desktop-services
              login-screen-services
              feature-services
              (remove (lambda (service)
                        (or (eq? (service-kind service) gdm-service-type)
                            (and (not (string=? (setting 'audio) "pulseaudio"))
                                 (eq? (service-kind service)
                                      pulseaudio-service-type))))
                      %desktop-services))))))
