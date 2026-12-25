;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; The lists that installer/menu.scm offers, as one directory: time zones,
;;; keyboard layouts and locales.  Included in the live ISO by live.scm.

(use-modules (gnu packages base)                ;tzdata
             (gnu packages xorg)                ;xkeyboard-config, console-setup
             (gnu system locale)                ;glibc-supported-locales
             (guix gexp))

(file-union "installer-data"
            `(("zone.tab" ,(file-append tzdata "/share/zoneinfo/zone.tab"))
              ("xkb" ,(file-append xkeyboard-config "/share/X11/xkb"))
              ("ckbcomp" ,(file-append console-setup "/bin/ckbcomp"))
              ("locales.scm" ,(glibc-supported-locales))))
