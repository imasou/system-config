;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; Check that a substitute server answers:
;;;   guix repl -- check-server.scm URL

(use-modules (guix http-client)
             (guix ui)
             (ice-9 match)
             (web uri))

(match (command-line)
  ((_ url)
   (let ((works? (catch #t
                   (lambda ()
                     (call-with-values
                         (lambda ()
                           (http-fetch (string->uri
                                        (string-append url "/nix-cache-info"))
                                       #:timeout 20))
                       (lambda (port . _) (close-port port) #t)))
                   (const #f))))
     (format #t "~a: ~a~%" url (if works? "works" "no answer"))
     (exit works?))))
