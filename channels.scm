;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; Channels for system-config.  Use with:
;;;   guix pull -C channels.scm
;;;
;;; Each channel is pinned to a commit.  See "Updating" in README.md.

(list (channel
        (inherit %default-guix-channel)
        (commit "a0440f3422ce07055065c62d7de38ed5395bb960"))
      (channel
        (name 'nonguix)                 ;NVIDIA driver, Steam, linux, firmware
        (url "https://gitlab.com/nonguix/nonguix")
        (branch "master")
        (commit "b43c57d9bd65601f90ff7b990767c843cefb0f8a")
        (introduction
         (make-channel-introduction
          "897c1a470da759236cc11798f4e0a5f7d4d59fbc"
          (openpgp-fingerprint
           "2A39 3FFF 68F4 EF7A 3D29  12AF 6F51 20A0 22FB B2D5"))))
      ;; These two have no signatures to check; the commit fixes their content.
      (channel
        (name 'stream)                  ;compositor
        (url "https://github.com/imasou/stream")
        (branch "main")
        (commit "837e9e6f95cebb917276cdc948107d055916e561"))
      (channel
        (name 'glasses)                 ;window manager, WezTerm
        (url "https://github.com/imasou/glasses")
        (branch "main")
        (commit "901095054d0813f7e632e0ab5a57d2f01d8b1c5d")))
