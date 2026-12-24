;; Answers of install.sh, read by configuration.scm.  The installer writes this
;; file; to configure a machine by hand, copy it to ../settings.scm and edit it.
((host-name . "guix-desktop")
 (timezone . "Europe/Berlin")
 (locale . "en_US.utf8")
 (keyboard-layout "us")                 ;layout, and optionally a variant
 (users ((name . "user")
         (comment . "")
         (admin? . #t))))
