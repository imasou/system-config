;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; Checks of installer/menu.scm that need no terminal and no disks.  Run it from
;;; the repository:
;;;
;;;   export INSTALLER_DATA=$(guix build -f installer/data.scm)
;;;   guix repl -- tests/menu.scm

(use-modules (srfi srfi-1)
             (srfi srfi-64))

(setenv "INSTALLER_TEST" "1")
;; As on the live ISO: the language changes the meaning of ranges in regexps.
(setlocale LC_ALL "en_US.utf8")
(primitive-load "installer/menu.scm")

;; The disks of this machine that have a mounted partition.
(define disks-in-use
  (filter-map (lambda (line)
                (let* ((device (first (string-split line #\space)))
                       (entry (string-append "/sys/class/block/"
                                             (basename device))))
                  (and (string-prefix? "/dev/" device)
                       (file-exists? (string-append entry "/partition"))
                       (string-append "/dev/" (basename
                                               (dirname (readlink entry)))))))
              (file-lines "/proc/self/mounts")))
(define offered-disks (map disk-path (list-disks)))

(define (disk path gib . rest)
  `(("path" . ,path) ("size" . ,(* gib (expt 1024 3))) ("type" . "disk")
    ("model" . "Test disk") ,@rest))

(define (partition number gib type)
  `(("path" . ,(format #f "/dev/vdd~a" number)) ("size" . ,(* gib (expt 1024 3)))
    ("parttype" . ,type) ("pttype" . "gpt")))

(define test-disks (list (disk "/dev/vda" 100)
                         (disk "/dev/vdd" 200
                               `("children"
                                 . ,(vector
                                     (partition 1 1 "c12a7328-f81f-11d2-ba4b-\
00a0c93ec93b")
                                     (partition 2 50 "") (partition 3 50 "")
                                     (partition 4 20 "")))) (disk "/dev/vdb" 10)
                         (disk "/dev/vdc" 10)))
(set! list-disks (lambda () test-disks))

(define (set-valid-answers!)
  (set! answers (load-alist "tests/answers.scm" answers))
  (set! credentials (load-alist "tests/credentials.scm" credentials)))

(define-syntax-rule (with-state body ...)
  (let ((saved-answers answers) (saved-credentials credentials))
    (set-valid-answers!)
    (let ((result (begin body ...)))
      (set! answers saved-answers)
      (set! credentials saved-credentials)
      result)))

(test-begin "menu")

(test-equal "disks with a mounted partition are not offered" '()
  (lset-intersection string=? disks-in-use offered-disks))

(test-equal "files of answers are complete" '() (with-state (problems)))

(for-each
 (lambda (passphrase)
   (test-equal (format #f "passphrase ~s is refused" passphrase) 1
     (with-state (credential! 'disk-passphrase passphrase)
                 (length (problems)))))
 '(#f "short" "Zürich 1234" "tab\there-too"))
(for-each
 (lambda (passphrase)
   (test-equal (format #f "passphrase ~s is accepted" passphrase) '()
     (with-state (credential! 'disk-passphrase passphrase) (problems))))
 '("correct horse" "~!@#$%^&*()_+{}|" "UPPER lower 09 []\\"))

(test-assert "a search finds the exact name first"
  (string=? "htop" (car (first (search-packages "htop")))))

(test-assert "nothing is chosen at first" (>= (length (problems)) 3))

(for-each
 (lambda (key value)
   (test-equal (format #f "one problem with ~a = ~s" key value)
     1 (with-state (answer! key value) (length (problems)))))
 '(system-disk root-size root-size storage-disks storage-disks storage-layout
   storage-layout host-name timezone locale keyboard-layout users desktop
   login-screen graphics audio features packages kernel kernel encryption)
 '("/dev/sdz" 39 95 ("/dev/vdb" "/dev/vdb") ("/dev/sdz" "/dev/vdc") #f
   "raidz1" "-x" "Mars/Base" "de_DE" ("us" "nope") () "windows"
   "xdm" #f "oss" ("firewall" "nope") ("htop" "no-such-package")
   "linux-zen" #f "weak"))

(define (partitions esp root home)
  (define (path number) (and number (format #f "/dev/vdd~a" number)))
  `((esp . ,(path esp)) (root . ,(path root)) (home . ,(path home))))

(for-each
 (lambda (name count chosen home)
   (test-equal name count
     (with-state (answer! 'system-disk #f) (answer! 'partitions chosen)
                 (answer! 'home home) (length (problems)))))
 '("partitions" "partitions without ZFS" "small root" "missing home"
   "same partition twice" "not an ESP")
 '(0 0 1 1 1 1)
 (list (partitions 1 2 3) (partitions 1 2 #f) (partitions 1 4 3)
       (partitions 1 2 #f) (partitions 1 2 2) (partitions 3 2 4))
 '("zfs" "root" "zfs" "zfs" "zfs" "zfs"))

(test-assert "a storage disk with a chosen partition"
  (with-state (answer! 'system-disk #f)
              (answer! 'partitions (partitions 1 2 3))
              (answer! 'storage-disks '("/dev/vdd"))
              (pair? (problems))))
(for-each
 (lambda (name)
   (test-assert (format #f "user name ~a is refused" name)
     (not (valid-user-name? name)))
   (test-assert (format #f "host name ~a is refused" name)
     (not (valid-host-name? name))))
 '("jos\xe9;" "b\xfc;ro" "a b" ""))
(test-assert "a full name can have accents" (valid-comment? "Jos\xe9; M\xfc;ller"))
(test-assert "a full name has no colon" (not (valid-comment? "a:b")))
(test-equal "no NVIDIA driver with linux-libre" '(1 0)
  (map (lambda (graphics)
         (with-state (answer! 'kernel "linux-libre-lts")
                     (answer! 'graphics graphics) (length (problems))))
       '("nvidia" "mesa")))
(test-equal "graphics drivers"
  '("mesa" "nvidia" "nvidia-open" "nvidia-open")
  (map graphics-for-nvidia-ids
       '(() ("0x2684") ("0x2b85") ("0x1f08" "0x2f04"))))
(test-equal "no encryption needs no passphrase" '()
  (with-state (answer! 'encryption "none") (credential! 'disk-passphrase #f)
              (problems)))

(test-equal "a user without a password" 1
  (with-state (credential! 'user-passwords '()) (length (problems))))
(test-equal "a non-ASCII disk passphrase" 1
  (with-state (credential! 'disk-passphrase "pässwörter") (length (problems))))
(test-equal "root alone is enough" '()
  (with-state (answer! 'users '())
              (credential! 'root-password (hash-password "x"))
              (problems)))

(test-assert "layouts of three disks"
  (equal? '("raidz1" "mirror" "none") (map car (storage-layouts 3))))

(test-assert "reserved user names" (not (valid-user-name? "guixbuilder01")))
(test-assert "a hash can be checked"
  (let ((hash (hash-password "secret")))
    (and (valid-hash? hash) (string=? hash (crypt "secret" hash)))))
(test-assert "salts differ"
  (not (string=? (hash-password "secret") (hash-password "secret"))))

(test-assert "time zones" (member "Europe/Berlin" (timezones)))
(test-assert "locales" (member "de_DE.utf8" (locales)))
(test-assert "keyboard layouts" (valid-keyboard-layout? '("de" "nodeadkeys")))

(test-equal "Wi-Fi networks"
  '(("Home Net" "486f6d65204e6574" "psk") ("cafe" "63616665" "none"))
  (parse-wifi-services "\
*AO Wired                ethernet_525400123456_cable
*A  Home Net             wifi_001122334455_486f6d65204e6574_managed_psk
    cafe                 wifi_001122334455_63616665_managed_none
                         wifi_001122334455_hidden_managed_psk
"))
(test-equal "ConnMan configuration"
  "[service_installer]\nType = wifi\nSSID = 63616665\nPassphrase = a\\sb\\\\\n"
  (connman-configuration "cafe" "a b\\"))

(test-assert "results"
  (let ((directory (mkdtemp "/tmp/menu-XXXXXX")))
    (define (contents name)
      (call-with-input-file (string-append directory "/" name) get-string-all))
    (with-state (credential! 'wifi '("cafe" . "a b")) (write-results directory))
    (let ((settings (contents "settings.scm")) (plan (contents "plan.sh"))
          (shadow (contents "shadow")))
      (system* "rm" "-r" directory)
      (and (string-contains settings "alice")
           (not (string-contains settings "$6$"))
           (string=? plan "SYSTEM_DISK=/dev/vda\nROOT_GIB=60\n\
ESP=\nROOT=\nHOME_PARTITION=\nROOT_TYPE=ext4\nHOME_ON=zfs\nENCRYPT=strong\n\
STORAGE_DISKS=(/dev/vdb /dev/vdc)\nSTORAGE_LAYOUT=mirror\n")
           (string-prefix? "root:!:" shadow)
           (string-contains shadow "\nalice:$6$")))))

(let ((failures (test-runner-fail-count (test-runner-current))))
  (test-end "menu")
  (exit (zero? failures)))
