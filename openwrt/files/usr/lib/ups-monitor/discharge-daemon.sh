#!/bin/sh
# SPDX-License-Identifier: MIT
# Copyright (C) 2026 ospfx
#
# Periodic battery self-test ("shallow" maintenance test) for
# luci-app-ups-monitor.
#
# Reads /etc/config/ups_monitor (section 'discharge'). When the configured
# interval has elapsed and the configured hour has been reached, the daemon
# sends a *shallow* battery self-test command (default
# 'test.battery.start.quick') and then watches ups.status / battery.charge for
# at most max_minutes minutes. 'test.battery.stop' is always sent when the
# self-test times out, the battery runs low or the UPS becomes unreachable.
#
# A deep discharge ('test.battery.start.deep') is deliberately never scheduled
# here: it drains the battery and must stay a manual, supervised action.
#
# Usage:
#   discharge-daemon.sh              daemon loop, checks every 15 minutes
#   discharge-daemon.sh --once       single scheduled check (debug / cron)
#   discharge-daemon.sh --run-now    manual run, ignores schedule + enabled
#   discharge-daemon.sh --help
#
# --once and --run-now accept --verbose to log the "nothing to do" reasons.
#
# Every action is logged with 'logger -t ups-discharge'. The result is stored
# in /etc/config/ups_monitor (last_run / last_result).
#
# Environment overrides (testing only, defaults are correct on the router):
#   UPS_DISCHARGE_MONITOR_INTERVAL  seconds between two status polls (25)
#   UPS_DISCHARGE_LOCK              lock path (/var/run/ups-discharge.lock)

set -u

CONFIG="ups_monitor"
SECTION="discharge"
DEFAULT_UPS="ups"
CHECK_INTERVAL=900
MONITOR_INTERVAL="${UPS_DISCHARGE_MONITOR_INTERVAL:-25}"
LOCK_PATH="${UPS_DISCHARGE_LOCK:-/var/run/ups-discharge.lock}"
# Only these commands may be scheduled: no deep discharge, ever.
COMMAND_DEFAULT="test.battery.start.quick"
COMMAND_ALLOWED="test.battery.start.quick test.battery.start"

VERBOSE=0
RUN_NOW=0
ONCE=0
LOCK_HELD=""

log() {
	logger -t ups-discharge "$*" 2>/dev/null || echo "ups-discharge: $*" >&2
}

# Log only when the caller asked for verbose output (--once --verbose).
log_skip() {
	[ "$VERBOSE" = "1" ] || return 0
	log "$*"
}

usage() {
	cat <<EOF
Usage: $0 [--once] [--run-now] [--verbose] [--help]

  (no argument)  run the periodic self-test scheduler forever (procd)
  --once         run a single scheduled check and exit
  --run-now      run the self-test immediately, ignoring enabled + interval
  --verbose      also log why a check was skipped (with --once / --run-now)
  --help         show this help
EOF
}

now_epoch() {
	date +%s 2>/dev/null || echo 0
}

current_hour() {
	hour="$(date +%H 2>/dev/null)" || hour=""
	hour="${hour#0}"
	[ -n "$hour" ] || hour=0
	printf '%s' "$hour"
}

strip_leading_zeros() {
	value="$(printf '%s' "$1" | sed 's/^0*//')"
	[ -n "$value" ] || value=0
	printf '%s' "$value"
}

# Coerce "$1" to an integer inside [$3,$4], falling back to "$2".
to_int() {
	value="$(printf '%s' "$1")"
	fallback="$2"
	min="$3"
	max="$4"

	case "$value" in
	''|*[!0-9]*)
		printf '%s' "$fallback"
		return 0
		;;
	esac

	value="$(strip_leading_zeros "$value")"

	if [ "$value" -lt "$min" ]; then
		printf '%s' "$min"
	elif [ "$value" -gt "$max" ]; then
		printf '%s' "$max"
	else
		printf '%s' "$value"
	fi
}

uci_get() {
	uci -q get "$CONFIG.$SECTION.$1" 2>/dev/null || true
}

load_settings() {
	ENABLED="$(uci_get enabled)"
	[ -n "$ENABLED" ] || ENABLED=0

	INTERVAL_DAYS="$(to_int "$(uci_get interval_days)" 90 1 3650)"
	RUN_HOUR="$(to_int "$(uci_get run_hour)" 3 0 23)"
	MAX_MINUTES="$(to_int "$(uci_get max_minutes)" 5 1 120)"
	MIN_CHARGE="$(to_int "$(uci_get min_charge)" 80 50 100)"
	STOP_CHARGE="$(to_int "$(uci_get stop_charge)" 50 20 100)"
	LAST_RUN="$(to_int "$(uci_get last_run)" 0 0 2000000000)"
	LAST_RESULT="$(uci_get last_result)"

	DRY_RUN="$(uci_get dry_run)"
	[ "$DRY_RUN" = "1" ] || DRY_RUN=0

	UPS_NAME="$(uci_get ups_name)"
	[ -n "$UPS_NAME" ] || UPS_NAME="$DEFAULT_UPS"

	case "$UPS_NAME" in
	*[!A-Za-z0-9_.-]*)
		log "ignoring invalid ups_name, using $DEFAULT_UPS"
		UPS_NAME="$DEFAULT_UPS"
		;;
	esac

	COMMAND="$(uci_get command)"
	[ -n "$COMMAND" ] || COMMAND="$COMMAND_DEFAULT"

	case " $COMMAND_ALLOWED " in
	*" $COMMAND "*) ;;
	*)
		log "ignoring unsupported command '$COMMAND', using $COMMAND_DEFAULT"
		COMMAND="$COMMAND_DEFAULT"
		;;
	esac
}

# NUT account used for upscmd: the 'admin' user from /etc/config/nut_server
# when present, otherwise the first configured user, otherwise admin/admin.
load_credentials() {
	UPS_USER=""
	UPS_PASS=""
	nut_ref=""

	if uci -q get "nut_server.admin" >/dev/null 2>&1; then
		nut_ref="admin"
	else
		nut_ref="$(uci -q show nut_server 2>/dev/null | sed -n 's/^nut_server\.\([^.=]*\)=user$/\1/p' | head -n 1)"
	fi

	if [ -n "$nut_ref" ]; then
		UPS_USER="$(uci -q get "nut_server.$nut_ref.username" 2>/dev/null || true)"
		UPS_PASS="$(uci -q get "nut_server.$nut_ref.password" 2>/dev/null || true)"
	fi

	[ -n "$UPS_USER" ] || UPS_USER="admin"
	[ -n "$UPS_PASS" ] || UPS_PASS="admin"
}

ups_read() {
	upsc "$UPS_NAME" "$1" 2>/dev/null | head -n 1
}

release_lock() {
	[ -n "$LOCK_HELD" ] || return 0

	lock_owner="$(cat "$LOCK_PATH/pid" 2>/dev/null || echo "")"
	if [ "$lock_owner" = "$$" ]; then
		rm -rf "$LOCK_PATH"
	fi

	LOCK_HELD=""
}

acquire_lock() {
	if mkdir "$LOCK_PATH" 2>/dev/null; then
		printf '%s\n' "$$" > "$LOCK_PATH/pid"
		LOCK_HELD=1
		trap 'release_lock' EXIT INT TERM HUP
		return 0
	fi

	lock_owner="$(cat "$LOCK_PATH/pid" 2>/dev/null || echo "")"

	if [ -n "$lock_owner" ] && kill -0 "$lock_owner" 2>/dev/null; then
		log "skip: another battery self-test is already running (pid $lock_owner)"
		return 1
	fi

	# The lock owner is gone: recover from a stale lock.
	log "removing stale battery self-test lock (pid '${lock_owner}')"
	rm -rf "$LOCK_PATH"

	if mkdir "$LOCK_PATH" 2>/dev/null; then
		printf '%s\n' "$$" > "$LOCK_PATH/pid"
		LOCK_HELD=1
		trap 'release_lock' EXIT INT TERM HUP
		return 0
	fi

	log "skip: unable to acquire lock $LOCK_PATH"
	return 1
}

store_option() {
	uci -q set "$CONFIG.$SECTION.$1=$2" 2>/dev/null || log "failed to store $1"
}

# Persist last_run / last_result. Called on every outcome that must not be
# retried in the same hour, including failures.
record_result() {
	result="$(printf '%s' "$1" | tr -d '\r\n' | cut -c1-120)"
	now="$(now_epoch)"

	store_option last_run "$now"
	store_option last_result "$result"
	uci -q commit "$CONFIG" 2>/dev/null || log "failed to commit $CONFIG"

	log "recorded last_run=$now last_result=${result:-<empty>}"
}

# Only advance the schedule (used when last_run was never set).
record_seed() {
	now="$(now_epoch)"

	store_option last_run "$now"
	uci -q commit "$CONFIG" 2>/dev/null || log "failed to commit $CONFIG"

	log "seeded schedule with last_run=$now, the first self-test runs after ${INTERVAL_DAYS}d"
}

# Run a NUT instant command. Honours dry_run and never leaks the password.
send_upscmd() {
	command="$1"

	if [ "$DRY_RUN" = "1" ]; then
		log "[dry-run] would run: upscmd -u '$UPS_USER' -p '***' '$UPS_NAME' '$command'"
		return 0
	fi

	output="$(upscmd -u "$UPS_USER" -p "$UPS_PASS" "$UPS_NAME" "$command" 2>&1)"
	status=$?

	output="$(printf '%s' "$output" | tr '\n' ' ')"

	if [ "$status" -ne 0 ]; then
		log "upscmd '$command' failed (exit $status): $output"
		return 1
	fi

	log "upscmd '$command' accepted: $output"
	return 0
}

# Safety gate: mains power present and enough charge in the battery.
precheck() {
	status_raw="$(ups_read ups.status)"

	if [ -z "$status_raw" ]; then
		log "skip: cannot read ups.status from UPS '$UPS_NAME'"
		return 1
	fi

	case " $status_raw " in
	*" OL "*) ;;
	*)
		log "skip: UPS is not on mains power (ups.status='$status_raw')"
		return 1
		;;
	esac

	case " $status_raw " in
	*" TEST "*)
		log "skip: a battery test is already in progress (ups.status='$status_raw')"
		return 1
		;;
	esac

	charge="$(ups_read battery.charge)"

	if [ -z "$charge" ]; then
		log "skip: UPS does not report battery.charge, refusing to self-test"
		return 1
	fi

	case "$charge" in
	*[!0-9.]*)
		log "skip: unparsable battery.charge='$charge'"
		return 1
		;;
	esac

	charge_int="$(strip_leading_zeros "${charge%%.*}")"

	if [ "$charge_int" -lt "$MIN_CHARGE" ]; then
		log "skip: battery.charge=${charge}% is below min_charge=${MIN_CHARGE}%"
		return 1
	fi

	log "precheck ok: ups.status='$status_raw' battery.charge=${charge}%"
	return 0
}

# Watch the self-test. Sets MONITOR_REASON and MONITOR_STOP_NEEDED.
monitor_self_test() {
	MONITOR_REASON=""
	MONITOR_STOP_NEEDED=1
	seen_on_battery=0
	unreadable=0
	deadline=$(( $(now_epoch) + MAX_MINUTES * 60 ))

	while :; do
		if [ "$(now_epoch)" -ge "$deadline" ]; then
			MONITOR_REASON="stopped_timeout"
			return 0
		fi

		sleep "$MONITOR_INTERVAL"

		status_raw="$(ups_read ups.status)"

		if [ -z "$status_raw" ]; then
			unreadable=$((unreadable + 1))
			log "warning: ups.status is unreadable ($unreadable)"
			if [ "$unreadable" -ge 2 ]; then
				MONITOR_REASON="stopped_unreachable"
				return 0
			fi
			continue
		fi

		unreadable=0

		case " $status_raw " in
		*" LB "*)
			MONITOR_REASON="stopped_low_battery"
			return 0
			;;
		esac

		charge="$(ups_read battery.charge)"

		case "$charge" in
		''|*[!0-9.]*) ;;
		*)
			charge_int="$(strip_leading_zeros "${charge%%.*}")"
			if [ "$charge_int" -le "$STOP_CHARGE" ]; then
				MONITOR_REASON="stopped_stop_charge"
				return 0
			fi
			;;
		esac

		case " $status_raw " in
		*" OB "*)
			seen_on_battery=1
			;;
		*" OL "*)
			if [ "$seen_on_battery" = "1" ]; then
				# The UPS came back to mains power: the self-test ended
				# on its own, no stop command is needed.
				MONITOR_REASON="completed"
				MONITOR_STOP_NEEDED=0
				return 0
			fi
			;;
		esac
	done
}

run_self_test() {
	load_credentials

	acquire_lock || return 1

	if ! precheck; then
		release_lock
		return 1
	fi

	log "starting scheduled battery self-test: command='$COMMAND' ups='$UPS_NAME' interval_days=$INTERVAL_DAYS max_minutes=$MAX_MINUTES min_charge=$MIN_CHARGE stop_charge=$STOP_CHARGE dry_run=$DRY_RUN"

	if [ "$DRY_RUN" = "1" ]; then
		log "[dry-run] no command is sent and no monitoring happens"
		record_result "dry_run"
		release_lock
		return 0
	fi

	if ! send_upscmd "$COMMAND"; then
		record_result "failed_start"
		release_lock
		return 1
	fi

	monitor_self_test

	if [ "$MONITOR_STOP_NEEDED" = "1" ]; then
		if send_upscmd "test.battery.stop"; then
			log "battery self-test finished: $MONITOR_REASON (test.battery.stop sent)"
			record_result "$MONITOR_REASON"
		else
			log "battery self-test finished: $MONITOR_REASON but test.battery.stop failed"
			record_result "failed_stop"
			release_lock
			return 1
		fi
	else
		log "battery self-test finished: $MONITOR_REASON (UPS already back on mains)"
		record_result "$MONITOR_REASON"
	fi

	release_lock
	return 0
}

check_schedule() {
	load_settings

	if [ "$ENABLED" != "1" ]; then
		log_skip "skip: periodic battery self-test is disabled"
		return 0
	fi

	hour="$(current_hour)"

	if [ "$hour" -ne "$RUN_HOUR" ]; then
		log_skip "skip: current hour $hour does not match run_hour $RUN_HOUR"
		return 0
	fi

	interval_seconds=$((INTERVAL_DAYS * 86400))

	if [ "$LAST_RUN" -le 0 ]; then
		log_skip "skip: last_run is not set yet"
		record_seed
		return 0
	fi

	elapsed=$(( $(now_epoch) - LAST_RUN ))
	[ "$elapsed" -ge 0 ] || elapsed=0

	if [ "$elapsed" -lt "$interval_seconds" ]; then
		log_skip "skip: not due yet (elapsed=${elapsed}s interval=${interval_seconds}s)"
		return 0
	fi

	log "periodic battery self-test is due (elapsed=${elapsed}s >= ${interval_seconds}s)"
	run_self_test
}

main() {
	for arg in "$@"; do
		case "$arg" in
		--once)
			ONCE=1
			;;
		--run-now)
			RUN_NOW=1
			;;
		--verbose|-v)
			VERBOSE=1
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

	if [ "$RUN_NOW" = "1" ]; then
		load_settings
		log "manual battery self-test requested (--run-now)"
		run_self_test
		exit $?
	fi

	if [ "$ONCE" = "1" ]; then
		check_schedule
		exit 0
	fi

	log "daemon started: checking every ${CHECK_INTERVAL}s"
	trap 'log "daemon stopping"; exit 0' TERM INT HUP

	while :; do
		check_schedule
		sleep "$CHECK_INTERVAL" &
		wait $! 2>/dev/null || true
	done
}

main "$@"
