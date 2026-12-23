#!/usr/bin/env bash
# Checks install.sh's fill_config on a copy of configuration.scm.
set -euo pipefail
cd "$(dirname "$0")/.."
source ./install.sh
tmp=$(mktemp); trap 'rm -f "$tmp"' EXIT
cp configuration.scm "$tmp"
fill_config "$tmp" 12345678-1234-1234-1234-123456789abc ABCD-1234 alice myhost America/New_York
for want in '(uuid "12345678-1234-1234-1234-123456789abc")' '(uuid "ABCD-1234" '"'"'fat)' '(name "alice")' '(host-name "myhost")' '(timezone "America/New_York")'; do
  grep -qF "$want" "$tmp" || { echo "FAIL: missing $want"; exit 1; }
done
# Read `#~' and `#$' without needing Guix.
guile -c "(for-each (lambda (c) (read-hash-extend c (lambda (c p) (read p)))) (list #\\~ #\\$)) (call-with-input-file \"$tmp\" (lambda (p) (let loop () (unless (eof-object? (read p)) (loop)))))"
echo "fill-config: OK"
