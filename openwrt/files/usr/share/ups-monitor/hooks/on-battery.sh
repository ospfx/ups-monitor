#!/bin/sh
# SPDX-License-Identifier: MIT
# Default on-battery hook of luci-app-ups-monitor (installed on first install,
# never overwritten on upgrade).
#
# The event daemon runs this script when the UPS switched to battery power and
# stayed there for on_battery_delay seconds. It only logs by default: an
# automatic shutdown must stay a conscious, operator approved decision.
#
# Environment (provided by /usr/lib/ups-monitor/event-daemon.sh):
#   UPS_EVENT      on-battery
#   UPS_NAME       NUT UPS name
#   UPS_STATUS     raw ups.status, e.g. 'OB' or 'OB LB'
#   UPS_CHARGE     battery.charge in percent (may be empty)
#   UPS_RUNTIME    battery.runtime in seconds (may be empty)
#   UPS_EVENT_TIME local time of the event
#   UPS_EVENT_TEST 0 normal run, 1 test run
#
# Shut down a Linux host that is powered by this UPS (examples only, remove the
# leading '#' to activate):
#
#   # Dropbear ssh needs -y to accept an unknown host key. The private key is
#   # /etc/ups-monitor/id_ed25519 and must be in Dropbear format: generate it
#   # or upload it from the "SSH key" card in LuCI.
#   ssh -i /etc/ups-monitor/id_ed25519 -y root@192.168.1.10 'sync; poweroff'
#
# A safer variant only shuts the host down when the battery is really low:
#
#   case "$UPS_CHARGE" in
#   ''|*[!0-9]*) ;;
#   *) [ "$UPS_CHARGE" -le 30 ] && ssh -i /etc/ups-monitor/id_ed25519 -y \
#          root@192.168.1.10 'sync; poweroff' ;;
#   esac
#
# Windows host on the same LAN:
#
#   ssh -i /etc/ups-monitor/id_ed25519 -y administrator@192.168.1.20 \
#       'shutdown /s /f /t 0'
#
# Deep / forced shutdown is up to this script; the daemon only triggers hooks.
# Exit status 0 means success, non-zero and timeouts are recorded in
# /tmp/ups-monitor/events.jsonl.

logger -t ups-hook "on-battery: ups=$UPS_NAME status=$UPS_STATUS charge=$UPS_CHARGE runtime=$UPS_RUNTIME" 2>/dev/null || true
echo "on-battery: ups=$UPS_NAME status=$UPS_STATUS charge=$UPS_CHARGE runtime=$UPS_RUNTIME at $UPS_EVENT_TIME"

exit 0
