;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; Channels for system-config.  Use with:
;;;   guix pull -C channels.scm --disable-authentication

(list (channel
        (name 'guix)
        ;; Fork carrying ZFS root support (codeberg.org/guix/guix PR #8346).
        ;; Its commits are not signed by Guix's keyring, hence
        ;; --disable-authentication.  Switch back to %default-guix-channel
        ;; once that PR is merged.
        (url "https://codeberg.org/hako/guix.git")
        (branch "trunk"))
      (channel
        (name 'nonguix)                 ;NVIDIA driver, Steam, linux, firmware
        (url "https://gitlab.com/nonguix/nonguix")
        (branch "master")
        (introduction
         (make-channel-introduction
          "897c1a470da759236cc11798f4e0a5f7d4d59fbc"
          (openpgp-fingerprint
           "2A39 3FFF 68F4 EF7A 3D29  12AF 6F51 20A0 22FB B2D5"))))
      (channel
        (name 'rosenthal)               ;limine bootloader, CachyOS kernels
        (url "https://codeberg.org/hako/rosenthal.git")
        (branch "trunk")
        (introduction
         (make-channel-introduction
          "7677db76330121a901604dfbad19077893865f35"
          (openpgp-fingerprint
           "13E7 6CD6 E649 C28C 3385  4DF5 5E5A A665 6149 17F7")))))
