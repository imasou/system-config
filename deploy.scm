;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; Remote deployment of configuration.scm.  From this directory, run:
;;;   guix deploy deploy.scm
;;;
;;; The remote user needs passwordless sudo, or use "root".

(use-modules (gnu machine)
             (gnu machine ssh))

(list (machine
        (operating-system (load "configuration.scm"))
        (environment managed-host-environment-type)
        (configuration
         (machine-ssh-configuration
           (host-name "guix-desktop")
           (system "x86_64-linux")
           (user "REPLACE-ME")
           ;; From `ssh-keyscan guix-desktop'.
           (host-key "ssh-ed25519 REPLACE-ME")))))
