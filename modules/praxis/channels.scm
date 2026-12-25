;;; SPDX-License-Identifier: GPL-3.0-or-later

(define-module (praxis channels)
  #:use-module (guix channels)
  #:export (%praxis-channel))

;; It brings all other channels, official Guix included, at the commits in its
;; .guix-channel file.
(define %praxis-channel
  (channel
    (name 'praxis)
    (url "https://github.com/imasou/system-config")
    (branch "main")))
