;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; Put the pinned commit of each channel into Guix's checkout cache, without
;;; its history.  Guix itself would clone the whole history, which often times
;;; out on Codeberg.  Use with:
;;;   guix repl -- fetch-channels.scm CHANNELS-FILE

(use-modules (guix build utils)
             (guix channels)
             (guix git)
             (ice-9 match))

(define* (invoke/retry command #:key (attempts 6) (delay 15))
  "Run COMMAND, a list, up to ATTEMPTS times, waiting longer each time."
  (unless (zero? (apply system* command))
    (when (= attempts 1)
      (error "command failed" command))
    (sleep delay)
    (invoke/retry command #:attempts (- attempts 1) #:delay (* 2 delay))))

(define (fetch-channel channel)
  (let* ((url (channel-url channel))
         (commit (channel-commit channel))
         (directory (url-cache-directory url)))
    (format #t "fetching ~a ~a~%" url commit)
    (mkdir-p directory)
    (with-directory-excursion directory
      (invoke "git" "init" "--quiet")
      (invoke "git" "remote" "add" "origin" url)
      (invoke/retry `("git" "fetch" "--quiet" "--depth=1" "origin" ,commit))
      (invoke "git" "checkout" "--quiet" "--detach" commit))))

(match (command-line)
  ((_ file)
   (for-each fetch-channel (primitive-load (canonicalize-path file)))))
