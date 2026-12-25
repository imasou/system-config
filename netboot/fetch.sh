# SPDX-License-Identifier: GPL-3.0-or-later
#
# Runs in the initrd of the netboot ISO, with BusyBox, before the root file
# system is mounted: connects to the network, downloads the live ISO to RAM and
# attaches it to /dev/loop0.  Does not return before that has worked.
# Kernel arguments:
#
#   netboot.url=URL[,URL...]   the live ISO, or its parts in order
#   netboot.sha256=HASH        of the whole live ISO
#
# Without netboot.url, it asks for the address.  Usage:
#
#   sh fetch.sh DHCP-SCRIPT
#
# shellcheck shell=dash disable=SC2013

DHCP_SCRIPT=$1
DIRECTORY=/live
ISO=$DIRECTORY/live.iso

# The value of kernel argument $1.
argument() {
  local word
  for word in $(cat /proc/cmdline); do
    case $word in "$1"=*) echo "${word#*=}"; return ;; esac
  done
}

interfaces() {
  local path
  for path in /sys/class/net/*; do
    # Only real devices: no loopback or tunnels.
    [ ! -e "$path/device" ] || echo "${path##*/}"
  done
}

# Get an address on the first interface that has a cable and a DHCP server.
connect() {
  local interface
  echo "Looking for a wired network..."
  for _ in 1 2 3 4 5 6; do
    for interface in $(interfaces); do ip link set "$interface" up; done
    sleep 5                             # the link takes a few seconds
    for interface in $(interfaces); do
      [ "$(cat "/sys/class/net/$interface/carrier" 2>/dev/null)" = 1 ] || continue
      echo "Asking for an address on $interface..."
      ! udhcpc -i "$interface" -n -q -t 5 -T 2 -s "$DHCP_SCRIPT" || return 0
    done
  done
  echo "Found no wired network.  Network devices: $(interfaces | tr '\n' ' ')"
  return 1
}

# Leave the interfaces as the live system expects them.
disconnect() {
  local interface
  for interface in $(interfaces); do
    ip addr flush dev "$interface"
    ip link set "$interface" down
  done
}

# Download the comma-separated URLs in $1 into one file.
download() {
  local url
  rm -f "$ISO"
  for url in $(echo "$1" | tr , ' '); do
    echo "Downloading $url"
    # The checksum below proves the content.  Certificates would add nothing,
    # and fail on computers with a wrong clock.
    curl --fail --location --insecure --progress-bar --connect-timeout 30 \
      --speed-limit 1000 --speed-time 60 "$url" >> "$ISO" || return 1
  done
}

verify() {
  echo "Checking the download..."
  [ "$(sha256sum "$ISO" | cut -d ' ' -f 1)" = "$(argument netboot.sha256)" ] \
    || { echo "The download is damaged, or not the ISO this image was made for."
         return 1; }
}

attempt() {
  local urls=$1
  connect || return 1
  while [ -z "$urls" ]; do
    printf 'Address of the live ISO (http://...): '
    read -r urls
    # Keys that were pressed too early for the boot menu also end up here.
    case $urls in http://*|https://*) ;; *) urls='' ;; esac
  done
  download "$urls" && verify
}

mkdir -p "$DIRECTORY" /etc
# The live system needs some memory besides the ISO.
mount -t tmpfs -o size=75% none "$DIRECTORY"
until attempt "$(argument netboot.url)"; do
  echo "That did not work.  Press Enter to try again."
  read -r _
done
disconnect
losetup -r /dev/loop0 "$ISO"
