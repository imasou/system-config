;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; The Guix Home configuration that new users get, for the automated builds.

(use-modules (guix gexp)
             (praxis home))

(primitive-eval
 `(begin
    ,@(call-with-input-string (plain-file-content
                               (home-configuration-file #:desktop "glasses"
                                                        #:audio "pipewire"))
        (lambda (port)
          (let loop ((expressions '()))
            (let ((expression (read port)))
              (if (eof-object? expression)
                  (reverse expressions)
                  (loop (cons expression expressions)))))))))
