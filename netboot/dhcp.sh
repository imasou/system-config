# SPDX-License-Identifier: GPL-3.0-or-later
#
# Applies what udhcpc, the DHCP client of BusyBox, has received.
# shellcheck shell=sh disable=SC2154  # udhcpc sets the variables

case $1 in
  deconfig)
    ip addr flush dev "$interface"
    ;;
  bound | renew)
    ip addr add "$ip/${mask:-24}" dev "$interface"
    for gateway in $router; do
      # The gateway may be outside the subnet.
      ip route add "$gateway" dev "$interface" 2>/dev/null
      ip route add default via "$gateway" dev "$interface" && break
    done
    for server in $dns; do echo "nameserver $server"; done > /etc/resolv.conf
    ;;
esac
