#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (C) 2026 ospfx
#
# Unit tests for /usr/lib/ups-monitor/event-daemon.sh.
#
# The daemon is tested with fake upsc / uci / logger binaries and fake hook
# scripts, so no real UPS, NUT daemon, SSH command or Wake-on-LAN packet is
# involved. The fake clock (UPS_EVENT_NOW) makes the delay / timeout logic
# deterministic; every 'run_once' call is a new process, which also exercises
# the "daemon restarted, event must not fire twice" state file handling.
#
# Run with any POSIX shell, e.g.:
#   sh tests/event-daemon/run-tests.sh
#
# Exit code 0 means all tests passed.

set -u

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
DAEMON="$ROOT/openwrt/files/usr/lib/ups-monitor/event-daemon.sh"
WOL="$ROOT/openwrt/files/usr/lib/ups-monitor/wol.sh"
HOOK_DEFAULTS="$ROOT/openwrt/files/usr/share/ups-monitor/hooks"

TMP="$(mktemp -d)" || exit 1
BIN="$TMP/bin"
HOOKS="$TMP/hooks"
LOG="$TMP/log"
STATE="$TMP/ups-eventd.state"
CFG="$TMP/uci.cfg"
UPS="$TMP/ups"
HITS="$HOOKS/hits"
SYSLOG="$LOG/syslog"

mkdir -p "$BIN" "$HOOKS" "$LOG" "$UPS"

PASS=0
FAIL=0

cleanup() {
	if [ "$FAIL" -eq 0 ]; then
		rm -rf "$TMP"
	else
		printf '\nSome tests failed, work directory kept: %s\n' "$TMP"
	fi
}
trap cleanup EXIT

# ------------------------------------------------------------------ #
# Assertions                                                          #
# ------------------------------------------------------------------ #

ok() {
	PASS=$((PASS + 1))
	printf 'ok    %s\n' "$1"
}

bad() {
	FAIL=$((FAIL + 1))
	printf 'FAIL  %s\n' "$1"
}

assert_eq() {
	description="$1"
	expected="$2"
	actual="$3"

	if [ "$expected" = "$actual" ]; then
		ok "$description"
	else
		bad "$description (expected [$expected], got [$actual])"
	fi
}

assert_contains() {
	description="$1"
	file="$2"
	needle="$3"

	if grep -F -- "$needle" "$file" >/dev/null 2>&1; then
		ok "$description"
	else
		bad "$description (missing [$needle] in $file)"
	fi
}

hits_count() {
	if [ -f "$HITS" ]; then
		wc -l < "$HITS" | tr -d ' '
	else
		echo 0
	fi
}

last_hit() {
	[ -f "$HITS" ] || return 0
	tail -n 1 "$HITS"
}

# Wait for an asynchronous condition (used by the daemon mode test, where
# Git Bash on Windows can take a few seconds to start the background shell).
wait_until() {
	description="$1"
	shift

	tries=0
	while [ "$tries" -lt 150 ]; do
		if "$@"; then
			ok "$description"
			return 0
		fi

		sleep 0.2
		tries=$((tries + 1))
	done

	bad "$description (timed out)"
	return 1
}

state_is() {
	[ "$(state_value STATE)" = "$1" ]
}

hits_are() {
	[ "$(hits_count)" = "$1" ]
}

# ------------------------------------------------------------------ #
# Fake environment                                                    #
# ------------------------------------------------------------------ #

cat > "$BIN/upsc" <<'FAKE_UPSC'
#!/bin/sh
# fake upsc <ups> <key>
[ -n "$TEST_UPS_DIR" ] || exit 1

case "$2" in
ups.status) cat "$TEST_UPS_DIR/status" 2>/dev/null || exit 1 ;;
battery.charge) cat "$TEST_UPS_DIR/charge" 2>/dev/null || exit 1 ;;
battery.runtime) cat "$TEST_UPS_DIR/runtime" 2>/dev/null || exit 1 ;;
*) exit 1 ;;
esac
FAKE_UPSC

cat > "$BIN/uci" <<'FAKE_UCI'
#!/bin/sh
# Minimal fake uci: only "uci -q get ups_monitor.events.<option>" is used.
[ "$1" = "-q" ] && shift

if [ "$1" = "get" ]; then
	key="$2"

	case "$key" in
	ups_monitor.events.*)
		option="$(printf '%s' "$key" | sed 's/^ups_monitor[.]events[.]//')"
		sed -n "s/^$option=//p" "$TEST_UCI_FILE" 2>/dev/null | head -n 1
		;;
	esac
	exit 0
fi

exit 0
FAKE_UCI

cat > "$BIN/logger" <<'FAKE_LOGGER'
#!/bin/sh
# fake logger: append "<tag> <message>" to $TEST_LOG_DIR/syslog
tag=""
message=""

while [ "$#" -gt 0 ]; do
	case "$1" in
	-t)
		tag="$2"
		shift 2
		;;
	*)
		message="$*"
		break
		;;
	esac
done

printf '%s %s\n' "$tag" "$message" >> "$TEST_LOG_DIR/syslog" 2>/dev/null
exit 0
FAKE_LOGGER

chmod 755 "$BIN/upsc" "$BIN/uci" "$BIN/logger"

export TEST_UCI_FILE="$CFG"
export TEST_UPS_DIR="$UPS"
export TEST_LOG_DIR="$LOG"
export TEST_HOOKS_HITS="$HITS"
export UPS_EVENT_UPSC="$BIN/upsc"
export UPS_EVENT_HOOK_DIR="$HOOKS"
export UPS_EVENT_STATE_FILE="$STATE"
export UPS_EVENT_LOG_DIR="$LOG"
export UPS_EVENT_LOCK="$TMP/ups-eventd.lock"
export PATH="$BIN:$PATH"

install_hooks() {
	cat > "$HOOKS/on-battery.sh" <<'HOOK'
#!/bin/sh
printf '%s|%s|%s|%s|%s|%s\n' "$UPS_EVENT" "$UPS_NAME" "$UPS_STATUS" "$UPS_CHARGE" "$UPS_RUNTIME" "$UPS_EVENT_TEST" >> "$TEST_HOOKS_HITS"
exit 0
HOOK

	cat > "$HOOKS/on-line.sh" <<'HOOK'
#!/bin/sh
printf '%s|%s|%s|%s|%s|%s\n' "$UPS_EVENT" "$UPS_NAME" "$UPS_STATUS" "$UPS_CHARGE" "$UPS_RUNTIME" "$UPS_EVENT_TEST" >> "$TEST_HOOKS_HITS"
exit 0
HOOK

	cat > "$HOOKS/on-lowbattery.sh" <<'HOOK'
#!/bin/sh
printf '%s|%s|%s|%s|%s|%s\n' "$UPS_EVENT" "$UPS_NAME" "$UPS_STATUS" "$UPS_CHARGE" "$UPS_RUNTIME" "$UPS_EVENT_TEST" >> "$TEST_HOOKS_HITS"
exit 0
HOOK

	chmod 700 "$HOOKS/on-battery.sh" "$HOOKS/on-line.sh" "$HOOKS/on-lowbattery.sh"
}

write_config() {
	: > "$CFG"
	while [ "$#" -ge 2 ]; do
		printf '%s=%s\n' "$1" "$2" >> "$CFG"
		shift 2
	done
}

default_config() {
	write_config \
		enabled 1 \
		poll_interval 1 \
		on_battery_delay 5 \
		on_line_delay 0 \
		hook_timeout 5 \
		low_battery_enabled 1 \
		low_battery_charge 20 \
		low_battery_delay 0 \
		fire_on_start 0 \
		ups_name ups
}

reset_case() {
	rm -rf "$HOOKS" "$LOG" "$STATE" "$STATE.tmp."*
	mkdir -p "$HOOKS" "$LOG"
	: > "$HITS"
	: > "$SYSLOG"
	install_hooks
	default_config
}

set_ups() {
	status="$1"

	if [ "$#" -ge 2 ]; then
		charge="$2"
	else
		charge=""
	fi

	if [ "$#" -ge 3 ]; then
		runtime="$3"
	else
		runtime=""
	fi

	rm -f "$UPS/status" "$UPS/charge" "$UPS/runtime"
	[ -n "$status" ] && printf '%s\n' "$status" > "$UPS/status"
	[ -n "$charge" ] && printf '%s\n' "$charge" > "$UPS/charge"
	[ -n "$runtime" ] && printf '%s\n' "$runtime" > "$UPS/runtime"

	return 0
}

# Simulate "upsc is not reachable" / no status at all.
unreadable_ups() {
	rm -f "$UPS/status" "$UPS/charge" "$UPS/runtime"
}

run_once() {
	UPS_EVENT_NOW="$1" sh "$DAEMON" --once
}

state_value() {
	sed -n "s/^$1=//p" "$STATE" 2>/dev/null | head -n 1
}

# ------------------------------------------------------------------ #
# Tests                                                               #
# ------------------------------------------------------------------ #

printf '== power event daemon unit tests ==\n\n'

printf -- '-- shipped shell scripts pass sh -n --\n'
for script in "$DAEMON" "$WOL" "$HOOK_DEFAULTS/on-battery.sh" "$HOOK_DEFAULTS/on-line.sh" "$HOOK_DEFAULTS/on-lowbattery.sh"; do
	if sh -n "$script" 2>/dev/null; then
		ok "sh -n $(basename "$script")"
	else
		bad "sh -n $(basename "$script")"
	fi
done

printf '\n-- OL -> OB delay, recheck and exactly once --\n'
reset_case
write_config enabled 1 poll_interval 1 on_battery_delay 10 on_line_delay 0 hook_timeout 5 \
	low_battery_enabled 1 low_battery_charge 20 low_battery_delay 0 fire_on_start 0 ups_name ups

set_ups OL 90 1800
run_once 1000
assert_eq "initial OL does not trigger" "0" "$(hits_count)"
assert_eq "initialised state is online" "online" "$(state_value STATE)"

set_ups OB 90 1800
run_once 1001
assert_eq "OB schedules the delay, no hook yet" "0" "$(hits_count)"

run_once 1005
assert_eq "still inside the on-battery delay" "0" "$(hits_count)"

run_once 1011
assert_eq "on-battery fires when the delay elapsed" "1" "$(hits_count)"
assert_eq "hook environment is exported" "on-battery|ups|OB|90|1800|0" "$(last_hit)"

run_once 1013
assert_eq "on-battery fires only once per outage" "1" "$(hits_count)"

assert_contains "events.jsonl has the on-battery entry" "$LOG/events.jsonl" '"event":"on-battery"'
assert_contains "events.jsonl records the raw status" "$LOG/events.jsonl" '"status":"OB"'
assert_contains "events.jsonl records the exit code" "$LOG/events.jsonl" '"exit":0'
assert_contains "events.jsonl records timeout=false" "$LOG/events.jsonl" '"timeout":false'
assert_contains "syslog receives an ups-event line" "$SYSLOG" "ups-event"

printf '\n-- mains blip cancels the pending on-battery hook --\n'
reset_case
write_config enabled 1 poll_interval 1 on_battery_delay 10 on_line_delay 0 hook_timeout 5 \
	low_battery_enabled 1 low_battery_charge 20 low_battery_delay 0 fire_on_start 0 ups_name ups

set_ups OL 90 1800
run_once 2000
set_ups OB 90 1800
run_once 2001
run_once 2005
assert_eq "pending on-battery before the blip" "0" "$(hits_count)"

set_ups OL 90 1800
run_once 2006
run_once 2015
assert_eq "blip shorter than the delay triggers nothing" "0" "$(hits_count)"
assert_eq "state stays online after the blip" "online" "$(state_value STATE)"

printf '\n-- OB -> OL delay, recheck and reset --\n'
reset_case
write_config enabled 1 poll_interval 1 on_battery_delay 5 on_line_delay 3 hook_timeout 5 \
	low_battery_enabled 1 low_battery_charge 20 low_battery_delay 0 fire_on_start 0 ups_name ups

set_ups OL 90 1800
run_once 3000
set_ups OB 90 1800
run_once 3001
run_once 3006
assert_eq "on-battery fired before the mains came back" "1" "$(hits_count)"

set_ups OL 90 1800
run_once 3010
assert_eq "on-line waits for on_line_delay" "1" "$(hits_count)"
run_once 3012
assert_eq "on-line still waiting at delay-1" "1" "$(hits_count)"
run_once 3013
assert_eq "on-line fires after on_line_delay" "2" "$(hits_count)"
assert_eq "on-line hook environment" "on-line|ups|OL|90|1800|0" "$(last_hit)"

set_ups OB 90 1800
run_once 3020
run_once 3025
assert_eq "a new outage triggers on-battery again" "3" "$(hits_count)"

set_ups OL 90 1800
run_once 3030
set_ups OB 90 1800
run_once 3032
run_once 3040
assert_eq "OB again during the on-line delay cancels on-line" "3" "$(hits_count)"

set_ups OL 90 1800
run_once 3050
assert_eq "a later mains restore runs on-line again" "4" "$(hits_count)"

printf '\n-- low battery by battery.charge, once per outage, reset on mains --\n'
reset_case
write_config enabled 1 poll_interval 1 on_battery_delay 999 on_line_delay 0 hook_timeout 5 \
	low_battery_enabled 1 low_battery_charge 20 low_battery_delay 0 fire_on_start 0 ups_name ups

set_ups OL 100 1800
run_once 4000
set_ups OB 15 600
run_once 4001
assert_eq "low charge triggers on-lowbattery immediately" "1" "$(hits_count)"
assert_eq "low battery hook event name" "on-lowbattery|ups|OB|15|600|0" "$(last_hit)"

run_once 4003
assert_eq "low battery does not repeat in the same outage" "1" "$(hits_count)"

set_ups OB 50 900
run_once 4005
assert_eq "cancelled low condition does not fire" "1" "$(hits_count)"

set_ups OB 15 600
run_once 4006
assert_eq "low again in the same outage does not repeat" "1" "$(hits_count)"

set_ups OL 100 1800
run_once 4010
assert_eq "back on mains does not run on-line (no on-battery fired)" "1" "$(hits_count)"

set_ups OB 15 600
run_once 4011
assert_eq "next outage can fire on-lowbattery again" "2" "$(hits_count)"

printf '\n-- low battery flag (LB in ups.status) --\n'
reset_case
write_config enabled 1 poll_interval 1 on_battery_delay 999 on_line_delay 0 hook_timeout 5 \
	low_battery_enabled 1 low_battery_charge 1 low_battery_delay 0 fire_on_start 0 ups_name ups

set_ups OL 100 1800
run_once 5000
set_ups "OB LB" 80 900
run_once 5001
assert_eq "LB flag triggers on-lowbattery above the charge threshold" "1" "$(hits_count)"
assert_eq "LB hook sees the raw status" "on-lowbattery|ups|OB LB|80|900|0" "$(last_hit)"

printf '\n-- unknown / WAIT state: hold state, pause the delay --\n'
reset_case
write_config enabled 1 poll_interval 1 on_battery_delay 10 on_line_delay 0 hook_timeout 5 \
	low_battery_enabled 1 low_battery_charge 20 low_battery_delay 0 fire_on_start 0 ups_name ups

set_ups OL 90 1800
run_once 6000
set_ups OB 90 1800
run_once 6001

set_ups "WAIT" 90 1800
run_once 6005
assert_eq "WAIT does not trigger a hook" "0" "$(hits_count)"
assert_eq "state is held while unknown" "online" "$(state_value STATE)"

set_ups "" 90 1800
run_once 6008
assert_eq "empty/unknown status does not trigger" "0" "$(hits_count)"

set_ups OB 90 1800
run_once 6010
assert_eq "delay resumes after the unknown window" "0" "$(hits_count)"
run_once 6015
assert_eq "paused delay has not expired yet" "0" "$(hits_count)"
run_once 6016
assert_eq "paused delay fires after its remaining time" "1" "$(hits_count)"

printf '\n-- upsc unreadable: no hook, state preserved --\n'
reset_case
write_config enabled 1 poll_interval 1 on_battery_delay 10 on_line_delay 0 hook_timeout 5 \
	low_battery_enabled 1 low_battery_charge 20 low_battery_delay 0 fire_on_start 0 ups_name ups

set_ups OL 90 1800
run_once 7000
unreadable_ups
run_once 7002
assert_eq "unreadable upsc does not trigger" "0" "$(hits_count)"
assert_eq "state preserved while upsc is unreadable" "online" "$(state_value STATE)"

set_ups OB 90 1800
run_once 7005
assert_eq "recovered status restarts the on-battery delay" "0" "$(hits_count)"
run_once 7016
assert_eq "on-battery fires after the recovered delay" "1" "$(hits_count)"

printf '\n-- fire_on_start=0: startup on battery only initialises --\n'
reset_case
write_config enabled 1 poll_interval 1 on_battery_delay 5 on_line_delay 0 hook_timeout 5 \
	low_battery_enabled 1 low_battery_charge 20 low_battery_delay 0 fire_on_start 0 ups_name ups

set_ups OB 80 1200
run_once 8000
assert_eq "startup on battery does not trigger on-battery" "0" "$(hits_count)"
assert_eq "startup state is onbattery" "onbattery" "$(state_value STATE)"
run_once 8010
assert_eq "startup outage still does not replay after delay" "0" "$(hits_count)"

set_ups OL 80 1800
run_once 8020
assert_eq "mains restored after a startup outage triggers on-line" "1" "$(hits_count)"
assert_eq "startup outage on-line event" "on-line|ups|OL|80|1800|0" "$(last_hit)"

printf '\n-- fire_on_start=1: startup on battery triggers after the delay --\n'
reset_case
write_config enabled 1 poll_interval 1 on_battery_delay 5 on_line_delay 0 hook_timeout 5 \
	low_battery_enabled 1 low_battery_charge 20 low_battery_delay 0 fire_on_start 1 ups_name ups

set_ups OB 80 1200
run_once 9000
assert_eq "fire_on_start schedules, does not trigger at once" "0" "$(hits_count)"
run_once 9004
assert_eq "fire_on_start waits for the delay" "0" "$(hits_count)"
run_once 9005
assert_eq "fire_on_start triggers after the delay" "1" "$(hits_count)"

printf '\n-- hook timeout kills the script and is recorded --\n'
reset_case
write_config enabled 1 poll_interval 1 on_battery_delay 0 on_line_delay 0 hook_timeout 1 \
	low_battery_enabled 1 low_battery_charge 20 low_battery_delay 0 fire_on_start 0 ups_name ups

cat > "$HOOKS/on-battery.sh" <<'HOOK'
#!/bin/sh
sleep 30
printf 'should-not-run\n' >> "$TEST_HOOKS_HITS"
exit 0
HOOK
chmod 700 "$HOOKS/on-battery.sh"

set_ups OL 90 1800
run_once 10000
set_ups OB 90 1800
run_once 10001
assert_eq "timed out hook did not append a result" "0" "$(hits_count)"
assert_contains "timed out hook is recorded with timeout=true" "$LOG/events.jsonl" '"timeout":true'

set_ups OL 90 1800
run_once 10010
assert_eq "daemon still works after killing a hung hook" "1" "$(hits_count)"

printf '\n-- missing and non-executable hooks are recorded, not fatal --\n'
reset_case
write_config enabled 1 poll_interval 1 on_battery_delay 0 on_line_delay 0 hook_timeout 5 \
	low_battery_enabled 1 low_battery_charge 20 low_battery_delay 0 fire_on_start 0 ups_name ups

rm -f "$HOOKS/on-battery.sh"
set_ups OL 90 1800
run_once 11000
set_ups OB 90 1800
run_once 11001
assert_contains "missing hook is logged with exit 127" "$LOG/events.jsonl" '"exit":127'
assert_contains "missing hook entry still names the event" "$LOG/events.jsonl" '"event":"on-battery"'

chmod 600 "$HOOKS/on-line.sh"

# Git Bash / MSYS on NTFS ignores the POSIX exec bit and reports every file
# as executable; on such a host the 126 branch cannot be exercised.
if [ -x "$HOOKS/on-line.sh" ]; then
	printf 'skip  non-executable hook test (host filesystem ignores the exec bit)\n'
else
	set_ups OL 90 1800
	run_once 11010
	assert_contains "non-executable hook is logged with exit 126" "$LOG/events.jsonl" '"exit":126'
fi

printf '\n-- disabled feature: no hooks, state reset --\n'
reset_case
write_config enabled 0 poll_interval 1 on_battery_delay 0 on_line_delay 0 hook_timeout 5 \
	low_battery_enabled 1 low_battery_charge 20 low_battery_delay 0 fire_on_start 0 ups_name ups

set_ups OB 80 1200
run_once 12000
assert_eq "disabled daemon never triggers" "0" "$(hits_count)"
assert_eq "disabled state is recorded" "0" "$(state_value CONFIG_ENABLED)"

write_config enabled 1 poll_interval 1 on_battery_delay 0 on_line_delay 0 hook_timeout 5 \
	low_battery_enabled 0 low_battery_charge 20 low_battery_delay 0 fire_on_start 0 ups_name ups
run_once 12001
assert_eq "enabling while on battery does not replay an old outage" "0" "$(hits_count)"

printf '\n-- event log rotation keeps the last 200 lines --\n'
reset_case
write_config enabled 1 poll_interval 1 on_battery_delay 0 on_line_delay 0 hook_timeout 5 \
	low_battery_enabled 0 low_battery_charge 20 low_battery_delay 0 fire_on_start 0 ups_name ups

i=1
: > "$LOG/events.jsonl"
while [ "$i" -le 205 ]; do
	printf '{"ts":%s,"event":"old","status":"OB","charge":null,"exit":0,"duration":0,"timeout":false,"hook":"x"}\n' "$i" >> "$LOG/events.jsonl"
	i=$((i + 1))
done

set_ups OL 90 1800
run_once 13000
set_ups OB 90 1800
run_once 13001
assert_eq "event log is rotated to 200 lines" "200" "$(wc -l < "$LOG/events.jsonl" | tr -d ' ')"
assert_contains "newest event is kept after rotation" "$LOG/events.jsonl" '"event":"on-battery"'

printf '\n-- daemon mode: polling loop, instance lock and TERM shutdown --\n'
reset_case
write_config enabled 1 poll_interval 1 on_battery_delay 0 on_line_delay 0 hook_timeout 5 \
	low_battery_enabled 1 low_battery_charge 20 low_battery_delay 0 fire_on_start 0 ups_name ups

set_ups OL 90 1800
# Use the real clock here: this scenario exercises the long running procd loop.
sh "$DAEMON" >"$TMP/daemon.out" 2>&1 &
daemon_pid=$!

wait_until "daemon mode initialises the state" state_is online || true
set_ups OB 90 1800
wait_until "daemon mode fires the on-battery hook" hits_are 1 || true

kill -TERM "$daemon_pid" 2>/dev/null || true
wait "$daemon_pid" 2>/dev/null || true
if [ -d "$TMP/ups-eventd.lock" ]; then
	bad "daemon mode removes the instance lock on TERM"
else
	ok "daemon mode removes the instance lock on TERM"
fi

printf '\n-- --status prints the persisted state --\n'
status_output="$(UPS_EVENT_NOW=14000 sh "$DAEMON" --status 2>/dev/null)"
case "$status_output" in
*"state:"*) ok "--status prints the state" ;;
*) bad "--status prints the state (got: $status_output)" ;;
esac
case "$status_output" in
*"poll_interval:"*) ok "--status prints the effective settings" ;;
*) bad "--status prints the effective settings" ;;
esac

printf '\n== summary: %s passed, %s failed ==\n' "$PASS" "$FAIL"

[ "$FAIL" -eq 0 ]