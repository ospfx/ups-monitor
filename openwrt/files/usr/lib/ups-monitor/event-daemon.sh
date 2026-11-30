#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (C) 2026 ospfx
#
# Power event daemon ("eventd") for luci-app-ups-monitor.
#
# NUT is often installed on OpenWrt without upsmon (/usr/sbin/upsmon does not
# exist there), so this daemon polls upsc itself and runs user supplied hooks
# when the mains state changes:
#
#   on-battery      OL -> OB (mains lost), after on_battery_delay seconds
#   on-line         OB -> OL (mains restored), after on_line_delay seconds
#   on-lowbattery   on battery and low (ups.status contains LB or
#                   battery.charge <= low_battery_charge), after
#                   low_battery_delay seconds
#
# Behaviour:
#   - A state change is confirmed after the configured delay: the daemon keeps
#     polling and only runs the hook when the new state is still present when
#     the delay expires. A mains blip shorter than the delay triggers nothing.
#   - on-battery and on-lowbattery run at most once per outage. Both flags are
#     reset when the on-line hook runs (i.e. when mains is really back).
#   - Unknown states (ups.status without OL/OB, the WAIT flag, a failing upsc)
#     never trigger a hook: the last known state is kept and the pending
#     delays are paused until the UPS is readable again.
#   - fire_on_start=1 also treats "already on battery" at daemon startup as an
#     outage and runs on-battery after on_battery_delay. With the default
#     fire_on_start=0 a startup only initialises the state, it never triggers.
#   - Hooks are executed one at a time by this single daemon instance (global
#     instance lock in /var/run/ups-eventd.lock), so they never overlap. A low
#     battery event has priority over on-battery: if it becomes due while the
#     on-battery hook is still running it is queued and run immediately after
#     that hook, which is bounded by hook_timeout, so it cannot block forever.
#   - There is no 'timeout' applet on OpenWrt, so hooks are started in the
#     background and reaped by a watchdog that kills the whole process tree
#     (process group first when the hook runs in its own group). A timed out
#     hook is logged with timeout=true.
#   - Hooks are expected at /etc/ups-monitor/hooks/<event>.sh. Missing or non
#     executable hooks are logged and skipped (they still appear in the event
#     log with exit 127/126).
#   - Every run is appended to /tmp/ups-monitor/events.jsonl (one JSON object
#     per line, last 200 lines kept) and to syslog (logger -t ups-event).
#
# Hook environment:
#   UPS_EVENT       on-battery | on-line | on-lowbattery
#   UPS_NAME        NUT UPS name (events.ups_name)
#   UPS_STATUS      raw ups.status, e.g. 'OB LB'
#   UPS_CHARGE      battery.charge, may be empty
#   UPS_RUNTIME     battery.runtime, may be empty
#   UPS_EVENT_TIME  local time of the event, e.g. '2026-01-02 03:04:05'
#   UPS_EVENT_TEST  0 normal run, 1 test run (set with UPS_EVENT_TEST=1)
#
# Deep/shutdown behaviour is entirely up to the hook (ssh poweroff, WoL, ...);
# this daemon only triggers hooks. The packaged hooks only log by default.
#
# Usage:
#   event-daemon.sh              daemon loop (started by /etc/init.d/ups-eventd)
#   event-daemon.sh --once       run a single poll/state machine cycle (debug)
#   event-daemon.sh --status     print the persisted state and settings
#   event-daemon.sh --help
#
# Environment overrides (testing only, defaults are correct on the router):
#   UPS_EVENT_UPSC          upsc binary (/usr/bin/upsc)
#   UPS_EVENT_HOOK_DIR      hook directory (/etc/ups-monitor/hooks)
#   UPS_EVENT_STATE_FILE    state file (/var/run/ups-eventd.state)
#   UPS_EVENT_LOG_DIR       log directory (/tmp/ups-monitor)
#   UPS_EVENT_LOCK          instance lock (/var/run/ups-eventd.lock)
#   UPS_EVENT_NOW           fake epoch clock (tests only)
#   UPS_EVENT_TEST          0 normal, 1 mark the hook environment as test

set -u

CONFIG="ups_monitor"
SECTION="events"
DEFAULT_UPS="ups"
DEFAULT_POLL_INTERVAL=2
DEFAULT_ON_BATTERY_DELAY=120
DEFAULT_ON_LINE_DELAY=0
DEFAULT_HOOK_TIMEOUT=120
DEFAULT_LOW_BATTERY_CHARGE=20
DEFAULT_LOW_BATTERY_DELAY=0

UPSC_BIN="${UPS_EVENT_UPSC:-/usr/bin/upsc}"
HOOK_DIR="${UPS_EVENT_HOOK_DIR:-/etc/ups-monitor/hooks}"
STATE_FILE="${UPS_EVENT_STATE_FILE:-/var/run/ups-eventd.state}"
LOG_DIR="${UPS_EVENT_LOG_DIR:-/tmp/ups-monitor}"
LOCK_PATH="${UPS_EVENT_LOCK:-/var/run/ups-eventd.lock}"
EVENTS_LOG="$LOG_DIR/events.jsonl"
UPS_EVENT_TEST="${UPS_EVENT_TEST:-0}"

# Watchdog granularity: BusyBox sleep accepts fractions, plain POSIX sleep
# only integers. Probe once so a fast hook does not add a whole second.
if sleep 0.1 2>/dev/null; then
	SLEEP_TICK=0.1
	TICKS_PER_SECOND=10
else
	SLEEP_TICK=1
	TICKS_PER_SECOND=1
fi

ONCE=0
SHOW_STATUS=0
LOCK_HELD=""
HOOK_PID=""
LAST_UNKNOWN_LOG=0

log() {
	logger -t ups-event "$*" 2>/dev/null || echo "ups-event: $*" >&2
}

now_epoch() {
	if [ -n "${UPS_EVENT_NOW:-}" ]; then
		printf '%s' "$UPS_EVENT_NOW"
		return 0
	fi

	date +%s 2>/dev/null || echo 0
}

real_epoch() {
	date +%s 2>/dev/null || echo 0
}

usage() {
	cat <<EOF
Usage: $0 [--once] [--status] [--help]

  (no argument)  run the power event daemon forever (procd)
  --once         run a single poll / state machine cycle and exit
  --status       print the persisted state and the effective settings
  --help         show this help
EOF
}

uci_get() {
	uci -q get "$CONFIG.$SECTION.$1" 2>/dev/null || true
}

# Coerce "$1" to an integer inside [$3,$4], falling back to "$2".
to_int() {
	value="$(printf '%s' "$1")"

	case "$value" in
	''|*[!0-9]*)
		printf '%s' "$2"
		return 0
		;;
	esac

	while [ "${value#0}" != "$value" ]; do
		value="${value#0}"
	done
	[ -n "$value" ] || value=0

	if [ "$value" -lt "$3" ]; then
		printf '%s' "$3"
	elif [ "$value" -gt "$4" ]; then
		printf '%s' "$4"
	else
		printf '%s' "$value"
	fi
}

load_settings() {
	ENABLED="$(uci_get enabled)"
	[ "$ENABLED" = "1" ] || ENABLED=0

	POLL_INTERVAL="$(to_int "$(uci_get poll_interval)" "$DEFAULT_POLL_INTERVAL" 1 300)"
	ON_BATTERY_DELAY="$(to_int "$(uci_get on_battery_delay)" "$DEFAULT_ON_BATTERY_DELAY" 0 86400)"
	ON_LINE_DELAY="$(to_int "$(uci_get on_line_delay)" "$DEFAULT_ON_LINE_DELAY" 0 86400)"
	HOOK_TIMEOUT="$(to_int "$(uci_get hook_timeout)" "$DEFAULT_HOOK_TIMEOUT" 1 3600)"
	LOW_BATTERY_CHARGE="$(to_int "$(uci_get low_battery_charge)" "$DEFAULT_LOW_BATTERY_CHARGE" 1 100)"
	LOW_BATTERY_DELAY="$(to_int "$(uci_get low_battery_delay)" "$DEFAULT_LOW_BATTERY_DELAY" 0 86400)"

	LOW_BATTERY_ENABLED="$(uci_get low_battery_enabled)"
	[ "$LOW_BATTERY_ENABLED" = "0" ] || LOW_BATTERY_ENABLED=1

	FIRE_ON_START="$(uci_get fire_on_start)"
	[ "$FIRE_ON_START" = "1" ] || FIRE_ON_START=0

	UPS_NAME="$(uci_get ups_name)"
	[ -n "$UPS_NAME" ] || UPS_NAME="$DEFAULT_UPS"

	case "$UPS_NAME" in
	*[!A-Za-z0-9_.-]*)
		log "ignoring invalid ups_name, using $DEFAULT_UPS"
		UPS_NAME="$DEFAULT_UPS"
		;;
	esac
}

# ------------------------------------------------------------------ #
# State persistence                                                   #
# ------------------------------------------------------------------ #
# The state file survives a daemon restart, so restarting does not replay an
# event of the current outage. It is a tiny key=value file, never sourced.

state_get() {
	[ -f "$STATE_FILE" ] || return 0
	sed -n "s/^$1=//p" "$STATE_FILE" 2>/dev/null | head -n 1
}

reset_runtime_state() {
	STATE=""
	ONBATTERY_FIRED=0
	LOWBATTERY_FIRED=0
	PEND_ONBATTERY=0
	PEND_ONLINE=0
	PEND_LOWBAT=0
	UNKNOWN_SINCE=0
}

load_state() {
	reset_runtime_state
	CONFIG_ENABLED=""

	[ -f "$STATE_FILE" ] || return 0

	STATE="$(state_get STATE)"
	case "$STATE" in
	online|onbattery) ;;
	*) STATE="" ;;
	esac

	CONFIG_ENABLED="$(state_get CONFIG_ENABLED)"

	ONBATTERY_FIRED="$(state_get ONBATTERY_FIRED)"
	[ "$ONBATTERY_FIRED" = "1" ] || ONBATTERY_FIRED=0

	LOWBATTERY_FIRED="$(state_get LOWBATTERY_FIRED)"
	[ "$LOWBATTERY_FIRED" = "1" ] || LOWBATTERY_FIRED=0

	PEND_ONBATTERY="$(state_get PEND_ONBATTERY)"
	case "$PEND_ONBATTERY" in ''|*[!0-9]*) PEND_ONBATTERY=0 ;; esac

	PEND_ONLINE="$(state_get PEND_ONLINE)"
	case "$PEND_ONLINE" in ''|*[!0-9]*) PEND_ONLINE=0 ;; esac

	PEND_LOWBAT="$(state_get PEND_LOWBAT)"
	case "$PEND_LOWBAT" in ''|*[!0-9]*) PEND_LOWBAT=0 ;; esac

	UNKNOWN_SINCE="$(state_get UNKNOWN_SINCE)"
	case "$UNKNOWN_SINCE" in ''|*[!0-9]*) UNKNOWN_SINCE=0 ;; esac
}

save_state() {
	UPDATED="${UPDATED:-0}"

	payload="$(printf 'STATE=%s\nCONFIG_ENABLED=%s\nONBATTERY_FIRED=%s\nLOWBATTERY_FIRED=%s\nPEND_ONBATTERY=%s\nPEND_ONLINE=%s\nPEND_LOWBAT=%s\nUNKNOWN_SINCE=%s\nUPDATED=%s' \
		"$STATE" "$CONFIG_ENABLED" "$ONBATTERY_FIRED" "$LOWBATTERY_FIRED" \
		"$PEND_ONBATTERY" "$PEND_ONLINE" "$PEND_LOWBAT" "$UNKNOWN_SINCE" "$UPDATED")"

	if [ -f "$STATE_FILE" ] && [ "$(cat "$STATE_FILE" 2>/dev/null)" = "$payload" ]; then
		return 0
	fi

	mkdir -p "$(dirname "$STATE_FILE")" 2>/dev/null || true
	printf '%s\n' "$payload" > "$STATE_FILE.tmp.$$" 2>/dev/null || return 0
	mv -f "$STATE_FILE.tmp.$$" "$STATE_FILE" 2>/dev/null || rm -f "$STATE_FILE.tmp.$$"
}

# ------------------------------------------------------------------ #
# UPS state                                                           #
# ------------------------------------------------------------------ #

# Read ups.status / battery.charge / battery.runtime.
# Sets: KIND (online|onbattery|unknown), STATUS_RAW, CHARGE, CHARGE_INT,
#       RUNTIME, LOW_COND.
read_ups() {
	KIND=unknown
	STATUS_RAW=""
	CHARGE=""
	CHARGE_INT=""
	RUNTIME=""
	LOW_COND=0

	STATUS_RAW="$("$UPSC_BIN" "$UPS_NAME" ups.status 2>/dev/null | head -n 1 | tr -d '\r')"
	STATUS_RAW="$(printf '%s' "$STATUS_RAW" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
	[ -n "$STATUS_RAW" ] || return 0

	# WAIT means "status not known yet" (e.g. right after upsd start).
	case " $STATUS_RAW " in
	*" WAIT "*)
		return 0
		;;
	esac

	case " $STATUS_RAW " in
	*" OB "*)
		KIND=onbattery
		;;
	*" OL "*)
		KIND=online
		;;
	esac

	[ "$KIND" != "unknown" ] || return 0

	CHARGE="$("$UPSC_BIN" "$UPS_NAME" battery.charge 2>/dev/null | head -n 1 | tr -d '\r')"
	CHARGE="$(printf '%s' "$CHARGE" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"

	case "$CHARGE" in
	''|*[!0-9.]*)
		CHARGE_INT=""
		;;
	*)
		CHARGE_INT="${CHARGE%%.*}"
		while [ "${CHARGE_INT#0}" != "$CHARGE_INT" ]; do
			CHARGE_INT="${CHARGE_INT#0}"
		done
		[ -n "$CHARGE_INT" ] || CHARGE_INT=0
		;;
	esac

	RUNTIME="$("$UPSC_BIN" "$UPS_NAME" battery.runtime 2>/dev/null | head -n 1 | tr -d '\r')"
	RUNTIME="$(printf '%s' "$RUNTIME" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"

	[ "$KIND" = "onbattery" ] || return 0

	# Low battery: LB flag or a charge at/below the configured threshold.
	case " $STATUS_RAW " in
	*" LB "*)
		LOW_COND=1
		;;
	esac

	if [ "$LOW_COND" = "0" ] && [ -n "$CHARGE_INT" ]; then
		if [ "$CHARGE_INT" -le "$LOW_BATTERY_CHARGE" ]; then
			LOW_COND=1
		fi
	fi
}

# ------------------------------------------------------------------ #
# Event log                                                           #
# ------------------------------------------------------------------ #

json_escape() {
	printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g' | tr -d '\n\r'
}

rotate_events_log() {
	[ -f "$EVENTS_LOG" ] || return 0
	lines="$(wc -l < "$EVENTS_LOG" 2>/dev/null | tr -d ' ')"
	[ -n "$lines" ] || return 0
	[ "$lines" -gt 200 ] || return 0
	tail -n 200 "$EVENTS_LOG" > "$EVENTS_LOG.tmp" 2>/dev/null || return 0
	mv -f "$EVENTS_LOG.tmp" "$EVENTS_LOG" 2>/dev/null || rm -f "$EVENTS_LOG.tmp"
}

# record_event <event> <hook> <exit> <duration> <timeout 0|1>
record_event() {
	event="$1"
	hook="$2"
	exit_code="$3"
	duration="$4"
	timed_out="$5"

	charge_json="null"
	case "$CHARGE" in
	''|*[!0-9.]*) ;;
	*) charge_json="$CHARGE" ;;
	esac

	if [ "$timed_out" = "1" ]; then
		timeout_json=true
	else
		timeout_json=false
	fi

	mkdir -p "$LOG_DIR" 2>/dev/null || true
	line="$(printf '{"ts":%s,"event":"%s","status":"%s","charge":%s,"exit":%s,"duration":%s,"timeout":%s,"hook":"%s"}' \
		"$(now_epoch)" \
		"$(json_escape "$event")" \
		"$(json_escape "$STATUS_RAW")" \
		"$charge_json" \
		"$exit_code" \
		"$duration" \
		"$timeout_json" \
		"$(json_escape "$hook")")"

	printf '%s\n' "$line" >> "$EVENTS_LOG" 2>/dev/null || true
	rotate_events_log

	if [ "$timed_out" = "1" ]; then
		log "event $event finished: exit=$exit_code duration=${duration}s timeout=true hook=$hook"
	else
		log "event $event finished: exit=$exit_code duration=${duration}s timeout=false hook=$hook"
	fi
}

# ------------------------------------------------------------------ #
# Hook execution with a watchdog                                      #
# ------------------------------------------------------------------ #

# Process group of $1 when it differs from the daemon's own group. Killing
# our own group would kill the daemon, so that case prints nothing.
separate_pgid() {
	target="$1"
	[ -r "/proc/$target/stat" ] || return 1

	pgid="$(awk '{ sub(/^.*\) /, ""); print $3 }' "/proc/$target/stat" 2>/dev/null)"
	my_pgid="$(awk '{ sub(/^.*\) /, ""); print $3 }' "/proc/$$/stat" 2>/dev/null)"

	[ -n "$pgid" ] || return 1
	[ "$pgid" != "$my_pgid" ] || return 1
	printf '%s' "$pgid"
	return 0
}

# Direct children of $1 (best effort, /proc based).
children_of() {
	awk -v parent="$1" '
		{
			pid = $1
			sub(/^.*\) /, "")
			if ($2 == parent) print pid
		}
	' /proc/[0-9]*/stat 2>/dev/null
}

# Kill a hook and its children (two levels, process group first when possible).
kill_tree() {
	target="$1"
	signal="$2"
	pgid="$(separate_pgid "$target")"

	if [ -n "$pgid" ]; then
		kill -"$signal" "-"$pgid 2>/dev/null || true
	fi

	for child in $(children_of "$target"); do
		for grandchild in $(children_of "$child"); do
			kill -"$signal" "$grandchild" 2>/dev/null || true
		done
		kill -"$signal" "$child" 2>/dev/null || true
	done

	kill -"$signal" "$target" 2>/dev/null || true
}

stop_hook() {
	hook_pid="$1"
	kill_tree "$hook_pid" TERM

	tries=0
	while [ "$tries" -lt 3 ]; do
		kill -0 "$hook_pid" 2>/dev/null || return 0
		sleep 1
		tries=$((tries + 1))
	done

	kill -0 "$hook_pid" 2>/dev/null || return 0
	kill_tree "$hook_pid" KILL
	sleep 1
}

# fire_event <event>: run the hook and append the result to the event log.
fire_event() {
	event="$1"
	hook="$HOOK_DIR/$event.sh"
	event_time="$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo 0)"
	output_file="$LOG_DIR/hook-$event.log"

	mkdir -p "$LOG_DIR" 2>/dev/null || true

	if [ ! -f "$hook" ]; then
		log "hook not found: $hook (event $event skipped)"
		record_event "$event" "$hook" 127 0 0
		return 0
	fi

	if [ ! -x "$hook" ]; then
		log "hook is not executable: $hook (event $event skipped, chmod 700 it)"
		record_event "$event" "$hook" 126 0 0
		return 0
	fi

	log "running hook $hook (ups=$UPS_NAME status='$STATUS_RAW' charge='${CHARGE:--}' event=$event)"

	started="$(real_epoch)"

	# The wrapper writes its exit status to a marker file when the hook is
	# done. Checking the marker (instead of kill -0 on the pid) is race free:
	# a finished child stays a zombie until it is reaped here, so kill -0
	# would keep reporting it as alive and the watchdog would sleep until
	# hook_timeout for every fast hook.
	done_file="$LOG_DIR/hook-$event.done"
	rm -f "$done_file" 2>/dev/null || true

	(
		UPS_EVENT="$event"
		UPS_NAME="$UPS_NAME"
		UPS_STATUS="$STATUS_RAW"
		UPS_CHARGE="$CHARGE"
		UPS_RUNTIME="$RUNTIME"
		UPS_EVENT_TIME="$event_time"
		UPS_EVENT_TEST="$UPS_EVENT_TEST"
		export UPS_EVENT UPS_NAME UPS_STATUS UPS_CHARGE UPS_RUNTIME UPS_EVENT_TIME UPS_EVENT_TEST

		if command -v setsid >/dev/null 2>&1; then
			setsid "$hook"
		else
			"$hook"
		fi

		hook_status=$?
		printf '%s' "$hook_status" > "$done_file"
		exit "$hook_status"
	) >"$output_file" 2>&1 &

	HOOK_PID=$!

	timed_out=0
	timeout_ticks=$((HOOK_TIMEOUT * TICKS_PER_SECOND))
	waited=0

	while :; do
		if [ -f "$done_file" ]; then
			break
		fi

		if [ "$waited" -ge "$timeout_ticks" ]; then
			timed_out=1
			break
		fi

		sleep "$SLEEP_TICK"
		waited=$((waited + 1))
	done

	if [ "$timed_out" = "1" ]; then
		log "hook $event timed out after ${HOOK_TIMEOUT}s, killing it"
		stop_hook "$HOOK_PID"
	fi

	wait "$HOOK_PID" 2>/dev/null
	exit_code=$?

	HOOK_PID=""
	rm -f "$done_file" 2>/dev/null || true
	finished="$(real_epoch)"
	duration=$((finished - started))
	[ "$duration" -ge 0 ] || duration=0

	if [ "$exit_code" -ne 0 ] && [ -s "$output_file" ]; then
		tail_output="$(tail -n 3 "$output_file" 2>/dev/null | tr '\n' ' ')"
		[ -n "$tail_output" ] && log "hook $event output: $tail_output"
	fi

	record_event "$event" "$hook" "$exit_code" "$duration" "$timed_out"
}

# ------------------------------------------------------------------ #
# State machine                                                       #
# ------------------------------------------------------------------ #

handle_disabled() {
	# The daemon keeps running so enabling the feature in LuCI takes effect
	# without a reboot. Reset the outage bookkeeping so a later enable starts
	# from the current UPS state instead of replaying an old outage.
	if [ "$CONFIG_ENABLED" = "0" ]; then
		return 0
	fi

	log "power event hooks are disabled, resetting state"
	CONFIG_ENABLED=0
	reset_runtime_state
	UPDATED="$(now_epoch)"
	save_state
}

handle_unknown() {
	if [ "$UNKNOWN_SINCE" = "0" ]; then
		UNKNOWN_SINCE="$NOW"
		UPDATED="$NOW"
		save_state
	fi

	if [ "$LAST_UNKNOWN_LOG" = "0" ] || [ $((NOW - LAST_UNKNOWN_LOG)) -ge 300 ]; then
		log "ups.status unreadable or unknown (holding last state '${STATE:-unknown}')"
		LAST_UNKNOWN_LOG="$NOW"
	fi
}

resume_pending_after_unknown() {
	[ "$UNKNOWN_SINCE" != "0" ] || return 0

	elapsed=$((NOW - UNKNOWN_SINCE))
	[ "$elapsed" -gt 0 ] || elapsed=0

	[ "$PEND_ONBATTERY" != "0" ] && PEND_ONBATTERY=$((PEND_ONBATTERY + elapsed))
	[ "$PEND_ONLINE" != "0" ] && PEND_ONLINE=$((PEND_ONLINE + elapsed))
	[ "$PEND_LOWBAT" != "0" ] && PEND_LOWBAT=$((PEND_LOWBAT + elapsed))

	UNKNOWN_SINCE=0

	if [ "$elapsed" -gt 0 ]; then
		log "UPS readable again after ${elapsed}s, resuming pending delays"
	fi
}

initial_state() {
	CONFIG_ENABLED=1
	PEND_ONBATTERY=0
	PEND_ONLINE=0
	PEND_LOWBAT=0

	if [ "$KIND" = "online" ]; then
		STATE=online
		ONBATTERY_FIRED=0
		LOWBATTERY_FIRED=0
		log "initialised: UPS '$UPS_NAME' is on mains power"
	elif [ "$FIRE_ON_START" = "1" ]; then
		STATE=onbattery
		ONBATTERY_FIRED=0
		PEND_ONBATTERY=$((NOW + ON_BATTERY_DELAY))

		if [ "$LOW_BATTERY_ENABLED" = "1" ] && [ "$LOW_COND" = "1" ]; then
			LOWBATTERY_FIRED=0
			PEND_LOWBAT=$((NOW + LOW_BATTERY_DELAY))
		else
			LOWBATTERY_FIRED=0
			PEND_LOWBAT=0
		fi

		log "initialised on battery: on-battery hook in ${ON_BATTERY_DELAY}s (fire_on_start=1)"
	else
		STATE=onbattery
		ONBATTERY_FIRED=1
		LOWBATTERY_FIRED="$LOW_COND"
		PEND_ONBATTERY=0
		PEND_LOWBAT=0
		log "initialised on battery: startup triggers disabled (fire_on_start=0)"
	fi

	PEND_ONLINE=0
	UPDATED="$NOW"
	save_state
}

poll_cycle() {
	NOW="$(now_epoch)"
	load_settings

	if [ "$ENABLED" != "1" ]; then
		handle_disabled
		return 0
	fi

	if [ "$CONFIG_ENABLED" != "1" ]; then
		CONFIG_ENABLED=1
	fi

	read_ups

	if [ "$KIND" = "unknown" ]; then
		handle_unknown
		return 0
	fi

	resume_pending_after_unknown

	if [ -z "$STATE" ]; then
		initial_state
		return 0
	fi

	DUE_ONBATTERY=0
	DUE_ONLINE=0
	DUE_LOWBAT=0

	if [ "$KIND" = "onbattery" ]; then
		# ---- mains lost -------------------------------------------------
		if [ "$STATE" = "online" ] && [ "$ONBATTERY_FIRED" = "0" ] && [ "$PEND_ONBATTERY" = "0" ]; then
			PEND_ONBATTERY=$((NOW + ON_BATTERY_DELAY))
			if [ "$ON_BATTERY_DELAY" -gt 0 ]; then
				log "mains lost (ups.status='$STATUS_RAW'): on-battery hook in ${ON_BATTERY_DELAY}s"
			fi
		fi

		if [ "$PEND_ONBATTERY" != "0" ] && [ "$ONBATTERY_FIRED" = "0" ] && [ "$NOW" -ge "$PEND_ONBATTERY" ]; then
			DUE_ONBATTERY=1
		fi

		# ---- low battery (priority over on-battery) ---------------------
		if [ "$LOW_BATTERY_ENABLED" = "1" ] && [ "$LOW_COND" = "1" ] && [ "$LOWBATTERY_FIRED" = "0" ]; then
			if [ "$PEND_LOWBAT" = "0" ]; then
				PEND_LOWBAT=$((NOW + LOW_BATTERY_DELAY))
				if [ "$LOW_BATTERY_DELAY" -gt 0 ]; then
					log "battery low (ups.status='$STATUS_RAW' charge='${CHARGE:--}'): on-lowbattery hook in ${LOW_BATTERY_DELAY}s"
				fi
			fi
		fi

		if [ "$PEND_LOWBAT" != "0" ] && [ "$LOWBATTERY_FIRED" = "0" ] && [ "$NOW" -ge "$PEND_LOWBAT" ]; then
			DUE_LOWBAT=1
		elif [ "$PEND_LOWBAT" != "0" ] && [ "$LOWBATTERY_FIRED" = "0" ] && [ "$LOW_COND" = "0" ]; then
			log "battery is no longer low, cancelling the on-lowbattery hook"
			PEND_LOWBAT=0
		fi
	else
		# ---- mains restored ---------------------------------------------
		if [ "$PEND_ONBATTERY" != "0" ] && [ "$ONBATTERY_FIRED" = "0" ]; then
			log "mains restored before the on-battery delay elapsed, cancelling it"
			PEND_ONBATTERY=0
		fi

		if [ "$PEND_LOWBAT" != "0" ]; then
			log "mains restored, cancelling the pending on-lowbattery hook"
			PEND_LOWBAT=0
		fi

		# A short outage that never reached the on-battery delay did not
		# really end yet: forget the low battery flag of that aborted outage.
		if [ "$STATE" = "online" ]; then
			LOWBATTERY_FIRED=0
		fi

		if [ "$STATE" = "onbattery" ] && [ "$PEND_ONLINE" = "0" ]; then
			PEND_ONLINE=$((NOW + ON_LINE_DELAY))
			if [ "$ON_LINE_DELAY" -gt 0 ]; then
				log "mains restored (ups.status='$STATUS_RAW'): on-line hook in ${ON_LINE_DELAY}s"
			fi
		fi

		if [ "$PEND_ONLINE" != "0" ] && [ "$NOW" -ge "$PEND_ONLINE" ]; then
			DUE_ONLINE=1
		fi
	fi

	# Persist the outcome before running hooks: a hook may power the router
	# off, and a reboot must not replay the same event.
	if [ "$DUE_LOWBAT" = "1" ]; then
		LOWBATTERY_FIRED=1
		PEND_LOWBAT=0
	fi

	if [ "$DUE_ONBATTERY" = "1" ]; then
		ONBATTERY_FIRED=1
		PEND_ONBATTERY=0
		STATE=onbattery
	fi

	if [ "$DUE_ONLINE" = "1" ]; then
		STATE=online
		ONBATTERY_FIRED=0
		LOWBATTERY_FIRED=0
		PEND_ONLINE=0
	fi

	UPDATED="$NOW"
	save_state

	if [ "$DUE_LOWBAT" = "1" ]; then
		fire_event on-lowbattery
	fi

	if [ "$DUE_ONBATTERY" = "1" ]; then
		fire_event on-battery
	fi

	if [ "$DUE_ONLINE" = "1" ]; then
		fire_event on-line
	fi
}

show_status() {
	load_state
	load_settings

	printf 'state: %s\n' "${STATE:-<uninitialised>}"
	printf 'enabled: %s\n' "$ENABLED"
	printf 'config_enabled: %s\n' "${CONFIG_ENABLED:-<unset>}"
	printf 'onbattery_fired: %s\n' "$ONBATTERY_FIRED"
	printf 'lowbattery_fired: %s\n' "$LOWBATTERY_FIRED"
	printf 'pending on-battery: %s\n' "$PEND_ONBATTERY"
	printf 'pending on-line: %s\n' "$PEND_ONLINE"
	printf 'pending on-lowbattery: %s\n' "$PEND_LOWBAT"
	printf 'poll_interval: %s\n' "$POLL_INTERVAL"
	printf 'on_battery_delay: %s\n' "$ON_BATTERY_DELAY"
	printf 'on_line_delay: %s\n' "$ON_LINE_DELAY"
	printf 'hook_timeout: %s\n' "$HOOK_TIMEOUT"
	printf 'low_battery_enabled: %s\n' "$LOW_BATTERY_ENABLED"
	printf 'low_battery_charge: %s\n' "$LOW_BATTERY_CHARGE"
	printf 'low_battery_delay: %s\n' "$LOW_BATTERY_DELAY"
	printf 'fire_on_start: %s\n' "$FIRE_ON_START"
	printf 'ups_name: %s\n' "$UPS_NAME"
	printf 'state_file: %s\n' "$STATE_FILE"
	printf 'events_log: %s\n' "$EVENTS_LOG"
}

# ------------------------------------------------------------------ #
# Instance lock                                                       #
# ------------------------------------------------------------------ #

release_instance_lock() {
	[ -n "$LOCK_HELD" ] || return 0

	owner="$(cat "$LOCK_PATH/pid" 2>/dev/null || echo "")"
	if [ "$owner" = "$$" ]; then
		rm -rf "$LOCK_PATH"
	fi

	LOCK_HELD=""
}

acquire_instance_lock() {
	mkdir -p "$(dirname "$LOCK_PATH")" 2>/dev/null || true

	if mkdir "$LOCK_PATH" 2>/dev/null; then
		printf '%s\n' "$$" > "$LOCK_PATH/pid"
		LOCK_HELD=1
		return 0
	fi

	owner="$(cat "$LOCK_PATH/pid" 2>/dev/null || echo "")"

	if [ -n "$owner" ] && kill -0 "$owner" 2>/dev/null; then
		log "another event daemon is already running (pid $owner)"
		return 1
	fi

	log "removing stale event daemon lock (pid '${owner}')"
	rm -rf "$LOCK_PATH"

	if mkdir "$LOCK_PATH" 2>/dev/null; then
		printf '%s\n' "$$" > "$LOCK_PATH/pid"
		LOCK_HELD=1
		return 0
	fi

	log "unable to acquire lock $LOCK_PATH"
	return 1
}

shutdown() {
	[ -n "$HOOK_PID" ] && stop_hook "$HOOK_PID"
	release_instance_lock
	log "daemon stopping"
	exit 0
}

main() {
	for arg in "$@"; do
		case "$arg" in
		--once)
			ONCE=1
			;;
		--status)
			SHOW_STATUS=1
			;;
		--help|-h)
			usage
			exit 0
			;;
		*)
			log "unknown argument '$arg'"
			usage >&2
			exit 2
			;;
		esac
	done

	mkdir -p "$LOG_DIR" 2>/dev/null || true
	load_state

	if [ "$SHOW_STATUS" = "1" ]; then
		show_status
		exit 0
	fi

	if [ "$ONCE" = "1" ]; then
		poll_cycle
		exit 0
	fi

	acquire_instance_lock || exit 1
	trap 'shutdown' TERM INT HUP

	load_settings
	log "daemon started: ups='$UPS_NAME' poll_interval=${POLL_INTERVAL}s on_battery_delay=${ON_BATTERY_DELAY}s on_line_delay=${ON_LINE_DELAY}s hook_timeout=${HOOK_TIMEOUT}s"

	while :; do
		poll_cycle
		sleep "$POLL_INTERVAL" &
		wait $! 2>/dev/null || true
	done
}

main "$@"