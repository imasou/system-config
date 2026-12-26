;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; The channels that this one builds on, for working on this repository:
;;;   guix pull -C channels.scm
;;;
;;; Their pinned commits are in .guix-channel.

(use-modules (guix channels)
             ((guix utils) #:select (current-source-directory)))

((@@ (guix channels) channel-metadata-dependencies)
 ((@@ (guix channels) read-channel-metadata-from-source)
  (current-source-directory)))
