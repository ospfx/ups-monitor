#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (C) 2026 ospfx
#
# Convert /etc/config/nut_server into the NUT run-time configuration files
# below /var/etc/nut.
#
# This mirrors the UCI schema used by the stock OpenWrt/ImmortalWrt
# nut-server init script, which regenerates these files on every service
# start/reload:
#
#   config driver '<name>'   -> ups.conf section
#   config listen_address    -> upsd.conf LISTEN
#   config user '<name>'     -> upsd.users section
#   config upsd 'upsd'       -> upsd.conf global settings and runas
#   config driver_global     -> ups.conf global driver settings
#
# Sections of type 'disabled_driver' are skipped; this is how the LuCI page
# disables a UPS without losing its settings.

set -e

UPS_CONF="/var/etc/nut/ups.conf"
UPSD_CONF="/var/etc/nut/upsd.conf"
UPSD_USERS="/var/etc/nut/upsd.users"
NUT_CONF="/var/etc/nut/nut.conf"

uci_get() {
	uci -q get "$1" 2>/dev/null || true
}

write_header() {
	printf '%s\n' "# Config file automatically generated from UCI config" > "$1"
}

if ! uci -q show nut_server >/dev/null 2>&1; then
	echo "nut_server configuration not found" >&2
	exit 1
fi

mkdir -p /var/etc/nut

# NUT user (and group) that the driver/upsd processes run as.
runas="$(uci_get nut_server.upsd.runas)"
[ -n "$runas" ] || runas="nut"
conf_group="$(id -gn "$runas" 2>/dev/null)" || conf_group="nut"

write_header "$UPS_CONF"
write_header "$UPSD_CONF"
write_header "$UPSD_USERS"

# Iterate over section declarations ("nut_server.<section>=<type>"). Option
# lines ("nut_server.<section>.<option>=...") are read on demand below.
uci -q show nut_server 2>/dev/null | while IFS='=' read -r uci_key section_type; do
	section="$(printf '%s' "$uci_key" | cut -d. -f2-)"

	case "$section" in
	*.*)
		# Option line, handled by the section branches below.
		continue
		;;
	esac

	case "$section_type" in
	driver)
		driver="$(uci_get "nut_server.$section.driver")"
		[ -n "$driver" ] || driver="usbhid-ups"
		port="$(uci_get "nut_server.$section.port")"
		[ -n "$port" ] || port="auto"
		desc="$(uci_get "nut_server.$section.desc")"

		printf '\n[%s]\n' "$section" >> "$UPS_CONF"
		printf '    driver = %s\n' "$driver" >> "$UPS_CONF"
		printf '    port = %s\n' "$port" >> "$UPS_CONF"
		if [ -n "$desc" ]; then
			printf '    desc = "%s"\n' "$desc" >> "$UPS_CONF"
		fi

		for option in vendorid productid serial bus cable; do
			value="$(uci_get "nut_server.$section.$option")"
			if [ -n "$value" ]; then
				printf '    %s = %s\n' "$option" "$value" >> "$UPS_CONF"
			fi
		done
		;;
	listen_address)
		address="$(uci_get "nut_server.$section.address")"
		[ -n "$address" ] || address="::1"
		port="$(uci_get "nut_server.$section.port")"
		if [ -n "$port" ]; then
			printf 'LISTEN %s %s\n' "$address" "$port" >> "$UPSD_CONF"
		else
			printf 'LISTEN %s\n' "$address" >> "$UPSD_CONF"
		fi
		;;
	user)
		username="$(uci_get "nut_server.$section.username")"
		[ -n "$username" ] || username="$section"
		password="$(uci_get "nut_server.$section.password")"
		actions="$(uci_get "nut_server.$section.actions")"
		instcmds="$(uci_get "nut_server.$section.instcmd")"
		upsmon="$(uci_get "nut_server.$section.upsmon")"

		printf '\n[%s]\n' "$username" >> "$UPSD_USERS"
		if [ -n "$password" ]; then
			printf '  password = %s\n' "$password" >> "$UPSD_USERS"
		fi

		for action in $actions; do
			printf '  actions = %s\n' "$action" >> "$UPSD_USERS"
		done

		for instcmd in $instcmds; do
			printf '  instcmds = %s\n' "$instcmd" >> "$UPSD_USERS"
		done

		if [ -n "$upsmon" ]; then
			printf '  upsmon %s\n' "$upsmon" >> "$UPSD_USERS"
		fi
		;;
	upsd)
		maxage="$(uci_get "nut_server.$section.maxage")"
		if [ -n "$maxage" ]; then
			printf 'MAXAGE %s\n' "$maxage" >> "$UPSD_CONF"
		fi

		statepath="$(uci_get "nut_server.$section.statepath")"
		[ -n "$statepath" ] || statepath="/var/run/nut"
		printf 'STATEPATH %s\n' "$statepath" >> "$UPSD_CONF"

		maxconn="$(uci_get "nut_server.$section.maxconn")"
		if [ -n "$maxconn" ]; then
			printf 'MAXCONN %s\n' "$maxconn" >> "$UPSD_CONF"
		fi

		for option in certfile certpath certident certrequest debug_min; do
			value="$(uci_get "nut_server.$section.$option")"
			if [ -n "$value" ]; then
				# NUT upsd.conf keywords are upper case.
				printf '%s %s\n' "$(printf '%s' "$option" | tr 'a-z' 'A-Z')" "$value" >> "$UPSD_CONF"
			fi
		done
		;;
	driver_global)
		for option in chroot maxstartdelay maxretry retrydelay pollinterval synchronous; do
			value="$(uci_get "nut_server.$section.$option")"
			if [ -n "$value" ]; then
				printf '%s = %s\n' "$option" "$value" >> "$UPS_CONF"
			fi
		done
		printf '\n' >> "$UPS_CONF"
		;;
	esac
done

# Restrict permissions: upsd.users contains passwords.
chgrp "$conf_group" "$UPS_CONF" "$UPSD_CONF" "$UPSD_USERS" 2>/dev/null || true
chmod 644 "$UPS_CONF" 2>/dev/null || true
chmod 640 "$UPSD_CONF" "$UPSD_USERS" 2>/dev/null || true

# Make sure NUT runs in netserver mode (do not clobber an existing mode).
if [ ! -s "$NUT_CONF" ] || grep -q '^MODE=none' "$NUT_CONF" 2>/dev/null; then
	printf 'MODE=netserver\n' > "$NUT_CONF"
fi

echo "NUT configuration files generated successfully"
