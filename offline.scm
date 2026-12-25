;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; Offline live ISO: live.scm plus everything that installing the system takes,
;;; so that it needs no network.  See offline/closure.scm for how.  Computing it
;;; downloads or builds the whole system.  Build it like live.scm, with:
;;;
;;;   guix system image -t iso9660 offline.scm

(use-modules (gnu)
             (guix base16)
             (guix derivations)
             (guix gexp)
             (guix store)
             ((guix utils) #:select (current-source-directory))
             (ice-9 match)
             (srfi srfi-1))

(define %directory (current-source-directory))
(add-to-load-path %directory)
(use-modules (offline closure))

;; The addresses of what the fixed-output derivation DRV downloads.
(define (derivation-urls drv)
  (match (call-with-input-string
             (assoc-ref (derivation-builder-environment-vars drv) "url")
           read)
    ((urls ...) urls)
    (url (list url))))

(define (repository-file name)
  (string-append %directory "/" name))

(define installer
  ;; Load the lists of choices without starting the installer.
  (let ((module (make-fresh-user-module)))
    (setenv "INSTALLER_TEST" "1")
    (save-module-excursion
     (lambda ()
       (set-current-module module)
       (primitive-load (repository-file "installer/menu.scm"))))
    (unsetenv "INSTALLER_TEST")
    module))

(define (choices name)
  (map car (module-ref installer name)))

;; Steam may not be shared, and needs the Internet anyway.
(define %features
  (delete "gaming" (choices '%features)))

;; Two samples that differ in every answer.  Their last item is the Guix profile,
;; of which only the difference matters.
(define %first
  '(((host-name . "first")
     (timezone . "Europe/Berlin")
     (locale . "en_US.utf8")
     (keyboard-layout "us")
     (desktop . "none")
     (login-screen . "none")
     (kernel . "linux-lts")
     (graphics . "mesa")
     (audio . "pipewire")
     (features)
     (packages)
     (users ((name . "first") (comment . "") (admin? . #t))))
    ((luks . "11111111-1111-1111-1111-111111111111")
     (root . "11111111-1111-1111-1111-111111111111")
     (root-type . "ext4")
     (esp . "1111-1111")
     (home-pool? . #t)
     (storage-pool? . #t)
     (removable? . #t))
    "/gnu"))
(define %second
  `(((host-name . "second")
     (timezone . "Asia/Tokyo")
     ;; Not one of the locales that every system has.
     (locale . "nl_NL.utf8")
     (keyboard-layout "fr" "bepo")
     (desktop . "i3")
     (login-screen . "lightdm")
     (kernel . "linux")
     (graphics . "nvidia")
     (audio . "none")
     (features ,@%features)
     (packages "vim" "git")
     (users ((name . "second") (comment . "Second") (admin? . #f))))
    ((luks . #f)
     (root . "22222222-2222-2222-2222-222222222222")
     (root-type . "btrfs")
     (esp . "2222-2222")
     (home-pool? . #f)
     (storage-pool? . #f)
     (removable? . #f))
    "/var"))

(define (with-answer sample key value)
  "Return SAMPLE with VALUE for KEY, a setting or a property of the disks."
  (match sample
    ((settings disks profile)
     (define (set alist)
       (if (assq key alist)
           (acons key value (alist-delete key alist))
           alist))
     (list (set settings) (set disks) profile))))

(define (with-answers sample answers)
  (fold (match-lambda*
          (((key . value) sample) (with-answer sample key value)))
        sample answers))

;; Each pair has some choices in common; together, the pairs cover all values of
;; each.  No pair shares both a desktop and the graphics: a desktop must be there
;; without its grafts, which differ between graphics drivers.
(define %samples
  (let ((others `((login-screen ,@(choices '%login-screens))
                  (audio ,@(choices '%audio))
                  (features ,@(map list %features))
                  (root-type ,@(choices '%root-types))
                  (luks "33333333-3333-3333-3333-333333333333" #f)
                  (home-pool? #t #f)
                  (storage-pool? #t #f)
                  (removable? #t #f))))
    (map (lambda (answers)
           (list (with-answers %first answers)
                 (with-answers %second answers)))
         `(()
           ,@(map (lambda (graphics)
                    `((graphics . ,graphics)))
                  (choices '%graphics))
           ,@(map (lambda (kernel)
                    `((kernel . ,kernel)
                      ;; This one does not work with the NVIDIA driver.
                      ,@(if (string=? "linux-libre-lts" kernel)
                            '((graphics . "mesa"))
                            '())))
                  (lset-difference string=? (choices '%kernels)
                                   (choices '%compiled-kernels)))
           ,@(map (lambda (desktop index)
                    `((desktop . ,desktop)
                      ,@(map (match-lambda
                               ((key . values)
                                (cons key
                                      (list-ref values
                                                (modulo index
                                                        (length values))))))
                             others)))
                  (choices '%desktops)
                  (iota (length (choices '%desktops))))))))

(define-values (%items %provided %references)
  (with-store store
    (offline-closure store (map repository-file '("configuration.scm" "home.scm"))
                     %samples)))

;; Files that the user must provide, as lines of "SHA256 URL".
(define %provided-list
  (plain-file "provided"
              (string-concatenate
               (map (match-lambda
                      ((drv . output)
                       (string-append (bytevector->base16-string
                                       (derivation-output-hash
                                        (assoc-ref (derivation-outputs drv)
                                                   output)))
                                      " "
                                      ;; NVIDIA does not serve the first
                                      ;; address that nonguix lists.
                                      (last (derivation-urls drv)) "\n")))
                    %provided))))

(define %live-os
  (load (repository-file "live.scm")))

(operating-system
  (inherit %live-os)
  (label "Guix installation, offline")
  (services
   (cons* (simple-service 'offline-closure gc-root-service-type
                          (map (match-lambda
                                 ((drv . output) (gexp-input drv output)))
                               %items))
          ;; Its presence tells the installer that this is the offline ISO.
          (simple-service 'offline-data etc-service-type
                          `(("system-config-offline"
                             ,(file-union
                               "system-config-offline"
                               `(("references"
                                  ,(plain-file "references"
                                               (object->string %references)))
                                 ("provided" ,%provided-list))))))
          (operating-system-user-services %live-os))))
