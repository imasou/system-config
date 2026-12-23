;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; Clone the Guix channel into Guix's checkout cache, at the commit in the
;;; given channels file.  The live ISO needs this checkout.  Use with:
;;;   guix repl -- fetch-guix-checkout.scm CHANNELS-FILE

(use-modules (guix channels)
             (guix git)
             (ice-9 match)
             (srfi srfi-1))

(match (command-line)
  ((_ file)
   (let ((guix (find guix-channel? (primitive-load file))))
     (update-cached-checkout (channel-url guix)
                             #:ref `(commit . ,(channel-commit guix))))))
