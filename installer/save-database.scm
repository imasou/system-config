;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; Save Guix's database every minute, for install.sh.  Guix does not wait until
;;; its files are on the disk, so that after a power cut its database can name
;;; files that are missing or empty.  Every file that the saved copy names is on
;;; the disk: the copy only gets its name after a `sync'.
;;;
;;;   guix repl -- save-database.scm DATABASE COPY

(use-modules (ice-9 match)
             (sqlite3))

(define (save database copy)
  (define new (string-append copy ".new"))
  (when (file-exists? new)
    (delete-file new))
  (let ((db (sqlite-open database SQLITE_OPEN_READWRITE)))
    (sqlite-exec db "PRAGMA busy_timeout = 10000;")
    (sqlite-exec db (string-append "VACUUM INTO '" new "';"))
    (sqlite-close db))
  (sync)
  (rename-file new copy)
  (sync))

(match (command-line)
  ((_ database copy)
   (let loop ()
     ;; It can be busy: the next minute is soon enough.
     (catch #t
       (lambda () (save database copy))
       (const #f))
     (sleep 60)
     (loop))))
