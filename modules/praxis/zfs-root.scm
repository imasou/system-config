;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; Start Guix System from a ZFS dataset.  Experimental: see README.md.
;;;
;;; The initrd imports the pool, asks for its passphrase and mounts the root
;;; dataset.  GRUB never reads the pool: see (gnu bootloader boot-partition).

(define-module (praxis zfs-root)
  #:use-module (gnu bootloader boot-partition)
  #:use-module (gnu)
  #:use-module (gnu packages compression)         ;zlib
  #:use-module (gnu packages file-systems)        ;zfs
  #:use-module (gnu packages linux)               ;util-linux
  #:use-module (gnu packages onc-rpc)             ;libtirpc
  #:use-module (gnu packages pkg-config)
  #:use-module (gnu packages python)
  #:use-module (gnu packages tls)                 ;openssl
  #:use-module (gnu system linux-initrd)
  #:use-module (gnu system mapped-devices)
  #:use-module (guix build-system gnu)
  #:use-module (guix gexp)
  #:use-module (guix packages)
  #:use-module (guix utils)
  #:use-module (ice-9 match)
  #:use-module (srfi srfi-1)
  #:export (zfs-tools/static
            zfs-root-initrd
            zfs-root-operating-system))


;;;
;;; Initrd.
;;;

(define libtirpc/static
  (package
    (inherit libtirpc)
    (name "libtirpc-static")
    (arguments
     (substitute-keyword-arguments (package-arguments libtirpc)
       ((#:configure-flags _ #~'())
        #~(list "--enable-static" "--disable-shared" "--disable-gssapi"))))
    (inputs '())))

(define zfs-tools/static
  (package
    (inherit zfs)
    (name "zfs-tools-static")
    (outputs '("out"))
    (build-system gnu-build-system)
    (arguments
     (list
      #:substitutable? #f               ;like the package it is made from
      #:tests? #f                       ;they need the kernel module
      #:configure-flags
      #~(list "--with-config=user" "--enable-static" "--disable-shared"
              "--disable-pyzfs" "--disable-pam" "--disable-systemd"
              "--disable-sysvinit" "--disable-nls"
              "PKG_CONFIG=pkg-config --static")
      #:phases
      #~(modify-phases %standard-phases
          (replace 'build
            (lambda* (#:key parallel-build? #:allow-other-keys)
              (invoke "make" "zpool" "zfs"
                      ;; Libtool takes the first library that it finds.
                      (string-join (list "LDFLAGS=-all-static"
                                         #$@(map (lambda (package)
                                                   #~(string-append
                                                      "-L" #$package:static
                                                      "/lib"))
                                                 (list openssl util-linux zlib))))
                      "-j" (if parallel-build?
                               (number->string (parallel-job-count))
                               "1"))))
          (replace 'install
            (lambda _
              (for-each (lambda (program)
                          (install-file program
                                        (string-append #$output "/sbin"))
                          ;; Keep the other libraries out of the initrd.
                          (remove-store-references
                           (string-append #$output "/sbin/" program)))
                        '("zpool" "zfs")))))))
    (native-inputs (list pkg-config python))
    (inputs (list libtirpc/static
                  openssl `(,openssl "static")
                  `(,util-linux "lib") `(,util-linux "static")
                  zlib `(,zlib "static")))
    (synopsis "Statically-linked @command{zpool} and @command{zfs}")))

(define (linux-with-zfs linux)
  "Return a directory with the modules of LINUX and the ZFS modules for it, in the
form that the initrd takes them from."
  ;; The same package as from the field 'kernel-loadable-modules'.
  (define zfs-for-linux
    ((@@ (gnu services) package-for-kernel) linux zfs))

  (computed-file
   "linux-with-zfs"
   (with-imported-modules '((guix build utils))
     #~(begin
         (use-modules (guix build utils))
         (for-each
          (lambda (directory)
            (for-each (lambda (file)
                        (let ((link (string-append
                                     #$output
                                     (string-drop file
                                                  (string-length directory)))))
                          (mkdir-p (dirname link))
                          (symlink file link)))
                      (find-files (string-append directory "/lib/modules")
                                  "(\\.ko(\\.[a-z]+)?|^modules\\.builtin)$")))
          (list #$linux
                (ungexp zfs-for-linux "module")))))))

(define (import-pool dataset targets)
  "Return a gexp that imports the pool of DATASET, unlocks DATASET if it is
encrypted, and mounts it on /root in the initrd."
  (define pool
    (first (string-split dataset #\/)))

  #~(let ((zpool #$(file-append zfs-tools/static "/sbin/zpool"))
          (zfs #$(file-append zfs-tools/static "/sbin/zfs"))
          (pool #$pool)
          (dataset #$dataset))
      (define (lines . command)
        ;; The output of COMMAND, as a list of trimmed lines.
        (let* ((port (apply open-pipe* OPEN_READ command))
               (lines (let loop ((lines '()))
                        (match (read-line port)
                          ((? eof-object?) (reverse lines))
                          (line (loop (cons (string-trim-both line) lines)))))))
          (close-pipe port)
          lines))

      (define (property name)
        (match (lines zfs "get" "-H" "-o" "value" name dataset)
          ((value) value)
          (_ #f)))

      (define (complete?)
        ;; Whether all disks of the pool are there.
        (let loop ((lines (parameterize
                              ((current-error-port (%make-void-port "w")))
                            (lines zpool "import" "-d" "/dev")))
                   (found? #f))
          (match lines
            (() #f)
            ((line . rest)
             (cond ((string-prefix? "pool: " line)
                    (loop rest (string=? line (string-append "pool: " pool))))
                   ((and found? (string-prefix? "state: " line))
                    (string=? line "state: ONLINE"))
                   (else (loop rest found?)))))))

      (define (import)
        ;; "zfs.force" on the kernel command line imports a pool that another
        ;; system used last, and did not export.
        (zero? (apply system* zpool "import" "-N" "-d" "/dev"
                      (if (member "zfs.force" (linux-command-line))
                          (list "-f" pool)
                          (list pool)))))

      (define (unlock)
        (let loop ((attempts 5))
          (or (not (equal? "unavailable" (property "keystatus")))
              (and (> attempts 0)
                   (begin
                     (system*/tty zfs "load-key" (property "encryptionroot"))
                     (loop (- attempts 1)))))))

      ;; Disks take a while to appear.  Go on with a pool that lacks some only
      ;; when they are still missing after 20 seconds.
      (let loop ((seconds 20))
        (unless (or (zero? seconds) (complete?))
          (sleep 1)
          (loop (- seconds 1))))

      (and (or (import)
               (begin
                 (format #t "Could not import the ZFS pool '~a'.  If another \
system used it last, add 'zfs.force' to the kernel arguments once.~%" pool)
                 #f))
           (unlock)
           (begin
             (mkdir-p "/root")
             (mount dataset "/root" "zfs")
             #t))))

(define zfs-root-mapping
  ;; Mapped devices are what the initrd opens before it mounts the root.
  (mapped-device-kind
    (open import-pool)
    (modules '((ice-9 match)
               (ice-9 popen)
               (ice-9 rdelim)
               ((gnu build linux-boot) #:select (linux-command-line))
               ((gnu build file-systems) #:select (system*/tty))))))

(define* (zfs-root-initrd dataset #:optional (make-initrd base-initrd))
  "Return a procedure like MAKE-INITRD, for the 'initrd' field of an operating
system, whose initrd uses DATASET as the root file system."
  (lambda* (file-systems #:key linux (linux-modules '()) (mapped-devices '())
                         #:allow-other-keys #:rest rest)
    (apply make-initrd
           (map (lambda (fs)
                  (if (string=? "/" (file-system-mount-point fs))
                      ;; IMPORT-POOL has mounted it already.
                      (file-system
                        (inherit fs)
                        (type "none")
                        (flags '(bind-mount))
                        (options #f)
                        (check? #f))
                      fs))
                file-systems)
           #:linux (linux-with-zfs linux)
           #:linux-modules (append linux-modules '("zfs"))
           #:mapped-devices (append mapped-devices
                                    (list (mapped-device
                                            (source dataset)
                                            (targets '("zfs-root"))
                                            (type zfs-root-mapping))))
           (strip-keyword-arguments '(#:linux #:linux-modules #:mapped-devices)
                                    rest))))


;;;
;;; Operating system.
;;;

;; Mounts the datasets that have a mount point.  Guix creates the home directories
;; after mounting its file systems, but it does not wait for those that need a
;; Shepherd service.  It does wait for mapped devices that they are on, so this is
;; one, although nothing is mapped.
(define zfs-datasets
  (mapped-device
    (source "zfs")
    (targets '("zfs-datasets"))
    (type (mapped-device-kind
            (open (lambda _
                    #~(begin
                        ;; Start the system even if one cannot be mounted.
                        (system* #$(file-append zfs "/sbin/zfs") "mount" "-a")
                        #t)))
            (close (lambda _
                     #~(begin
                         (system* #$(file-append zfs "/sbin/zfs")
                                  "unmount" "-a")
                         #t)))))))

(define* (zfs-root-operating-system os dataset #:key boot)
  "Return a version of OS with its root on DATASET, a ZFS dataset with
mountpoint=legacy, and with BOOT, the device of a FAT partition, on /boot.  OS
must use GRUB for UEFI.  Datasets with another mount point are mounted as well."
  (operating-system
    (inherit os)
    (kernel-loadable-modules
     (cons `(,zfs "module")
           (delete `(,zfs "module") (operating-system-kernel-loadable-modules os))))
    ;; Resuming from hibernation after the pool was imported would damage it.
    (kernel-arguments
     (cons* "nohibernate" "hibernate=noresume"
            (operating-system-user-kernel-arguments os)))
    (initrd (zfs-root-initrd dataset (operating-system-initrd os)))
    (bootloader
     (let ((config (operating-system-bootloader os)))
       (bootloader-configuration
         (inherit config)
         (bootloader (boot-partition-bootloader
                      (bootloader-configuration-bootloader config)))
         (targets '("/boot")))))
    (file-systems
     (cons* (file-system
              (mount-point "/")
              ;; Not the dataset: Guix wants the name of an existing file.  This
              ;; is where the initrd has mounted the dataset.
              (device "/root")
              (type "zfs")
              (check? #f))
            (file-system
              (mount-point "/boot")
              (device boot)
              (type "vfat")
              (flags '(no-suid no-dev no-exec))
              (options "umask=0077")
              ;; Not its device, but this makes Guix wait for the datasets.
              (dependencies (list zfs-datasets)))
            (remove (lambda (fs)
                      (member (file-system-mount-point fs) '("/" "/boot")))
                    (operating-system-file-systems os))))
    (mapped-devices
     (cons zfs-datasets (operating-system-mapped-devices os)))))
