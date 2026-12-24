;; Identifiers of the system partitions, read by configuration.scm.  The
;; installer writes this file; these values are placeholders.
((luks . "12345678-1234-1234-1234-123456789abc") ;or #f without encryption
 (root . "12345678-1234-1234-1234-123456789abc") ;used without encryption
 (root-type . "ext4")                            ;or "btrfs"
 (esp . "ABCD-1234")
 (home-pool? . #t)                               ;is /home on the pool "ssd"?
 (storage-pool? . #t)                            ;is there a pool "storage"?
 (removable? . #t))                              ;is this the only system?
