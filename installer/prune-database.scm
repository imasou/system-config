;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; Remove the store items without a file from Guix's database, and those that
;;; refer to them, for install.sh.  The database starts as a copy of the one of the
;;; live system.  That also names what was added since the live system started,
;;; such as the derivations of the check before the installation.  Those files are
;;; in RAM, and gone after a restart.  The daemon must not run.
;;;
;;;   guix repl -- prune-database.scm DATABASE

(use-modules (ice-9 match)
             (sqlite3))

(match (command-line)
  ((_ database)
   (let ((db (sqlite-open database SQLITE_OPEN_READWRITE)))
     (define (paths)
       (let* ((statement (sqlite-prepare db "SELECT id, path FROM ValidPaths;"))
              (rows (sqlite-fold cons '() statement)))
         (sqlite-finalize statement)
         rows))
     (define total (length (paths)))
     (sqlite-exec db "BEGIN;")
     (sqlite-exec db "CREATE TEMP TABLE Gone (id INTEGER PRIMARY KEY);")
     (let ((insert (sqlite-prepare db "INSERT INTO Gone VALUES (?);")))
       (for-each (match-lambda
                   (#(id path)
                    (unless (false-if-exception (lstat path))
                      (sqlite-reset insert)
                      (sqlite-bind insert 1 id)
                      (sqlite-step insert))))
                 (paths))
       (sqlite-finalize insert))
     (sqlite-exec db "
WITH RECURSIVE Users(id) AS (
  SELECT id FROM Gone
  UNION SELECT Refs.referrer FROM Refs JOIN Users ON Refs.reference = Users.id)
INSERT OR IGNORE INTO Gone SELECT id FROM Users;
DELETE FROM Refs WHERE referrer IN (SELECT id FROM Gone);
DELETE FROM DerivationOutputs WHERE drv IN (SELECT id FROM Gone);
DELETE FROM ValidPaths WHERE id IN (SELECT id FROM Gone);
COMMIT;")
     (format #t "Kept ~a of ~a store items.~%" (length (paths)) total)
     (sqlite-close db))))
