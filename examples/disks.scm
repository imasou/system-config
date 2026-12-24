;; Identifiers of the system partitions, read by configuration.scm.  The
;; installer writes this file; these values are placeholders.
((luks . "12345678-1234-1234-1234-123456789abc") ;from `cryptsetup luksUUID'
 (esp . "ABCD-1234"))                            ;from `blkid'
