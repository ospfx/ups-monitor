#!/bin/sh
# SPDX-License-Identifier: MIT
# Default on-line hook of luci-app-ups-monitor (installed on first install,
# never overwritten on upgrade).
#
# The event daemon runs this script when mains power is back and stayed back
# for on_line_delay seconds. It only logs by default.
#
# Environment (provided by /usr/lib/ups-monitor/event-daemon.sh):
#   UPS_EVENT      on-line
#   UPS_NAME       NUT UPS name
#   UPS_STATUS     raw ups.status, e.g. 'OL'
#   UPS_CHARGE     battery.charge in percent (may be empty)
#   UPS_RUNTIME    battery.runtime in seconds (may be empty)
#   UPS_EVENT_TIME local time of the event
#   UPS_EVENT_TEST 0 normal run, 1 test run
#
# Wake a NAS / server after the outage (examples only, remove the leading '#'):
#
#   /usr/lib/ups-monitor/wol.sh 00:11:22:33:44:55 br-lan
#   /usr/lib/ups-monitor/wol.sh aa:bb:cc:dd:ee:ff
#
# The helper validates the MAC address, sends the magic packet three times
# with etherwake and logs the result. Requires the etherwake package (pulled in
# by luci-app-ups-monitor).
#
# Deep / forced shutdown is up to the on-battery and on-lowbattery hooks; this
# daemon only triggers hooks.

logger -t ups-hook "on-line: ups=$UPS_NAME status=$UPS_STATUS charge=$UPS_CHARGE" 2>/dev/null || true
echo "on-line: ups=$UPS_NAME status=$UPS_STATUS charge=$UPS_CHARGE at $UPS_EVENT_TIME"

exit 0
