#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (C) 2026 ospfx
#
# Wake-on-LAN helper of luci-app-ups-monitor.
#
# Sends a magic packet to <MAC> through [interface] (default br-lan). Called by
# the on-line hook example to wake a NAS/server after mains power is back.
#
# Requires the etherwake package (the luci-app-ups-monitor package depends on
# it). OpenWrt does not ship ether-wake/etherwake by default.
#
# Usage: wol.sh <MAC> [interface]
#
# Exit codes:
#   0    at least one magic packet was accepted by etherwake
#   1    etherwake failed for every attempt
#   2    invalid MAC address or interface name
#   127  etherwake is not installed

logger -t ups-wol "$*" 2>/dev/null || true

if [ "$#" -lt 1 ] || [ -z "$1" ]; then
	echo "Usage: $0 <MAC> [interface]" >&2
	exit 2
fi

MAC="$(printf '%s' "$1" | tr 'A-Z' 'a-z' | tr '-' ':')"

case "$MAC" in
[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]) ;;
*)
	echo "wol.sh: invalid MAC address '$1' (expected aa:bb:cc:dd:ee:ff)" >&2
	logger -t ups-wol "invalid MAC address '$1'" 2>/dev/null || true
	exit 2
	;;
esac

if [ "$#" -ge 2 ] && [ -n "$2" ]; then
	IFACE="$2"
else
	IFACE="br-lan"
fi

case "$IFACE" in
*[!A-Za-z0-9_.:-]*)
	echo "wol.sh: invalid interface name '$IFACE'" >&2
	logger -t ups-wol "invalid interface name '$IFACE'" 2>/dev/null || true
	exit 2
	;;
esac

if ! command -v etherwake >/dev/null 2>&1; then
	MSG="etherwake is not installed; install the etherwake package (opkg install etherwake / apk add etherwake)"
	echo "wol.sh: $MSG" >&2
	logger -t ups-wol "$MSG" 2>/dev/null || true
	exit 127
fi

sent=0
attempt=1

while [ "$attempt" -le 3 ]; do
	if etherwake -i "$IFACE" "$MAC" >/dev/null 2>&1; then
		sent=$((sent + 1))
	fi

	# Small gap between the three magic packets; BusyBox sleep accepts
	# fractions on OpenWrt, a plain 1 on unusual shells is good enough.
	if [ "$attempt" -lt 3 ]; then
		sleep 0.2 2>/dev/null || sleep 1
	fi

	attempt=$((attempt + 1))
done

if [ "$sent" -lt 1 ]; then
	MSG="failed to send a magic packet to $MAC via $IFACE (etherwake failed 3 times)"
	echo "wol.sh: $MSG" >&2
	logger -t ups-wol "$MSG" 2>/dev/null || true
	exit 1
fi

logger -t ups-wol "sent Wake-on-LAN to $MAC via $IFACE ($sent/3 attempts accepted)" 2>/dev/null || true
exit 0
