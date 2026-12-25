;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; What the offline ISO needs to install the system without a network.
;;;
;;; Some parts of a system depend on the answers given to the installer, so they
;;; can only be built during the installation.  To find them, this computes the
;;; system for pairs of samples, which have only one choice in common, such as the
;;; desktop, and differ in all other answers.  What both systems have in common
;;; goes on the ISO.  For the rest, the ISO gets what is needed to build it.
;;;
;;; For licence reasons, the ISO contains neither the ZFS kernel module, which is
;;; also built during the installation, nor any part of the NVIDIA driver, of which
;;; the user provides the original installer.

(define-module (offline closure)
  #:use-module (gnu bootloader)
  #:use-module (gnu system)
  #:use-module (guix derivations)
  #:use-module (guix gexp)
  #:use-module (guix grafts)
  #:use-module (guix monads)
  #:use-module (guix scripts system reconfigure)
  #:use-module (guix store)
  #:use-module ((guix build utils) #:select (copy-recursively mkdir-p))
  #:use-module ((guix utils) #:select (call-with-temporary-directory))
  #:use-module (ice-9 match)
  #:use-module (ice-9 vlist)
  #:use-module (srfi srfi-1)
  #:use-module (srfi srfi-11)
  #:use-module (srfi srfi-26)
  #:export (system-derivations
            offline-closure))

(define (call-with-system files settings disks profile proc)
  "Call PROC with the system of configuration.scm, one of the FILES of this
repository, with SETTINGS and DISKS, as if Guix ran from PROFILE."
  ;; The installed system links to the Guix that built it: the one on the ISO,
  ;; not the one running now.
  (define module (resolve-module '(guix describe)))
  (define original (module-ref module 'current-profile))

  (call-with-temporary-directory
   (lambda (directory)
     (define (write-file name value)
       (call-with-output-file (string-append directory "/" name)
         (lambda (port)
           (set-port-encoding! port "UTF-8")
           (write value port))))
     (define configuration
       (string-append directory "/configuration.scm"))

     (for-each (lambda (file)
                 (copy-file file (string-append directory "/" (basename file))))
               files)
     (write-file "settings.scm" settings)
     (write-file "disks.scm" disks)
     (dynamic-wind
       (lambda () (module-set! module 'current-profile (const profile)))
       (lambda ()
         ;; Like `guix system init', record the configuration.
         (proc (operating-system-with-provenance (primitive-load configuration)
                                                 configuration)))
       (lambda () (module-set! module 'current-profile original))))))

(define (system-derivations store os)
  "Return the derivations that `guix system init' builds for OS."
  (define bootloader (operating-system-bootloader os))
  (define bootcfg (operating-system-bootcfg os '()))

  (run-with-store store
    (mlet* %store-monad
        ((system (operating-system-derivation os))
         (bootcfg* (lower-object bootcfg))
         ;; The script that installs GRUB.
         (install (install-bootloader (lift1 identity %store-monad)
                                      bootloader bootcfg #:target "/mnt"))
         (install (lower-gexp install)))
      (return (cons* system bootcfg*
                     (map derivation-input-derivation
                          (lowered-gexp-inputs install)))))))

(define (closure derivations)
  "Return a hash table of DERIVATIONS and all their inputs, by file name."
  (define table (make-hash-table))
  (let loop ((derivations derivations))
    (for-each (lambda (drv)
                (unless (hash-ref table (derivation-file-name drv))
                  (hash-set! table (derivation-file-name drv) drv)
                  (loop (map derivation-input-derivation
                             (derivation-inputs drv)))))
              derivations))
  table)

(define (dependence-predicate seed?)
  "Return a predicate that tells whether a derivation satisfies SEED? or has an
input, direct or not, that does."
  (define cache (make-hash-table))
  (define (depends? drv)
    (match (hash-get-handle cache (derivation-file-name drv))
      ((_ . result) result)
      (#f (let ((result (or (seed? drv)
                            (any (compose depends? derivation-input-derivation)
                                 (derivation-inputs drv)))))
            (hash-set! cache (derivation-file-name drv) result)
            result))))
  depends?)

;; The original installer of the NVIDIA driver, which all its parts come from.
(define (nvidia-installer? drv)
  (and (fixed-output-derivation? drv)
       (string-prefix? "NVIDIA-Linux-" (derivation-name drv))))

(define (zfs? drv)
  (string-prefix? "zfs-" (derivation-name drv)))

;; What must not be on the ISO, nor anything made from it.  The source of ZFS is
;; made from nothing of these.
(define restricted?
  (dependence-predicate
   (lambda (drv)
     (or (nvidia-installer? drv)
         (and (zfs? drv) (not (fixed-output-derivation? drv)))))))

(define (needed-inputs roots local?)
  "Return the derivation inputs that must be there to build ROOTS, when the
derivations that satisfy LOCAL? are built on the spot."
  (define visited (make-hash-table))
  (define needed (make-hash-table))
  (let loop ((inputs (map derivation-input roots)))
    (for-each
     (lambda (input)
       (define drv (derivation-input-derivation input))
       (cond ((not (local? drv))
              (for-each (lambda (output)
                          (hash-set! needed
                                     (derivation->output-path drv output)
                                     (cons drv output)))
                        (derivation-input-sub-derivations input)))
             ((not (hash-ref visited (derivation-file-name drv)))
              (hash-set! visited (derivation-file-name drv) #t)
              (loop (derivation-inputs drv)))))
     inputs))
  needed)

;; Grafting a package takes the references of all packages it is made from, and
;; Guix downloads those that are not in the store.  The servers can tell the
;; references of many packages at once, so ask them first.
(define (fetch-references! store derivations)
  "Add the references of all outputs of DERIVATIONS and their inputs to the cache
of `references/cached', as far as the servers know them."
  (define cache-id (@@ (guix store) %reference-cache-id))
  (define cache (store-connection-cache store cache-id))
  (define unknown
    (hash-fold (lambda (file drv result)
                 (fold (lambda (output result)
                         (match output
                           ((_ . path)
                            (if (vhash-assoc path cache)
                                result
                                (cons path result)))))
                       result
                       (derivation->output-paths drv)))
               '()
               (closure derivations)))
  (set-store-connection-cache!
   store cache-id
   (fold (lambda (info cache)
           (vhash-cons (substitutable-path info)
                       (substitutable-references info)
                       cache))
         cache
         (substitutable-path-info store unknown))))

(define (sample-roots store files sample)
  (match sample
    ((settings disks profile)
     (call-with-system files settings disks profile
                       (lambda (os)
                         (fetch-references! store
                                            (parameterize ((%graft? #f))
                                              (system-derivations store os)))
                         (system-derivations store os))))))

(define (offline-closure store files samples)
  "Return three values for the systems that FILES describe with SAMPLES, a list of
pairs of (SETTINGS DISKS PROFILE): the list of derivation/output pairs to put on
the ISO; the list of those that the user must provide; and an alist of store
items and their references, which Guix looks up to graft packages."
  ;; Derivations that the two systems of any pair have in common, by file name.
  (define common (make-hash-table))

  (define roots
    (append-map
     (match-lambda
       ((first second)
        (let* ((first-roots (sample-roots store files first))
               (second-roots (sample-roots store files second))
               (second-closure (closure second-roots)))
          (hash-for-each (lambda (file drv)
                           (when (hash-ref second-closure file)
                             (hash-set! common file #t)))
                         (closure first-roots))
          (append first-roots second-roots))))
     samples))

  (define (local? drv)
    ;; Downloads are impossible during the installation.
    (and (not (fixed-output-derivation? drv))
         (or (not (hash-ref common (derivation-file-name drv)))
             (restricted? drv))))

  (let-values (((provided items)
                (partition (compose nvidia-installer? car)
                           (hash-map->list (lambda (path pair) pair)
                                           (needed-inputs roots local?)))))
    (values items provided
            (vlist->list
             (store-connection-cache store
                                     (@@ (guix store) %reference-cache-id))))))
