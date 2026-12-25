;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;
;;; Netboot ISO: only the kernel and an initrd, which downloads the live ISO of
;;; live.scm to RAM and starts it.  It accepts no other live ISO than the one
;;; built from the same files.  Build it like live.scm, with:
;;;
;;;   NETBOOT_URL=https://example.org/live.iso guix build -f netboot.scm
;;;
;;; NETBOOT_URL may list the parts of a split ISO, separated by commas.  Without
;;; it, the ISO asks for the address when it starts.

(use-modules (gnu)
             (gnu image)
             (gnu packages bootloaders)         ;grub-hybrid
             (gnu packages base)                ;coreutils
             (gnu packages busybox)
             (gnu packages cdrom)               ;xorriso
             (gnu packages curl)
             (gnu packages mtools)
             (gnu system file-systems)
             (gnu system image)
             (gnu system linux-initrd)
             (guix utils)
             (nongnu packages linux))

(define live-os
  (load (string-append (current-source-directory) "/live.scm")))

(define live-image
  (image-with-os iso9660-image live-os))

(define live-iso
  (system-image live-image))

;; The system on the live ISO, which differs in its file systems.
(define live-os*
  (operating-system-for-image live-image))

;; Wired network cards, USB adapters and phones that share their connection.
(define %network-modules
  '("e1000" "e1000e" "igb" "igc" "ixgbe" "i40e" "ice"
    "r8169" "realtek" "8139cp" "8139too"
    "atlantic" "alx" "atl1c" "atl1e" "tg3" "bnx2" "bnxt_en" "sky2" "forcedeth"
    "mlx4_en" "mlx5_core"
    "virtio_net" "vmxnet3" "hv_netvsc"
    "r8152" "ax88179_178a" "asix" "aqc111" "smsc75xx" "smsc95xx"
    "cdc_ether" "cdc_ncm" "rndis_host" "ipheth"))

;; Firmware for them.  The kernel finds it through a kernel argument, before the
;; initrd has started.
(define network-firmware
  (computed-file
   "network-firmware"
   (with-imported-modules '((guix build utils))
     #~(begin
         (use-modules (guix build utils))
         (for-each (lambda (directory)
                     (copy-recursively
                      (string-append #$linux-firmware "/lib/firmware/" directory)
                      (string-append #$output "/" directory)
                      #:follow-symlinks? #t))
                   '("rtl_nic" "tigon" "bnx2"))))))

;; The initrd stops if one of its modules finds no hardware, as some of these do.
;; So load them apart, and ignore failures.
(define network-module-directory
  ((@@ (gnu system linux-initrd) flat-linux-module-directory)
   (operating-system-kernel live-os) %network-modules))

(define fetch-live-iso
  #~(begin
      (for-each (lambda (module)
                  (catch #t
                    (lambda ()
                      ((@ (gnu build linux-modules)
                          load-linux-modules-from-directory)
                       (list module) #$network-module-directory))
                    (const #f)))
                '#$%network-modules)
      (setenv "PATH" (string-append #$busybox "/bin:" #$busybox "/sbin:"
                                    #$curl-minimal "/bin"))
      (zero? (system* "sh" #$(local-file "netboot/fetch.sh")
                      #$(program-file
                         "netboot-dhcp"
                         #~(apply execl #$(file-append busybox "/bin/sh") "sh"
                                  #$(local-file "netboot/dhcp.sh")
                                  (cdr (command-line))))))))

(define netboot-initrd
  (let ((root (file-system
                (device "/dev/loop0")
                (mount-point "/")
                (type "iso9660"))))
    (raw-initrd (list root)
                #:linux (operating-system-kernel live-os)
                #:linux-modules
                `(,@(operating-system-initrd-modules live-os)
                  ,@(file-system-modules (list root))
                  "loop" "overlay")
                #:helper-packages (list network-firmware)
                #:pre-mount fetch-live-iso
                #:volatile-root? #t)))

;; The live system's own arguments, without the device of its root file system.
(define kernel-arguments
  (operating-system-kernel-arguments live-os* "/dev/loop0"))

(computed-file
 "netboot.iso"
 (with-imported-modules '((guix build utils))
   #~(begin
       (use-modules (guix build utils)
                    (ice-9 popen)
                    (ice-9 rdelim))

       (define hash
         (let* ((pipe (open-pipe* OPEN_READ #+(file-append coreutils "/bin/sha256sum")
                                  #+live-iso))
                (line (read-line pipe)))
           (unless (zero? (close-pipe pipe))
             (error "sha256sum failed"))
           (car (string-split line #\space))))

       (define (entry title . arguments)
         (format #f "\
menuentry \"~a\" {
  linux /boot/bzImage ~{~a ~}
  initrd /boot/initrd
}
" title
                 (append (list #$@kernel-arguments
                               (string-append "firmware_class.path="
                                              #$network-firmware)
                               (string-append "netboot.sha256=" hash))
                         arguments)))

       (define url #$(getenv "NETBOOT_URL"))

       (mkdir-p "root/boot/grub")
       (copy-file #$(file-append (operating-system-kernel live-os) "/bzImage")
                  "root/boot/bzImage")
       (copy-file #$netboot-initrd "root/boot/initrd")
       (call-with-output-file "root/boot/grub/grub.cfg"
         (lambda (port)
           (display "set timeout=5\n" port)
           (when url
             (display (entry "Load the Guix installer from the network"
                             (string-append "netboot.url=" url))
                      port))
           (display (entry "Load the Guix installer from an address you type")
                    port)))

       (setenv "SOURCE_DATE_EPOCH" "315532800") ;1980, the start of time for FAT
       (setenv "GRUB_FAT_SERIAL_NUMBER" "77777777")
       (setenv "PATH" (string-append #+mtools "/bin:" #+xorriso "/bin"))
       (invoke #+(file-append grub-hybrid "/bin/grub-mkrescue")
               "-o" #$output "root"
               "--" "-volume_date" "all_file_dates" "=1"
               "-volid" "GUIX_NETBOOT")))
 #:options '(#:local-build? #t #:substitutable? #f))
