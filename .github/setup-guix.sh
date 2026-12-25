#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Install Guix on a GitHub-hosted Ubuntu runner and start its daemon.  Uses
# the binary release; `guix pull' then moves to the channels in channels.scm.

set -euo pipefail

VERSION=1.5.0
SHA256=aa41025489c5061543e9c48873eaa829b900b2da75d40f9648913622f5f47817
SERVERS="https://bordeaux.guix.gnu.org https://ci.guix.gnu.org https://substitutes.nonguix.org"

# The builds need more disk than the runner has free: drop unused toolchains.
sudo rm -rf /usr/local/lib/android /usr/share/dotnet /usr/share/swift \
  /opt/ghc /usr/local/.ghcup /opt/hostedtoolcache

tarball=$(mktemp -d)/guix.tar.xz
# ftpmirror redirects to a nearby mirror, which may be broken: fall back to the
# main server.
for url in https://ftpmirror.gnu.org https://ftp.gnu.org/gnu; do
  curl -fsSL --retry 2 --retry-all-errors --connect-timeout 30 -o "$tarball" \
    "$url/guix/guix-binary-$VERSION.x86_64-linux.tar.xz" && break
done
echo "$SHA256  $tarball" | sha256sum --check
sudo tar --warning=no-timestamp -C / -xf "$tarball" ./gnu ./var/guix
rm "$tarball"

current=/var/guix/profiles/per-user/root/current-guix
sudo groupadd --system guixbuild
for i in $(seq -w 1 10); do
  sudo useradd --system --no-create-home --home-dir /var/empty \
    --shell /usr/sbin/nologin --gid guixbuild --groups guixbuild "guixbuilder$i"
done

# Substitute servers: Guix's own, and nonguix (same key as %nonguix-keys).
for server in bordeaux.guix.gnu.org ci.guix.gnu.org; do
  sudo "$current/bin/guix" archive --authorize < "$current/share/guix/$server.pub"
done
sudo "$current/bin/guix" archive --authorize <<'KEY'
(public-key
 (ecc
  (curve Ed25519)
  (q #C1FD53E5D4CE971933EC50C9F307AE2171A2D3B52C804642A7A35F84F3A4EA98#)))
KEY
# Signs the archive that passes the pulled Guix between jobs.
sudo "$current/bin/guix" archive --generate-key

# Leave out a server that is silent: the daemon would wait for it forever.  Any
# answer about a package that does not exist will do.
working=
for server in $SERVERS; do
  if curl -s --retry 2 --retry-all-errors --max-time 30 -o /dev/null \
    "$server/00000000000000000000000000000000.narinfo"; then
    working+="$server "
  else
    echo "::warning::$server does not answer; going on without it"
  fi
done

sudo systemd-run --unit=guix-daemon \
  "$current/bin/guix-daemon" --build-users-group=guixbuild --max-jobs=2 \
  "--substitute-urls=$working"
sudo ln -s "$current/bin/guix" /usr/local/bin/guix
until [[ -S /var/guix/daemon-socket/socket ]]; do sleep 1; done
guix --version | head -1
df -h /
