#!/bin/sh
# SPDX-License-Identifier: MIT
# Default on-lowbattery hook of luci-app-ups-monitor (installed on first
# install, never overwritten on upgrade).
#
# The event daemon runs this script at most once per outage when the UPS is on
# battery and reports LB or battery.charge <= low_battery_charge (after
# low_battery_delay). It only logs by default: a forced shutdown is a deep,
# user supervised action and stays the job of this script.
#
# Environment (provided by /usr/lib/ups-monitor/event-daemon.sh):
#   UPS_EVENT      on-lowbattery
#   UPS_NAME       NUT UPS name
#   UPS_STATUS     raw ups.status, e.g. 'OB LB'
#   UPS_CHARGE     battery.charge in percent (may be empty)
#   UPS_RUNTIME    battery.runtime in seconds (may be empty)
#   UPS_EVENT_TIME local time of the event
#   UPS_EVENT_TEST 0 normal run, 1 test run
#
# Force a Linux host off (example only, remove the leading '#'). 'poweroff -f'
# skips the init system, 'sync' first flushes the filesystems:
#
#   ssh -i /etc/ups-monitor/id_ed25519 -y root@192.168.1.10 'sync; poweroff -f'
#
# Force a Windows host off:
#
#   ssh -i /etc/ups-monitor/id_ed25519 -y administrator@192.168.1.20 \
#       'shutdown /s /f /t 0'
#
# Both commands need the Dropbear format private key at
# /etc/ups-monitor/id_ed25519 (generate or upload it from the "SSH key" card).
# Deep / forced shutdown is up to this script; the daemon only triggers hooks.

logger -t ups-hook "on-lowbattery: ups=$UPS_NAME status=$UPS_STATUS charge=$UPS_CHARGE" 2>/dev/null || true
echo "on-lowbattery: ups=$UPS_NAME status=$UPS_STATUS charge=$UPS_CHARGE runtime=$UPS_RUNTIME at $UPS_EVENT_TIME"

exit 0
