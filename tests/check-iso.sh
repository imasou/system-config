#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Fail if an ISO contains files that may not be shared: the ZFS kernel module and
# what is built with it, the NVIDIA driver, or Steam.  Usage:
#
#   tests/check-iso.sh ISO

set -euo pipefail

files=$(mktemp)
trap 'rm "$files"' EXIT
xorriso -indev "$1" -find / -exec echo 2>/dev/null | tr -d "'" > "$files"
[[ $(wc -l < "$files") -gt 100 ]] || { echo "cannot read $1" >&2; exit 1; }

# Source code of ZFS is fine: it is the binaries that nobody agrees on.  NVIDIA
# publishes some parts under free licences: the source code of the open kernel
# module (GPL-2 or MIT) and the EGL platform libraries (MIT).
if grep -E \
  -e '^/gnu/store/[^/]*-(zfs|nvidia-(driver|module|firmware)|nvda|steam)[^/]*$' \
  -e '/(zfs|spl|nvidia(-modeset|-drm|-uvm|-peermem)?)\.ko' \
  -e '/lib(nvidia-|cuda\.so|GLX_nvidia|EGL_nvidia)' \
  -e 'NVIDIA-Linux-[^/]*\.run$' "$files" |
  grep -vE \
    -e '^/gnu/store/[^/]*-zfs-([0-9.]+\.tar\.[a-z]+|warning\.sh)$' \
    -e '^/gnu/store/[^/]*-nvidia-module-open-[0-9.]+-checkout$' \
    -e '^/gnu/store/[^/]*-egl-(gbm|wayland|x11)-[0-9.]+/lib/libnvidia-egl-'; then
  echo "error: $1 contains the files above, which may not be shared" >&2
  exit 1
fi
echo "$1: $(wc -l < "$files") files, none restricted"
