;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; Check that a substitute server answers:
;;;   guix repl -- check-server.scm URL
;;; Run it with a time limit, because a server may accept the connection and then
;;; stay silent.

(use-modules (guix http-client)
             (guix ui)
             (ice-9 match)
             (srfi srfi-34)
             (web uri))

;; Ask for a package that does not exist.  A server can still hand out its static
;; pages, such as /nix-cache-info, when it no longer answers about packages.
(define %path "/00000000000000000000000000000000.narinfo")

(match (command-line)
  ((_ url)
   (let ((works? (catch #t
                   (lambda ()
                     (guard (c ((http-get-error? c)
                                (= 404 (http-get-error-code c))))
                       (call-with-values
                           (lambda ()
                             (http-fetch (string->uri (string-append url %path))
                                         #:timeout 20))
                         (lambda (port . _) (close-port port) #t))))
                   (const #f))))
     (format #t "~a: ~a~%" url (if works? "works" "no answer"))
     (exit works?))))
