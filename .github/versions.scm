;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; Print the versions of the main packages as one line of JSON, for the build
;;; summary.  Use with:
;;;   guix repl -- versions.scm

(use-modules (gnu packages file-systems)        ;zfs
             (guix packages)
             (nongnu packages linux)            ;linux-lts
             (nongnu packages nvidia))          ;nvda

(format #t "{\"Linux\": ~s, \"ZFS\": ~s, \"NVIDIA driver\": ~s}~%"
        (package-version linux-lts)
        (package-version zfs)
        (package-version nvda))
