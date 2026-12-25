;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; The questions of install.sh.  Asks them in a menu, or reads the answers from
;;; files, and writes the results for install.sh to a directory.  It changes no
;;; disk.  Usage:
;;;
;;;   guix repl -- installer/menu.scm OUTPUT-DIRECTORY [OPTION...]
;;;
;;;   --answers=FILE       start from the answers in FILE
;;;   --credentials=FILE   start from the passwords in FILE
;;;   --unattended         ask nothing; fail if an answer is missing
;;;
;;; OUTPUT-DIRECTORY receives settings.scm, plan.sh, passphrase, shadow and, if
;;; Wi-Fi is used, wifi.nmconnection.  Exits with 0 to install, 1 to quit, and 2
;;; on an error.

(use-modules (ice-9 binary-ports)
             (gnu packages)                     ;fold-packages
             (guix packages)
             ((guix utils) #:select (package-name->name+version))
             (ice-9 format)
             (ice-9 ftw)                        ;scandir
             (ice-9 getopt-long)
             (ice-9 match)
             (ice-9 popen)
             (ice-9 pretty-print)
             (ice-9 rdelim)
             (ice-9 regex)
             (ice-9 textual-ports)
             (json)
             (rnrs bytevectors)
             (srfi srfi-1)
             (srfi srfi-11)
             (srfi srfi-26))

;; Lists of time zones and so on, built by data.scm.
(define data-directory
  (or (getenv "INSTALLER_DATA") "/etc/praxis-installer"))

(define minimum-root-size 40)           ;GiB
(define minimum-home-size 10)           ;GiB, on the system disk

;; The offline ISO has this file.
(define offline? (file-exists? "/etc/praxis-offline"))

(define answers
  `((host-name . "guix-desktop")
    (timezone . "UTC")
    (locale . "en_US.utf8")
    (keyboard-layout "us")              ;layout, and optionally a variant
    (desktop . "glasses")               ;these are explained in (praxis system)
    (login-screen . "lightdm")
    (kernel . "linux-lts")
    (graphics . #f)                     ;#f: choose by the hardware
    (audio . "pipewire")
    (features "firewall" "zram" "fonts" "cleanup"
              ,@(if offline? '() '("gaming")))
    (packages)
    (users)                             ;alists: name, comment, admin?
    (system-disk . #f)                  ;disk to erase, or #f with partitions
    (root-size . 150)                   ;GiB, on the system disk
    ;; Existing partitions to use instead: alist of esp, root and home (or #f).
    (partitions . #f)
    (root-type . "ext4")                ;or "btrfs"
    (home . "zfs")                      ;own ZFS pool, or "root": with the system
    (encryption . "standard")           ;or "strong" or "none"
    (storage-disks)
    (storage-layout . #f)))             ;"mirror", "raidz1", "raidz2" or "none"

(define credentials
  '((disk-passphrase . #f)
    (root-password . #f)                ;hash, like the passwords of the users
    (user-passwords)                    ;alist: name -> hash
    (wifi . #f)))                       ;(network-name . password)

(define (update alist key value)
  "Return ALIST with VALUE for KEY, in its original place."
  (map (match-lambda
         ((k . v) (cons k (if (equal? k key) value v))))
       alist))

(define (answer key) (assq-ref answers key))
(define (encrypted?) (not (equal? "none" (answer 'encryption))))
(define (credential key) (assq-ref credentials key))
(define (answer! key value) (set! answers (update answers key value)))
(define (credential! key value)
  (set! credentials (update credentials key value)))


;;;
;;; Choices, as alists: value -> description.  (praxis system) implements
;;; them.
;;;

(define %desktops
  '(("glasses" . "tiling window manager with the stream compositor, X11")
    ("none" . "no desktop, only a terminal")
    ("gnome" . "GNOME, a complete desktop")
    ("plasma" . "KDE Plasma, a complete desktop")
    ("xfce" . "Xfce, a light desktop")
    ("mate" . "MATE, a traditional desktop")
    ("lxqt" . "LXQt, a light desktop")
    ("enlightenment" . "Enlightenment, a light desktop")
    ("hyprland" . "tiling window manager, Wayland")
    ("niri" . "scrolling window manager, Wayland")
    ("river" . "tiling window manager, Wayland")
    ("sway" . "tiling window manager, Wayland; not for NVIDIA")
    ("labwc" . "stacking window manager, Wayland")
    ("i3" . "tiling window manager, X11")
    ("awesome" . "tiling window manager, X11")
    ("bspwm" . "tiling window manager, X11")
    ("qtile" . "tiling window manager, X11")
    ("openbox" . "stacking window manager, X11")))

(define %root-types
  '(("ext4" . "simple and well tested")
    ("btrfs" . "compresses files")))

(define %homes
  '(("zfs" . "own ZFS pool: compression, checksums and snapshots")
    ("root" . "in the system partition, without ZFS")))

(define %login-screens
  '(("none" . "log in as text, then start the desktop by hand")
    ("gdm" . "from GNOME")
    ("sddm" . "from KDE Plasma")
    ("lightdm" . "light, for any desktop")
    ("tuigreet" . "greetd, in text mode, for any desktop")))

;; ZFS and the NVIDIA driver must support them: see problems.
;; There are no prebuilt packages of %compiled-kernels, so the offline ISO lacks
;; them.
(define %compiled-kernels
  '(("linux-cachyos" . "tuned for speed; compiled here, takes hours")
    ("linux-hardened" . "harder to attack; compiled here, takes hours")))

(define %kernels
  `(("linux-lts" . "long-term support, recommended")
    ("linux" . "newest, for new hardware")
    ("linux-6.12" . "older long-term support")
    ("linux-libre-lts" . "only free software; no NVIDIA driver, less Wi-Fi")
    ,@(if offline? '() %compiled-kernels)))

(define %encryptions
  '(("standard" . "AES-256; the passphrase also opens the ZFS pools")
    ("strong" . "AES-256, and much harder to guess; slower start")
    ("none" . "anyone with the disks can read your files")))

(define %graphics
  '(("nvidia" . "NVIDIA, proprietary driver")
    ("nvidia-open" . "NVIDIA, open kernel module; RTX 50 series needs it")
    ("mesa" . "AMD, Intel, virtual machines, or NVIDIA with nouveau")))

(define %audio
  '(("pipewire" . "recommended")
    ("pulseaudio" . "the older sound server")
    ("none" . "no sound server")))

(define %features
  `(;; Steam may not be shared, so the offline ISO lacks it.
    ,@(if offline?
          '()
          '(("gaming" . "Steam, Wine, MangoHud and GameMode")))
    ("fonts" . "fonts for most languages, and emoji")
    ("firewall" . "refuse incoming connections, except SSH")
    ("zram" . "compressed swap in memory")
    ("bluetooth" . "Bluetooth devices")
    ("printing" . "printers")
    ("power" . "power profiles, mostly for laptops")
    ("ssh" . "remote login with SSH")
    ("cleanup" . "delete versions of the system older than a month")
    ("snapshots" . "hourly copies of /home for a week; needs ZFS for /home")))

(define (known-package? name)
  (call-with-values (lambda () (package-name->name+version name))
    (lambda (name version)
      (pair? (find-packages-by-name name version)))))


;;;
;;; Checks, shared by the menu and the files.
;;;

(define (matches? pattern value)
  ;; In some languages, ranges such as [a-z] contain accented letters.
  (and (string? value)
       (string-every char-set:ascii value)
       (regexp-match? (string-match pattern value))))

(define (valid-host-name? name)
  (matches? "^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$" name))

(define reserved-names
  '("root" "nobody" "daemon" "users" "wheel" "sshd" "messagebus" "polkitd"
    "colord" "geoclue" "avahi" "pulse" "ntpd" "nscd" "tty" "video" "audio"
    "input" "disk" "kvm" "lp" "netdev"))

(define (valid-user-name? name)
  (and (matches? "^[a-z_][a-z0-9_-]{0,30}$" name)
       (not (member name reserved-names))
       (not (string-prefix? "guix" name))))

(define (valid-comment? comment)
  ;; The fields of /etc/passwd are separated by colons.
  (and (string? comment)
       (not (string-index comment (char-set-adjoin char-set:iso-control #\:)))))

(define (valid-passphrase? passphrase)
  ;; GRUB reads the passphrase with the US layout.
  (and (string? passphrase)
       (>= (string-length passphrase) 8)
       (string-every (ucs-range->char-set 32 127) passphrase)))

(define (valid-hash? hash)
  (matches? "^\\$[A-Za-z0-9./$]+$" hash))

(define (user-name user) (assq-ref user 'name))
(define (user-admin? user) (assq-ref user 'admin?))
(define (user-password user)
  (assoc-ref (credential 'user-passwords) (user-name user)))

(define (storage-layouts count)
  "Return the ways to combine COUNT storage disks, the best default first."
  (define (when-at-least minimum layout)
    (if (>= count minimum) (list layout) '()))
  (if (< count 2)
      '()
      (append (when-at-least 3 '("raidz1" . "one disk may fail"))
              '(("mirror" . "every disk holds a copy of everything"))
              (when-at-least 4 '("raidz2" . "two disks may fail"))
              '(("none" . "all the space, but one failed disk loses ALL files")))))

(define (problems)
  "Return the reasons, as strings, why the installation cannot start."
  (define disks (list-disks))
  (define (known-disk? path)
    (and=> (find-disk disks path) disk-path))
  (define partitions (answer 'partitions))
  (define system
    (if partitions
        (and=> (disk-of-partition disks (assq-ref partitions 'root)) disk-path)
        (answer 'system-disk)))
  (define storage (answer 'storage-disks))
  (define users (answer 'users))

  (define-syntax-rule (check (condition message) ...)
    (append (if condition '() (list message)) ...))

  (append
   (check
    ((known-disk? system)
     (if system
         (format #f "The system disk ~a is missing or in use." system)
         "Choose the disk to install on."))
    ((every known-disk? storage)
     "A storage disk is missing or in use.")
    ((let ((paths (filter-map known-disk? (cons system storage))))
       (= (length paths) (length (delete-duplicates paths))))
     "A disk is chosen twice.")
    ((or (< (length storage) 2)
         (assoc (answer 'storage-layout) (storage-layouts (length storage))))
     "Choose how to combine the storage disks.")
    ((integer? (answer 'root-size))
     "The size of the system partition is not a whole number.")
    ((assoc (answer 'root-type) %root-types)
     "The file system of the system is not known.")
    ((assoc (answer 'home) %homes) "The place for /home is not known.")
    ((assoc (answer 'encryption) %encryptions)
     "The kind of encryption is not known.")
    ((or (not (encrypted?))
         (valid-passphrase? (credential 'disk-passphrase)))
     "Set the disk passphrase.")
    ((valid-host-name? (answer 'host-name)) "The host name is not valid.")
    ((member (answer 'timezone) (timezones)) "The time zone is not known.")
    ((member (answer 'locale) (locales)) "The language is not known.")
    ((valid-keyboard-layout? (answer 'keyboard-layout))
     "The keyboard layout is not known.")
    ((assoc (answer 'desktop) %desktops) "The desktop is not known.")
    ((assoc (answer 'login-screen) %login-screens)
     "The login screen is not known.")
    ((assoc (answer 'graphics) %graphics) "Choose a graphics driver.")
    ((assoc (answer 'kernel) %kernels) "The kernel is not known.")
    ((not (and (equal? "linux-libre-lts" (answer 'kernel))
               (member (answer 'graphics) '("nvidia" "nvidia-open"))))
     "The NVIDIA driver does not work with linux-libre-lts: choose another \
kernel, or mesa.")
    ((assoc (answer 'audio) %audio) "The sound server is not known.")
    ((every (cut assoc <> %features) (answer 'features))
     "A feature is not known.")
    ((every known-package? (answer 'packages))
     "An extra package is not known.")
    ((every (lambda (user)
              (and (valid-user-name? (user-name user))
                   (valid-comment? (assq-ref user 'comment))))
            users)
     "A user name is not valid.")
    ((let ((names (map user-name users)))
       (= (length names) (length (delete-duplicates names))))
     "Two users have the same name.")
    ((every (compose valid-hash? user-password) users)
     "A user has no password.")
    ((or (valid-hash? (credential 'root-password))
         (any user-admin? users))
     "Add a user who is an administrator, or set a root password."))
   (if partitions (partition-problems disks partitions) '())
   (let ((disk (find-disk disks system))
         (size (answer 'root-size)))
     (cond ((or partitions (not disk)) '())
           ;; The system partition fills the disk.
           ((string=? (answer 'home) "root")
            (if (< (disk-gib disk) (+ minimum-root-size 1))
                (list (format #f "The system disk needs at least ~a GiB."
                              (+ minimum-root-size 1)))
                '()))
           ((not (and (integer? size) (>= size minimum-root-size)))
            (list (format #f "The system partition needs at least ~a GiB."
                          minimum-root-size)))
           ((> (+ size 1 minimum-home-size) (disk-gib disk))
            (list (format #f "The system partition leaves less than ~a GiB ~
for /home." minimum-home-size)))
           (else '())))))


(define (partition-problems disks partitions)
  "Return the problems with the chosen PARTITIONS."
  (define (find-partition key)
    (let ((path (assq-ref partitions key)))
      (and=> (disk-of-partition disks path)
             (lambda (disk)
               (find (lambda (partition) (equal? path (disk-path partition)))
                     (children disk))))))
  (let ((esp (find-partition 'esp)) (root (find-partition 'root))
        (home (find-partition 'home)))
    (cond
     ((not (and esp root (or home (string=? (answer 'home) "root"))))
      (list "A chosen partition is missing or in use."))
     ((not (= (length (delete-duplicates (filter identity
                                                 (list esp root home))))
              (length (filter identity (list esp root home)))))
      (list "A partition is chosen twice."))
     ((not (esp? esp)) (list "The boot partition is not an EFI partition."))
     ((< (disk-gib root) minimum-root-size)
      (list (format #f "The system partition needs at least ~a GiB."
                    minimum-root-size)))
     ((not (string=? "gpt" (field root "pttype")))
      (list "The disk with the system partition needs a GPT partition table."))
     ;; Storage disks are erased completely.
     ((any (lambda (partition)
             (member (disk-path (disk-of-partition disks (disk-path partition)))
                     (filter-map (lambda (path)
                                   (and=> (find-disk disks path) disk-path))
                                 (answer 'storage-disks))))
           (filter identity (list esp root home)))
      (list "A storage disk holds one of the chosen partitions."))
     (else '()))))


;;;
;;; What the machine and the lists offer.
;;;

(define (command-output program . arguments)
  "Return the output of a command, and whether it succeeded."
  (let* ((port (apply open-pipe* OPEN_READ program arguments))
         (output (get-string-all port)))
    (values output (eqv? 0 (status:exit-val (close-pipe port))))))

(define (disk-path disk) (assoc-ref disk "path"))
(define (disk-gib disk) (quotient (assoc-ref disk "size") (expt 1024 3)))
(define (field object key)
  "Return the string KEY of a JSON object, or the empty string."
  (match (assoc-ref object key)
    ((? string? value) (string-trim-both value))
    (_ "")))
(define (children disk)
  (match (assoc-ref disk "children")
    ((? vector? children) (vector->list children))
    (_ '())))

(define (list-disks)
  "Return the disks that can be installed on, without the live medium and other
disks in use."
  (define (in-use? device)
    (or (string=? (field device "fstype") "iso9660")
        (match (assoc-ref device "mountpoints")
          ((? vector? points) (any string? (vector->list points)))
          (_ #f))
        (any in-use? (children device))))
  ;; Without NAME, lsblk does not list the partitions below their disk.
  (define output
    (command-output "lsblk" "--json" "--bytes" "--output"
                    "NAME,PATH,SIZE,MODEL,TYPE,RO,FSTYPE,LABEL,\
PARTTYPE,PTTYPE,MOUNTPOINTS"))
  (filter (lambda (disk)
            (and (string=? (field disk "type") "disk")
                 (not (eq? #t (assoc-ref disk "ro")))
                 (not (string-prefix? "/dev/zram" (disk-path disk)))
                 (>= (disk-gib disk) 1)
                 (not (in-use? disk))))
          (vector->list (assoc-ref (json-string->scm output) "blockdevices"))))

(define (find-disk disks path)
  "Return the disk at PATH, which can be a link such as /dev/disk/by-id/..."
  (and (string? path)
       (let ((path (or (false-if-exception (canonicalize-path path)) path)))
         (find (lambda (disk) (string=? (disk-path disk) path)) disks))))

(define (disk-of-partition disks path)
  "Return the disk among DISKS that has the partition PATH."
  (find (lambda (disk)
          (any (lambda (partition) (equal? path (disk-path partition)))
               (children disk)))
        disks))

(define (esp? partition)
  (string-ci=? (field partition "parttype")
               "c12a7328-f81f-11d2-ba4b-00a0c93ec93b"))

(define (disk-description disk)
  (define contents
    (remove string-null?
            (map (lambda (device)
                   (string-trim-both
                    (string-append (field device "label") " "
                                   (field device "fstype"))))
                 (cons disk (children disk)))))
  (format #f "~a GiB  ~a~a" (disk-gib disk) (field disk "model")
          (if (null? contents)
              "  (empty)"
              (string-append "  (has: " (string-join contents ", ") ")"))))

(define (data-file name) (string-append data-directory "/" name))

(define (file-lines file)
  (string-split (string-trim-right (call-with-input-file file get-string-all))
                #\newline))

(define-syntax-rule (define-once (name) body ...)
  "Define a procedure that computes its result on the first call only."
  (define name
    (let ((result (delay (begin body ...))))
      (lambda () (force result)))))

(define-once (timezones)
  (cons "UTC"
        (sort (filter-map (lambda (line)
                            (match (string-split line #\tab)
                              ((_ _ zone . _)
                               (and (not (string-prefix? "#" line)) zone))
                              (_ #f)))
                          (file-lines (data-file "zone.tab")))
              string<?)))

(define-once (locales)
  "Return the UTF-8 locales, with the encoding spelled as Guix does."
  (sort (filter-map (match-lambda
                      ((name . "UTF-8")
                       (and (string-suffix? ".UTF-8" name)
                            (string-append (string-drop-right name 6) ".utf8")))
                      (_ #f))
                    (call-with-input-file (data-file "locales.scm") read))
        string<?))

(define-once (keyboard-layouts)
  "Return two alists: layout -> description, and (layout variant) ->
description."
  (let loop ((lines (file-lines (data-file "xkb/rules/base.lst")))
             (section #f) (layouts '()) (variants '()))
    (match lines
      (() (cons (reverse layouts) (reverse variants)))
      ((line . rest)
       (cond ((string-match "^! ([a-z]+)" line)
              => (lambda (m)
                   (loop rest (match:substring m 1) layouts variants)))
             ((and (equal? section "layout")
                   (string-match "^ +([^ ]+) +(.*)$" line))
              => (lambda (m)
                   (loop rest section
                         (alist-cons (match:substring m 1)
                                     (match:substring m 2) layouts)
                         variants)))
             ((and (equal? section "variant")
                   (string-match "^ +([^ ]+) +([^ :]+): (.*)$" line))
              => (lambda (m)
                   (loop rest section layouts
                         (alist-cons (list (match:substring m 2)
                                           (match:substring m 1))
                                     (match:substring m 3) variants))))
             (else (loop rest section layouts variants)))))))

(define (valid-keyboard-layout? layout)
  (match layout
    ((name) (assoc name (car (keyboard-layouts))))
    ((name variant) (assoc layout (cdr (keyboard-layouts))))
    (_ #f)))

(define (use-keyboard-layout layout)
  "Use LAYOUT, a list, on this console.  Does nothing if that is impossible."
  (match layout
    ((name . variant)
     (let-values (((keymap success?)
                   (command-output (data-file "ckbcomp")
                                   (string-append "-I" (data-file "xkb"))
                                   "-rules" "base" name
                                   (match variant ((v) v) (() "")))))
       (when success?
         (let ((port (open-pipe "loadkeys --quiet >/dev/null 2>&1" OPEN_WRITE)))
           (false-if-exception (display keymap port))
           (close-pipe port)))))))

(define (hash-password password)
  "Return a hash of PASSWORD for /etc/shadow, with a random salt."
  (define alphabet
    "./0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
  (define salt
    (map (lambda (byte) (string-ref alphabet (logand byte 63)))
         (bytevector->u8-list
          (call-with-input-file "/dev/urandom"
            (cut get-bytevector-n <> 16)
            #:binary #t))))
  (crypt password (string-append "$6$" (list->string salt))))


;;;
;;; Dialogs.  Each returns #f if the user goes back.
;;;

(define (dialog title . arguments)
  "Run `dialog' with ARGUMENTS and return what it prints, or #f."
  (let-values (((output success?)
                (apply command-output "dialog" "--stdout" "--no-collapse"
                       "--backtitle" "Praxis installer"
                       "--title" title arguments)))
    (and success? output)))

(define* (choose title text items #:key default (cancel "Back") (ok "Select"))
  "Let the user choose one of ITEMS, a list of (value . description)."
  (apply dialog title "--cancel-label" cancel "--ok-label" ok
         "--default-item" (or default "")
         "--menu" text "0" "0" "0"
         (append-map (match-lambda ((value . text) (list value text)))
                     items)))

(define (choose-several title text items chosen)
  "Let the user choose any of ITEMS, a list of (value . description)."
  (and=> (apply dialog title "--separate-output" "--checklist" text "0" "0" "0"
                (append-map
                 (match-lambda
                   ((value . text)
                    (list value text (if (member value chosen) "on" "off"))))
                 items))
         (lambda (output)
           (string-tokenize output (char-set-complement
                                    (char-set #\newline))))))

(define box-width 70)

(define (box-height text)
  "Return the height of a box with TEXT and one input field or button.  When
`dialog' chooses the height itself, long texts overlap the field."
  (define (lines paragraph)
    ;; Allow for the frame, and for words that move to the next line.
    (max 1 (ceiling-quotient (string-length paragraph) (- box-width 12))))
  (+ 7 (apply + (map lines (string-split text #\newline)))))

(define (box title kind text . arguments)
  (apply dialog title "--insecure" kind text
         (number->string (box-height text)) (number->string box-width)
         arguments))

(define (ask title text default)
  (box title "--inputbox" text default))

(define (ask-hidden title text)
  (box title "--passwordbox" text))

(define (ask-until title text default valid? complaint)
  "Ask for a string until VALID? accepts it."
  (let loop ((default default))
    (match (ask title text default)
      (#f #f)
      ((? valid? value) value)
      (value (message title complaint)
             (loop value)))))

(define (confirm title text)
  (->bool (dialog title "--defaultno" "--yesno" text
                  (number->string (box-height text))
                  (number->string box-width))))

(define (message title text)
  (box title "--msgbox" text))

(define* (ask-password title text #:key (valid? (negate string-null?))
                       (complaint "The password is empty."))
  "Ask for a password twice, until both are the same and VALID? accepts it."
  (let loop ()
    (match (ask-hidden title text)
      (#f #f)
      ((? valid? password)
       (match (ask-hidden title "Enter it again to confirm:")
         (#f #f)
         ((? (cut string=? password <>)) password)
         (_ (message title "The two entries differ.  Try again.")
            (loop))))
      (_ (message title complaint)
         (loop)))))


;;;
;;; Menu entries.
;;;

(define (online?)
  (zero? (system* "sh" "-c"
                  "timeout 5 getent hosts bordeaux.guix.gnu.org >/dev/null 2>&1")))

(define (parse-wifi-services output)
  "Return the networks in the OUTPUT of `connmanctl services', as a list
of (name hexadecimal-name security)."
  (filter-map
   (lambda (line)
     (and=> (string-match
             "^.{4}(.*[^ ]) +wifi_[0-9a-f]+_([0-9a-f]+)_[a-z]+_([a-z0-9]+)$"
             line)
            (lambda (m)
              (list (match:substring m 1) (match:substring m 2)
                    (match:substring m 3)))))
   (string-split output #\newline)))

(define (string->hex string)
  (string-concatenate
   (map (lambda (byte) (string-pad (number->string byte 16) 2 #\0))
        (bytevector->u8-list (string->utf8 string)))))

(define (keyfile-escape value)
  "Escape VALUE for a GLib key file, as ConnMan and NetworkManager use."
  (string-concatenate
   (map (match-lambda
          (#\\ "\\\\")
          (#\space "\\s")
          (#\tab "\\t")
          (character (string character)))
        (string->list value))))

(define (connman-configuration name password)
  (string-append "[service_installer]\nType = wifi\nSSID = "
                 (string->hex name) "\n"
                 (if (string-null? password)
                     "Security = none\n"
                     (string-append "Passphrase = " (keyfile-escape password)
                                    "\n"))))

(define (network-manager-configuration name password)
  (string-append "[connection]\nid=" (keyfile-escape name)
                 "\ntype=wifi\n\n[wifi]\nmode=infrastructure\nssid="
                 ;; A list of bytes, which allows any name.
                 (string-concatenate
                  (map (lambda (byte) (format #f "~a;" byte))
                       (bytevector->u8-list (string->utf8 name))))
                 "\n"
                 (if (string-null? password)
                     ""
                     (string-append "\n[wifi-security]\nkey-mgmt=wpa-psk\npsk="
                                    (keyfile-escape password) "\n"))
                 "\n[ipv4]\nmethod=auto\n\n[ipv6]\nmethod=auto\n"))

(define (connect-wifi name password)
  "Connect to the network NAME, and return whether that works."
  (let ((file "/var/lib/connman/installer.config"))
    ;; ConnMan watches this directory.
    (false-if-exception (delete-file file))
    (call-with-output-file file
      (lambda (port)
        (chmod port #o600)
        (display (connman-configuration name password) port))))
  (dialog "Network" "--infobox" (format #f "Connecting to ~a..." name) "0" "0")
  (let loop ((seconds 30))
    (or (online?)
        (and (positive? seconds)
             (begin (sleep 2) (loop (- seconds 2)))))))

(define (configure-network)
  (dialog "Network" "--infobox" "Looking for Wi-Fi networks..." "0" "0")
  (system "connmanctl enable wifi >/dev/null 2>&1")
  (system "timeout 20 connmanctl scan wifi >/dev/null 2>&1")
  (let* ((networks (parse-wifi-services (command-output "connmanctl" "services")))
         (choice
          (choose "Network"
                  (string-append
                   (if (online?)
                       "This machine is online."
                       "This machine is offline.")
                   "\n\nA network cable needs no setup.  To use Wi-Fi, choose a "
                   "network.  The new system will connect to it as well.")
                  `(,@(map (match-lambda
                             ((name _ security)
                              (cons name (if (string=? security "none")
                                             "open" "password"))))
                           networks)
                    ("<Other>" . "type the name of a hidden network")
                    ("<None>" . "do not use Wi-Fi"))))
         (name (if (equal? choice "<Other>")
                   (ask "Network" "Name of the network:" "")
                   choice)))
    (cond ((or (not name) (string-null? name)) #f)
          ((string=? name "<None>") (credential! 'wifi #f))
          ((match (assoc name networks)
             ((_ _ "none") "")
             (_ (ask-hidden "Network" (format #f "Password of ~a:" name))))
           => (lambda (password)
                (if (connect-wifi name password)
                    (begin (credential! 'wifi (cons name password))
                           (message "Network" (format #f "Connected to ~a." name)))
                    (message "Network" "Could not connect.  Check the password \
and try again.")))))))

(define (disk-items disks)
  (map (lambda (disk) (cons (disk-path disk) (disk-description disk))) disks))

(define (choose-storage disks)
  "Ask for the storage disks among DISKS and how to combine them.  Return #t
unless the user goes back."
  (let* ((storage (if (null? disks)
                      '()
                      (choose-several
                       "Disks"
                       "Other disks to use for storage, mounted on /storage.  \
THEY WILL BE ERASED TOO.  Press Space to select a disk, or select none to leave \
them alone."
                       (disk-items disks) (answer 'storage-disks))))
         (layout (and storage
                      (match (storage-layouts (length storage))
                        (() 'not-needed)
                        (layouts
                         (choose "Disks" "How to combine the storage disks:"
                                 layouts
                                 #:default (answer 'storage-layout)))))))
    (and layout
         (begin
           (answer! 'storage-disks storage)
           (answer! 'storage-layout (and (string? layout) layout))
           #t))))

(define (configure-whole-disk)
  (define disks (list-disks))
  (define zfs-home? (string=? (answer 'home) "zfs"))
  (define needed
    (+ minimum-root-size 1 (if zfs-home? minimum-home-size 0)))
  (define (choose-root-size disk)
    (define largest (- (disk-gib disk) 1 minimum-home-size))
    (and=> (ask-until "Disks"
                      (format #f "Size of the system partition in GiB.  The \
rest of ~a is for /home.\n\nBetween ~a and ~a:"
                              (disk-path disk) minimum-root-size largest)
                      (number->string (min (answer 'root-size) largest))
                      (lambda (value)
                        (and=> (string->number value)
                               (lambda (size)
                                 (and (exact-integer? size)
                                      (<= minimum-root-size size largest)))))
                      "Enter a whole number within the limits.")
           string->number))

  (let* ((path (choose "Disks"
                       "Disk for the system and /home.  EVERYTHING ON IT WILL \
BE ERASED, but only after you confirm at the end."
                       (disk-items disks) #:default (answer 'system-disk)))
         (disk (find-disk disks path)))
    (cond
     ((not disk) #f)
     ((< (disk-gib disk) needed)
      (message "Disks" (format #f "~a is too small: the system needs ~a GiB."
                               path needed)))
     (else
      (let ((size (if zfs-home? (choose-root-size disk) (answer 'root-size))))
        (when (and size (choose-storage (delete disk disks)))
          (answer! 'system-disk path)
          (answer! 'partitions #f)
          (answer! 'root-size size)))))))

(define (configure-partitions)
  (define disks (list-disks))
  (define partitions (append-map children disks))
  (define (choose-partition text key candidates)
    (if (null? candidates)
        (begin (message "Disks" (string-append text "\n\nThere is none.  Create \
one first: choose Edit in the Disks menu."))
               #f)
        (choose "Disks" text (disk-items candidates)
                #:default (and=> (answer 'partitions) (cut assq-ref <> key)))))
  (define (without paths)
    (remove (lambda (partition) (member (disk-path partition) paths))
            (remove esp? partitions)))

  (let* ((esp (choose-partition "EFI boot partition.  Its files are kept, so \
other systems still start:" 'esp (filter esp? partitions)))
         (root (and esp
                    (choose-partition
                     (format #f "Partition for the system, at least ~a GiB.  IT \
WILL BE ERASED:" minimum-root-size)
                     'root
                     (filter (lambda (partition)
                               (>= (disk-gib partition) minimum-root-size))
                             (without '())))))
         (home (cond ((not root) #f)
                     ((string=? (answer 'home) "root") 'none)
                     (else (choose-partition
                            "Partition for /home, on ZFS.  IT WILL BE ERASED:"
                            'home (without (list root)))))))
    (when home
      (let ((used (map (lambda (path) (disk-of-partition disks path))
                       (filter string? (list esp root home)))))
        (when (choose-storage (remove (cut memq <> used) disks))
          (answer! 'system-disk #f)
          (answer! 'partitions
                   `((esp . ,esp) (root . ,root)
                     (home . ,(and (string? home) home)))))))))

(define (edit-partitions)
  (match (choose "Disks" "Disk to edit.  The editor changes the disk as soon as \
you choose Write in it.  To make room, first shrink the other system's partition \
from that system." (disk-items (list-disks)))
    (#f #f)
    (path (system* "cfdisk" path)
          (system "udevadm settle 2>/dev/null"))))

(define (configure-disks)
  (if (null? (list-disks))
      (message "Disks" "Found no disk that is free to use.")
      (match (choose "Disks" "How to use the disks:"
                     '(("Erase" . "use a whole disk")
                       ("Keep" . "use existing partitions, next to other systems")
                       ("Edit" . "create or delete partitions with cfdisk"))
                     #:default (and (answer 'partitions) "Keep"))
        (#f #f)
        ("Erase" (configure-whole-disk))
        ("Keep" (configure-partitions))
        ("Edit" (edit-partitions) (configure-disks)))))

(define (configure-file-systems)
  (let* ((type (choose "File systems" "File system of the system:" %root-types
                       #:default (answer 'root-type)))
         (home (and type
                    (choose "File systems" "Where to put /home:" %homes
                            #:default (answer 'home)))))
    (when home
      (answer! 'root-type type)
      (unless (string=? home (answer 'home))
        (answer! 'home home)
        ;; The choice of partitions depends on this.
        (when (answer 'partitions)
          (answer! 'partitions #f)
          (message "File systems" "Choose the partitions under Disks again."))))))

(define (configure-encryption)
  (match (choose "Encryption" "How to encrypt the disks:" %encryptions
                 #:default (answer 'encryption))
    (#f #f)
    ("none" (answer! 'encryption "none") (credential! 'disk-passphrase #f))
    (kind
     (when (string=? kind "strong")
       (message "Encryption" "Every guess of the passphrase takes 512 MiB of \
memory, here and at every start, which then takes longer.  Use a long \
passphrase, such as six random words: it matters more than anything else.

ZFS pools get a random key, which is on the encrypted system disk.  WITHOUT \
THAT DISK, THEIR FILES ARE LOST: after the installation, copy /etc/zfs/key to a \
safe place."))
     (answer! 'encryption kind)
     (configure-passphrase))))

(define (configure-passphrase)
  ;; GRUB always uses the US layout, so use it here too: the same keys then give
  ;; the same passphrase.
  (use-keyboard-layout '("us"))
  (and=> (ask-password "Disk passphrase"
                       "This passphrase unlocks the disks at every start.  It is \
read with the US keyboard layout, here and at every start, whatever layout you \
choose.\n\nAt least 8 letters, digits or symbols:"
                       #:valid? valid-passphrase?
                       #:complaint "Use at least 8 characters, and only ASCII.")
         (cut credential! 'disk-passphrase <>))
  (use-keyboard-layout (answer 'keyboard-layout)))

(define (configure-host-name)
  (and=> (ask-until "Host name" "Name of this computer on the network:"
                    (answer 'host-name) valid-host-name?
                    "Use letters, digits and hyphens.")
         (cut answer! 'host-name <>)))

(define (configure-root-password)
  (match (choose "Root password"
                 "Administrators can use `sudo', so root needs no password."
                 '(("Disable" . "nobody can log in as root")
                   ("Set" . "choose a root password")))
    ("Disable" (credential! 'root-password #f))
    ("Set" (and=> (ask-password "Root password" "Password for root:")
                  (compose (cut credential! 'root-password <>) hash-password)))
    (#f #f)))

(define (set-user-password! name hash)
  (credential! 'user-passwords
               (if hash
                   (alist-cons name hash
                               (alist-delete name (credential 'user-passwords)))
                   (alist-delete name (credential 'user-passwords)))))

(define (ask-user-password name)
  (and=> (ask-password "Users" (format #f "Password for ~a:" name))
         hash-password))

(define (add-user)
  (define names (map user-name (answer 'users)))
  (let* ((name (ask-until "Users" "User name:" ""
                          (lambda (name)
                            (and (valid-user-name? name)
                                 (not (member name names))))
                          "Use lowercase letters, digits, hyphens and \
underscores, starting with a letter.  The name must not be in use."))
         (comment (and name
                       (ask-until "Users" "Full name (optional):" ""
                                  valid-comment? "Do not use colons.")))
         (hash (and comment (ask-user-password name))))
    (when hash
      (let ((admin? (zero? (system* "dialog" "--title" "Users" "--yesno"
                                    (format #f "Make ~a an administrator, who \
can use `sudo'?" name) "0" "0"))))
        (set-user-password! name hash)
        (answer! 'users
                 (append (answer 'users)
                         `(((name . ,name) (comment . ,comment)
                            (admin? . ,admin?)))))))))

(define (edit-user name)
  (define user
    (find (lambda (user) (string=? (user-name user) name)) (answer 'users)))
  (match (choose "Users" name
                 `(("Password" . "change the password")
                   ("Administrator" . ,(if (user-admin? user)
                                           "yes; select to change"
                                           "no; select to change"))
                   ("Remove" . "remove this user")))
    ("Password"
     (and=> (ask-user-password name) (cut set-user-password! name <>)))
    ("Administrator"
     (answer! 'users
              (map (lambda (other)
                     (if (eq? other user)
                         (update user 'admin? (not (user-admin? user)))
                         other))
                   (answer 'users))))
    ("Remove"
     (set-user-password! name #f)
     (answer! 'users (delete user (answer 'users))))
    (#f #f)))

(define (configure-users)
  (if (null? (answer 'users))
      (add-user)
      (match (choose "Users" "Select a user to change, or add one."
                     `(,@(map (lambda (user)
                                (cons (user-name user)
                                      (string-append
                                       (if (user-admin? user)
                                           "administrator" "normal user")
                                       (if (user-password user)
                                           "" ", NO PASSWORD"))))
                              (answer 'users))
                       ("<Add>" . "add a user")))
        (#f #f)
        ("<Add>" (add-user) (configure-users))
        (name (edit-user name)
              (unless (null? (answer 'users)) (configure-users))))))

(define (configure-timezone)
  (define current (string-split (answer 'timezone) #\/))
  (define regions
    (delete-duplicates
     (map (lambda (zone) (first (string-split zone #\/))) (timezones))))
  (match (choose "Time zone" "Region:" (map (cut cons <> "") regions)
                 #:default (first current))
    (#f #f)
    ("UTC" (answer! 'timezone "UTC"))
    (region
     (let ((prefix (string-append region "/")))
       (match (choose "Time zone" "City:"
                      (filter-map
                       (lambda (zone)
                         (and (string-prefix? prefix zone)
                              (cons (string-drop zone (string-length prefix))
                                    "")))
                       (timezones))
                      #:default (string-join (cdr current) "/"))
         (#f (configure-timezone))
         (city (answer! 'timezone (string-append prefix city))))))))

(define (configure-locale)
  (and=> (choose "Language"
                 "Language and country of the new system, for example de_DE for \
German in Germany.  Press the first letter to jump."
                 (map (cut cons <> "") (locales))
                 #:default (answer 'locale))
         (cut answer! 'locale <>)))

(define (configure-keyboard)
  (match-let (((layouts . variants) (keyboard-layouts)))
    (match (choose "Keyboard" "Keyboard layout:"
                   (sort layouts (lambda (a b) (string<? (cdr a) (cdr b))))
                   #:default (first (answer 'keyboard-layout)))
      (#f #f)
      (layout
       (match (choose "Keyboard" "Variant:"
                      `(("<Default>" . ,(assoc-ref layouts layout))
                        ,@(filter-map
                           (match-lambda
                             (((name variant) . description)
                              (and (string=? name layout)
                                   (cons variant description))))
                           variants))
                      #:default (match (answer 'keyboard-layout)
                                  ((_ variant) variant)
                                  (_ #f)))
         (#f (configure-keyboard))
         (variant
          (answer! 'keyboard-layout
                   (if (string=? variant "<Default>")
                       (list layout)
                       (list layout variant)))
          (use-keyboard-layout (answer 'keyboard-layout))))))))

(define (detect-graphics)
  "Return the graphics driver for this machine, or \"mesa\"."
  (define (contents file)
    (or (false-if-exception
         (string-trim-both (call-with-input-file file get-string-all)))
        ""))
  (define directory "/sys/bus/pci/devices")
  (define ids                           ;of NVIDIA display controllers
    (filter-map
     (lambda (device)
       (let ((path (string-append directory "/" device)))
         (and (string=? "0x10de" (contents (string-append path "/vendor")))
              (string-prefix? "0x03" (contents (string-append path "/class")))
              (contents (string-append path "/device")))))
     (or (scandir directory (negate (cut string-prefix? "." <>))) '())))
  (graphics-for-nvidia-ids ids))

(define (graphics-for-nvidia-ids ids)
  (cond ((null? ids) "mesa")
        ;; GeForce RTX 50 and newer only work with the open kernel module.
        ((any (lambda (id)
                (and=> (string->number (string-drop id (min 2 (string-length id)))
                                       16)
                       (cut >= <> #x2b00)))
              ids)
         "nvidia-open")
        (else "nvidia")))

(define (configure-desktop)
  (match (choose "Desktop" "Desktop environment or window manager:" %desktops
                 #:default (answer 'desktop))
    (#f #f)
    (desktop
     (unless (string=? desktop (answer 'desktop))
       (answer! 'login-screen
                (match desktop
                  ("none" "none")
                  ("gnome" "gdm")
                  ("glasses" "lightdm")
                  (_ "sddm"))))
     (answer! 'desktop desktop))))

(define (configure-choice key title text choices)
  "Return a procedure that asks for the answer KEY, one of CHOICES."
  (lambda ()
    (and=> (choose title text choices #:default (answer key))
           (cut answer! key <>))))

(define (configure-features)
  (and=> (choose-several "Features" "Press Space to turn something on or off:"
                         %features (answer 'features))
         (cut answer! 'features <>)))

(define (search-packages text)
  "Return the packages with TEXT in their name or synopsis: name -> synopsis."
  (define (matches-text? string)
    (string-contains-ci string text))
  (sort (delete-duplicates
         (fold-packages
          (lambda (package result)
            (let ((name (package-name package))
                  (synopsis (or (package-synopsis package) "")))
              (if (or (matches-text? name) (matches-text? synopsis))
                  (alist-cons name synopsis result)
                  result)))
          '())
         (lambda (a b) (string=? (car a) (car b))))
        (lambda (a b)
          ;; Names that start with TEXT come first.
          (let ((a-first? (string-prefix-ci? text (car a)))
                (b-first? (string-prefix-ci? text (car b))))
            (if (eq? a-first? b-first?)
                (string<? (car a) (car b))
                a-first?)))))

(define (configure-packages)
  (define chosen (answer 'packages))
  (define text
    (ask "Packages" (string-append
                     "Chosen: " (if (null? chosen) "none"
                                    (string-join chosen ", "))
                     "\n\nSearch for programs to add or remove, or leave this \
empty to finish:")
         ""))
  (unless (or (not text) (string-null? text))
    (dialog "Packages" "--infobox" "Searching..." "0" "0")
    (match (search-packages text)
      (() (message "Packages" (format #f "Found nothing for ~a." text)))
      (found
       (let ((shown (if (> (length found) 200) (take found 200) found)))
         (and=> (choose-several "Packages" "Press Space to select:" shown chosen)
                (lambda (selected)
                  (answer! 'packages
                           (append (remove (cut assoc <> shown) chosen)
                                   selected)))))))
    (configure-packages)))


;;;
;;; Files.
;;;

(define (write-file file mode write)
  (when (file-exists? file) (delete-file file))
  (let ((port (open file (logior O_WRONLY O_CREAT O_EXCL) mode)))
    (set-port-encoding! port "UTF-8")
    (write port)
    (close-port port)))

(define (write-alist file mode comment alist)
  (write-file file mode
              (lambda (port)
                (format port ";; ~a~%" comment)
                (pretty-print alist port))))

(define (save-answers file)
  (write-alist file #o644 "Answers of the Praxis installer." answers))

(define (save-credentials file)
  (write-alist file #o600 "Passwords for the Praxis installer.  The disk \
passphrase and the Wi-Fi password are readable: keep this file secret."
               credentials))

(define (load-alist file defaults)
  "Return DEFAULTS with the values in FILE, which must have the same keys."
  (match (call-with-input-file file read #:encoding "UTF-8")
    (((keys . values) ...)
     (for-each (lambda (key)
                 (unless (assq key defaults)
                   (error (format #f "~a: unknown setting" file) key)))
               keys)
     (fold (lambda (key value result) (update result key value))
           defaults keys values))
    (_ (error "not a file of settings" file))))

(define (save-interactively)
  (define partitions
    (append-map
     (lambda (disk)
       (filter-map (lambda (device)
                     (and (member (field device "fstype")
                                  '("vfat" "exfat" "ext4"))
                          (cons (assoc-ref device "path")
                                (string-append (field device "label") "  "
                                               (field disk "model")))))
                   (cons disk (children disk))))
     (list-disks)))
  (define (mounted device proc)
    (system* "mkdir" "-p" "/media/answers")
    (if (zero? (system (string-append "mount '" device
                                      "' /media/answers >/dev/null 2>&1")))
        (dynamic-wind
          (const #t)
          (lambda ()
            (catch #t
              (lambda () (proc "/media/answers") #t)
              (lambda (key . arguments)
                (message "Answers" (format #f "This failed: ~a ~s"
                                           key arguments))
                #f)))
          (lambda () (system* "umount" "/media/answers")))
        (begin (message "Answers" (format #f "Cannot mount ~a." device)) #f)))

  (if (null? partitions)
      (message "Answers" "Connect a USB stick with a FAT, exFAT or ext4 file \
system.")
      (match (choose "Answers" "Save your answers, or load saved ones:"
                     '(("Save" . "without passwords")
                       ("Save all" . "with passwords, readable by anyone who \
has the stick")
                       ("Load" . "replace the answers given so far")))
        (#f #f)
        (action
         (and=>
          (choose "Answers" "USB stick:" partitions)
          (lambda (device)
            (and
             (mounted device
                      (lambda (directory)
                        (define answers-file
                          (string-append directory "/praxis-answers.scm"))
                        (define credentials-file
                          (string-append directory
                                         "/praxis-passwords.scm"))
                        (match action
                          ("Load"
                           (set! answers (load-alist answers-file answers))
                           (when (file-exists? credentials-file)
                             (set! credentials
                                   (load-alist credentials-file credentials)))
                           (use-keyboard-layout (answer 'keyboard-layout)))
                          (_
                           (save-answers answers-file)
                           (when (string=? action "Save all")
                             (save-credentials credentials-file))))))
             (message "Answers" "Done."))))))))

(define (write-results directory)
  "Write everything that install.sh needs to DIRECTORY."
  (define (output name) (string-append directory "/" name))
  (define disks (list-disks))
  (define (path disk) (disk-path (find-disk disks disk)))
  (define (partition key)
    (or (and=> (answer 'partitions) (cut assq-ref <> key)) ""))

  ;; Part of /etc/config.scm.  Its other part describes the partitions.
  (write-alist (output "settings.scm") #o644
               "Settings for /etc/config.scm."
               (filter (match-lambda
                         ((key . _)
                          (memq key '(host-name timezone locale keyboard-layout
                                      desktop login-screen kernel graphics audio
                                      features packages users))))
                       answers))
  (write-file (output "plan.sh") #o600
              (lambda (port)
                ;; Either the disk or the partitions are empty.
                (format port "SYSTEM_DISK=~a~%ROOT_GIB=~a~%"
                        (if (answer 'partitions)
                            ""
                            (path (answer 'system-disk)))
                        (answer 'root-size))
                (format port "ESP=~a~%ROOT=~a~%HOME_PARTITION=~a~%"
                        (partition 'esp) (partition 'root)
                        (if (string=? "zfs" (answer 'home)) (partition 'home) ""))
                (format port "ROOT_TYPE=~a~%HOME_ON=~a~%ENCRYPT=~a~%"
                        (answer 'root-type) (answer 'home)
                        (if (encrypted?) (answer 'encryption) ""))
                (format port "STORAGE_DISKS=(~{~a~^ ~})~%STORAGE_LAYOUT=~a~%"
                        (map path (answer 'storage-disks))
                        (if (> (length (answer 'storage-disks)) 1)
                            (answer 'storage-layout)
                            "none"))))
  (write-file (output "passphrase") #o400
              (cut display (or (credential 'disk-passphrase) "") <>))
  (write-file (output "shadow") #o600
              (lambda (port)
                (define today (quotient (current-time) 86400))
                (for-each (match-lambda
                            ((name . hash)
                             ;; "!" allows no password.
                             (format port "~a:~a:~a::::::~%"
                                     name (or hash "!") today)))
                          (cons (cons "root" (credential 'root-password))
                                (map (lambda (user)
                                       (cons (user-name user)
                                             (user-password user)))
                                     (answer 'users))))))
  (match (credential 'wifi)
    ((name . password)
     (write-file (output "wifi.nmconnection") #o600
                 (cut display (network-manager-configuration name password) <>)))
    (#f #f)))


;;;
;;; Main menu.
;;;

(define (summary)
  (define disks (list-disks))
  (define (disk-line path)
    (string-append "  " path "  " (disk-description (find-disk disks path))))
  (define partitions (answer 'partitions))
  (string-append
   "These will be ERASED:\n"
   (string-join
    (append (if partitions
                (filter-map (lambda (key)
                              (and=> (assq-ref partitions key)
                                     (cut string-append "  partition " <>)))
                            '(root home))
                (list (disk-line (answer 'system-disk))))
            (map disk-line (answer 'storage-disks)))
    "\n")
   (format #f "\n\nHost name: ~a\nUsers: ~a\nDesktop: ~a\nTime zone: ~a\nLanguage: ~a\n~
Keyboard: ~a\n"
           (answer 'host-name)
           (match (map user-name (answer 'users))
             (() "only root")
             (names (string-join names ", ")))
           (answer 'desktop)
           (answer 'timezone) (answer 'locale)
           (string-join (answer 'keyboard-layout) " "))
   "\nALL DATA ON THEM WILL BE LOST.\nType `erase' to install:"))

(define (disks-text)
  (match (or (and=> (answer 'partitions) (cut assq-ref <> 'root))
             (answer 'system-disk))
    (#f "NOT CHOSEN")
    (disk
     (format #f "~a~a~a" disk
             (if (or (answer 'partitions) (string=? (answer 'home) "root"))
                 ""
                 (format #f ", ~a GiB for the system" (answer 'root-size)))
             (match (answer 'storage-disks)
               (() "")
               ((one) (string-append "; storage: " one))
               (several (format #f "; storage: ~a disks (~a)" (length several)
                                (answer 'storage-layout))))))))

(define (main-menu)
  "Let the user change the answers.  Return #t to install and #f to quit."
  (let loop ((last #f))
    (define choice
      (choose "Install Guix System"
              "Nothing is erased until you choose Install and confirm."
              ;; The offline ISO cannot download other packages.
              (remove (match-lambda
                        ((name . _)
                         (and offline? (member name '("Network" "Packages")))))
              `(("Keyboard" . ,(string-join (answer 'keyboard-layout) " "))
                ("Network" . ,(cond ((credential 'wifi) => car)
                                    ((online?) "connected")
                                    (else "OFFLINE")))
                ("Disks" . ,(disks-text))
                ("File systems" . ,(string-append
                                    (answer 'root-type)
                                    (if (string=? (answer 'home) "zfs")
                                        ", ZFS for /home" "")))
                ("Encryption" . ,(cond ((not (encrypted?)) "none")
                                       ((credential 'disk-passphrase)
                                        (string-append (answer 'encryption)
                                                       ", passphrase set"))
                                       (else "PASSPHRASE NOT SET")))
                ("Host name" . ,(answer 'host-name))
                ("Users" . ,(match (map user-name (answer 'users))
                              (() "NONE")
                              (names (string-join names ", "))))
                ("Root password" . ,(if (credential 'root-password)
                                        "set" "disabled"))
                ("Desktop" . ,(answer 'desktop))
                ("Login screen" . ,(answer 'login-screen))
                ("Kernel" . ,(answer 'kernel))
                ("Graphics" . ,(answer 'graphics))
                ("Audio" . ,(answer 'audio))
                ("Features" . ,(match (answer 'features)
                                 (() "none")
                                 (names (string-join names ", "))))
                ("Packages" . ,(match (answer 'packages)
                                 (() "no extra packages")
                                 (names (string-join names ", "))))
                ("Time zone" . ,(answer 'timezone))
                ("Language" . ,(answer 'locale))
                ("Answers" . "save to a USB stick, or load")
                ("Install" . "check everything, then install")))
              #:default last #:cancel "Quit"))
    (match choice
      (#f (if (confirm "Quit" "Quit the installer?  Nothing has been changed.")
              #f
              (loop last)))
      ("Install"
       (match (problems)
         (()
          (if (equal? "erase" (ask "Install" (summary) ""))
              #t
              (loop choice)))
         (problems
          (message "Install" (string-join (cons "Not ready yet:" problems)
                                          "\n- "))
          (loop choice))))
      (_
       ((match choice
          ("Keyboard" configure-keyboard)
          ("Network" configure-network)
          ("Disks" configure-disks)
          ("File systems" configure-file-systems)
          ("Encryption" configure-encryption)
          ("Host name" configure-host-name)
          ("Users" configure-users)
          ("Root password" configure-root-password)
          ("Desktop" configure-desktop)
          ("Login screen"
           (configure-choice 'login-screen "Login screen"
                             "How to log in after a start:" %login-screens))
          ("Kernel" (configure-choice 'kernel "Kernel" "Linux kernel:" %kernels))
          ("Graphics"
           (configure-choice 'graphics "Graphics" "Graphics driver:" %graphics))
          ("Audio" (configure-choice 'audio "Audio" "Sound server:" %audio))
          ("Features" configure-features)
          ("Packages" configure-packages)
          ("Time zone" configure-timezone)
          ("Language" configure-locale)
          ("Answers" save-interactively)))
       (loop choice)))))

(define (main arguments)
  (define options
    (getopt-long arguments '((answers (value #t))
                             (credentials (value #t))
                             (unattended))))
  (define directory
    (match (option-ref options '() '())
      ((directory) directory)
      (_ (error "expected one output directory"))))

  (setlocale LC_ALL "")
  (and=> (option-ref options 'answers #f)
         (lambda (file) (set! answers (load-alist file answers))))
  (and=> (option-ref options 'credentials #f)
         (lambda (file) (set! credentials (load-alist file credentials))))
  (unless (answer 'graphics)
    (answer! 'graphics (detect-graphics)))
  (if (option-ref options 'unattended #f)
      (match (problems)
        (() (write-results directory))
        (problems
         (format (current-error-port) "~{error: ~a~%~}" problems)
         (exit 2)))
      (if (main-menu)
          (write-results directory)
          (exit 1))))

;; Allow tests to load this file without running it.
(unless (getenv "INSTALLER_TEST")
  (main (command-line)))
