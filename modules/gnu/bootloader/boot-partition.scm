;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; GRUB for a system whose store it cannot, or should not, read: the kernels, the
;;; initrds and everything else that GRUB needs are copied to the partition
;;; mounted on /boot.
;;;
;;; 'guix system roll-back' and the like find the bootloaders by name, and only in
;;; modules called (gnu bootloader ...).

(define-module (gnu bootloader boot-partition)
  #:use-module (gnu bootloader)
  #:use-module (gnu bootloader grub)
  #:use-module (guix gexp)
  #:use-module ((guix store) #:select (%store-prefix))
  #:export (boot-partition-bootloader
            grub-efi-boot-partition-bootloader
            grub-efi-removable-boot-partition-bootloader))

;; The directory for copies from the store, on the partition mounted on /boot.
(define %copies "/guix")

(define (boot-partition-configuration file)
  "Return a version of FILE, a grub.cfg, that takes everything from the partition
it is on.  If something is missing because an update was interrupted, it hands
over to last-good.cfg."
  (computed-file
   "grub.cfg"
   (with-imported-modules '((guix build utils))
     #~(begin
         (use-modules (guix build utils)
                      (ice-9 rdelim)
                      (ice-9 regex)
                      (srfi srfi-1))

         (define store-file
           (make-regexp (string-append #$(%store-prefix) "/([^ \"';]+)")))

         (define (relocate line)
           (regexp-substitute/global #f store-file line
                                     'pre #$%copies "/" 1 'post))

         (define (convert line)
           (cond ((string-match "^( *linux [^ ]+)(.*)$" line)
                  ;; The other arguments are for Linux.
                  => (lambda (match)
                       (string-append (relocate (match:substring match 1))
                                      (match:substring match 2))))
                 ;; GRUB starts out on the right partition.
                 ((string-match #$(string-append "^[ #]*search --file --set "
                                                  (%store-prefix))
                                line)
                  #f)
                 (else (relocate line))))

         (define lines
           (call-with-input-file #$file
             (lambda (port)
               (let loop ((lines '()))
                 (let ((line (read-line port)))
                   (if (eof-object? line)
                       (filter-map convert (reverse lines))
                       (loop (cons line lines))))))))

         (define needed
           (delete-duplicates
            (append-map (lambda (line)
                          (if (string-match "^ *(linux|initrd) " line)
                              (filter (lambda (word)
                                        (string-prefix? #$(string-append %copies
                                                                         "/")
                                                        word))
                                      (string-tokenize line))
                              '()))
                        lines)))

         (call-with-output-file #$output
           (lambda (port)
             (display "set complete=yes\n" port)
             (for-each (lambda (file)
                         (format port "if [ ! -f ~a ]; then set complete=no; fi~%"
                                 file))
                       needed)
             (display "\
if [ $complete = no -a -f $prefix/last-good.cfg ]; then
  configfile $prefix/last-good.cfg
fi
" port)
             (for-each (lambda (line)
                         (display line port)
                         (newline port))
                       lines)))))
   #:options '(#:local-build? #t #:substitutable? #f)))

(define (boot-partition-installer installer)
  "Return a gexp like INSTALLER, that also copies the files that grub.cfg refers
to, and deletes those of deleted systems."
  #~(lambda (bootloader target mount-point)
      (define boot (string-append mount-point "/boot"))
      (define copies (string-append boot #$%copies))
      (define grub.cfg (string-append boot "/grub/grub.cfg"))

      ;; The files that grub.cfg refers to, relative to the store.
      (define files
        (let ((config (call-with-input-file grub.cfg
                        (@ (ice-9 textual-ports) get-string-all))))
          (map (lambda (match)
                 ((@ (ice-9 regex) match:substring) match 1))
               ((@ (ice-9 regex) list-matches)
                (string-append #$%copies "/([0-9a-z]{32}-[^] \"';\n]+)")
                config))))

      (define (item file)
        (car (string-split file #\/)))

      (define (install-copy source target)
        ;; Rename it when it is complete, so that TARGET never is half a file.
        (let ((new (string-append target ".new")))
          (mkdir-p (dirname target))
          (when (file-exists? new)
            (delete-file-recursively new))
          (copy-recursively source new #:follow-symlinks? #t
                            #:log (%make-void-port "w"))
          (sync)
          (rename-file new target)))

      (#$installer bootloader target mount-point)

      (for-each (lambda (file)
                  (let ((target (string-append copies "/" file)))
                    (unless (file-exists? target)
                      (install-copy (string-append mount-point #$(%store-prefix)
                                                   "/" file)
                                    target))))
                files)
      (install-copy grub.cfg (string-append boot "/grub/last-good.cfg"))
      (sync)

      ;; Now nothing refers to the other copies any more.
      (for-each (lambda (name)
                  (delete-file-recursively (string-append copies "/" name)))
                ((@ (ice-9 ftw) scandir)
                 copies
                 (let ((used (map item files)))
                   (lambda (name)
                     (not (member name (cons* "." ".." used)))))))))

(define (boot-partition-bootloader base)
  "Return a bootloader like BASE, a GRUB, that only needs the partition mounted on
/boot."
  (bootloader
    (inherit base)
    (name (symbol-append (bootloader-name base) '-boot-partition))
    (installer (boot-partition-installer (bootloader-installer base)))
    (disk-image-installer #f)
    (configuration-file-generator
     (lambda (config entries . rest)
       (boot-partition-configuration
        (apply (bootloader-configuration-file-generator base)
               config entries rest))))))

(define grub-efi-boot-partition-bootloader
  (boot-partition-bootloader grub-efi-bootloader))

(define grub-efi-removable-boot-partition-bootloader
  (boot-partition-bootloader grub-efi-removable-bootloader))
