;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; Do what `guix system init' does, on the offline ISO.  Usage:
;;;
;;;   guix repl -- offline/init.scm CONFIGURATION TARGET
;;;
;;; To graft packages, Guix must know the references of many packages that the
;;; system does not contain.  Without a network it could not find out, so this
;;; first reads them from the ISO.

(use-modules (gnu system image)                ;efi-disk-image
             (gnu system)
             (guix scripts system)
             (guix store)
             (guix ui)
             (guix status)
             (ice-9 match)
             (ice-9 vlist))

(define %references "/etc/system-config-offline/references")

;; Guix has no public procedure for this, and its compiled modules lack the
;; private ones.  So load the source code of the module over the compiled one.
(save-module-excursion
 (lambda ()
   (primitive-load (search-path %load-path "guix/scripts/system.scm"))))
(define perform-action
  (module-ref (resolve-module '(guix scripts system)) 'perform-action))

(define (initialize configuration target)
  (with-store store
    (set-build-options store
                       #:use-substitutes? #f
                       #:offload? #f
                       #:print-build-trace #t
                       #:print-extended-build-trace? #t
                       #:multiplexed-build-output? #t)
    (set-store-connection-cache! store
                                 (@@ (guix store) %reference-cache-id)
                                 (alist->vhash
                                  (call-with-input-file %references read)))
    (with-status-verbosity 1
      (run-with-store store
        (perform-action
         'init
         ;; Of the image, `init' only uses the operating system.
         (image-with-os efi-disk-image
                        (operating-system-with-provenance (load configuration)
                                                          configuration))
         #:install-bootloader? #t
         #:target target)))))

(match (command-line)
  ((_ configuration target)
   (with-error-handling
     (initialize configuration target))))
