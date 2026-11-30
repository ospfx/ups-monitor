'use strict';

import * as fs from 'fs';

const DEFAULT_UPS = 'ups';

function upsc(name, key) {
	let handle = fs.popen(sprintf('/usr/bin/upsc %s %s 2>/dev/null', name, key));

	if (!handle)
		return '';

	let value = handle.read('all');
	handle.close();

	return trim(value ?? '');
}

// Run upsc and also report whether the UPS really supports the variable.
// upsc exits non-zero (and prints "Variable not supported by UPS" on stderr)
// for variables the driver does not implement, so the exit code is the only
// reliable way to tell "unsupported" from "empty value".
function upsc_probe(name, key) {
	let handle = fs.popen(sprintf('/usr/bin/upsc %s %s 2>/dev/null', name, key));

	if (!handle)
		return { value: '', supported: false };

	let value = handle.read('all');
	let exit_code = handle.close();

	return {
		value: trim(value ?? ''),
		supported: (exit_code == 0)
	};
}

function num(value, fallback) {
	if (!match(value ?? '', /^-?[0-9]+(\.[0-9]+)?$/))
		return fallback;

	return +value;
}

function normalize_name(name) {
	return match(name ?? '', /^[A-Za-z0-9_.-]+$/) ? name : DEFAULT_UPS;
}

function get_data(name) {
	name = normalize_name(name);

	let status_raw = upsc(name, 'ups.status');
	let status_text = ' ' + status_raw + ' ';
	let status = 'unknown';

	if (match(status_text, / OL /))
		status = 'online';
	else if (match(status_text, / OB /))
		status = 'onbatt';
	else if (match(status_text, / OFF /))
		status = 'offline';

	let load = num(upsc(name, 'ups.load'), 0);
	let realpower = num(upsc(name, 'ups.realpower'), 0);
	let nominal = num(upsc(name, 'ups.realpower.nominal'), 0);
	let power = 0;

	if (realpower > 0)
		power = int(realpower);
	else if (nominal > 0)
		power = int(nominal * load / 100);

	let input_voltage = num(upsc(name, 'input.voltage'), 0);
	let input_frequency = num(upsc(name, 'input.frequency'), 0);
	let temperature = upsc(name, 'battery.temperature');

	let battery = {
		charge: num(upsc(name, 'battery.charge'), 0),
		runtime: num(upsc(name, 'battery.runtime'), 0),
		voltage: num(upsc(name, 'battery.voltage'), 0)
	};

	if (length(temperature))
		battery.temperature = num(temperature, 0);

	// Some drivers (e.g. blazer_usb on Megatec/Q1 hardware) do not implement
	// ups.beeper.status / ups.test.result at all; upsc then fails instead of
	// returning an empty value, which lets the UI tell "unsupported" apart
	// from "not reported yet".
	let beeper_probe = upsc_probe(name, 'ups.beeper.status');
	let test_probe = upsc_probe(name, 'ups.test.result');

	return {
		name: name,
		status: status,
		battery: battery,
		input: {
			voltage: input_voltage,
			frequency: input_frequency
		},
		output: {
			voltage: num(upsc(name, 'output.voltage'), input_voltage),
			frequency: num(upsc(name, 'output.frequency'), input_frequency),
			load: load,
			power: power
		},
		device: {
			manufacturer: upsc(name, 'device.mfr'),
			model: upsc(name, 'device.model'),
			serial: upsc(name, 'device.serial'),
			type: 'ups'
		},
		beeper: {
			status: beeper_probe.value,
			supported: beeper_probe.supported
		},
		test: {
			result: test_probe.value,
			supported: test_probe.supported
		},
		// Raw ups.status, e.g. 'OL TEST'. The dashboard uses it to detect a
		// running battery test even when ups.test.result is unavailable.
		statusRaw: status_raw,
		alarm: upsc(name, 'ups.alarm'),
		lastUpdate: time() * 1000
	};
}

function action_data() {
	let query = http.getenv('QUERY_STRING') ?? '';
	let name = DEFAULT_UPS;

	for (let part in split(query, '&')) {
		let pair = split(part, '=');

		if (pair[0] == 'ups' && length(pair[1])) {
			name = pair[1];
			break;
		}
	}

	http.prepare_content('application/json; charset=UTF-8');
	http.write_json(get_data(name));
}


function get_commands(name) {
	name = normalize_name(name);
	
	let handle = fs.popen(sprintf('/usr/bin/upscmd -l %s 2>/dev/null', name));
	
	if (!handle)
		return [];
	
	let output = handle.read('all');
	handle.close();
	
	if (!output)
		return [];
	
	let commands = [];
	let lines = split(output, '\n');
	let in_list = false;
	
	for (let line in lines) {
		line = trim(line);
		
		if (match(line, /^Instant commands supported/)) {
			in_list = true;
			continue;
		}
		
		if (!in_list || !length(line))
			continue;
		
		let parts = split(line, ' - ');
		if (length(parts) >= 2) {
			push(commands, {
				name: trim(parts[0]),
				description: trim(parts[1])
			});
		}
	}
	
	return commands;
}

// NUT account used for instant commands. The stock nut_server schema keeps
// the credentials in a 'user' section; prefer the one named 'admin' (or whose
// username is 'admin') and fall back to the first configured user.
function uci_get(config, section, option) {
	let handle = fs.popen(sprintf("uci -q get '%s.%s.%s' 2>/dev/null", config, section, option));

	if (!handle)
		return null;

	let value = handle.read('all');
	handle.close();

	return trim(value ?? '');
}

// Quote a value so it can be passed to the shell as a single word.
function shell_quote(value) {
	let str = sprintf('%s', value ?? '');
	let quoted = '';
	let i = 0;

	while (i < length(str)) {
		let ch = substr(str, i, 1);

		if (ch == "'")
			quoted = quoted + "'\\''";
		else
			quoted = quoted + ch;

		i++;
	}

	return "'" + quoted + "'";
}

function uci_set(key, value) {
	return system(sprintf('uci -q set %s=%s 2>/dev/null', shell_quote(key), shell_quote(value))) == 0;
}

function uci_add_list(key, value) {
	return system(sprintf('uci -q add_list %s=%s 2>/dev/null', shell_quote(key), shell_quote(value))) == 0;
}

function uci_delete(key) {
	system(sprintf('uci -q delete %s 2>/dev/null', shell_quote(key)));
}

function uci_sections() {
	let sections = [];
	let handle = fs.popen('uci -q show nut_server 2>/dev/null');

	if (!handle)
		return sections;

	let output = handle.read('all');
	handle.close();

	for (let line in split(output ?? '', '\n')) {
		let m = match(trim(line), /^nut_server\.([^.=]+)=([A-Za-z0-9_]+)$/);

		if (m)
			push(sections, { ref: m[1], type: m[2] });
	}

	return sections;
}

function section_exists(sections, ref) {
	for (let section in sections)
		if (section.ref == ref)
			return true;

	return false;
}

function first_section(sections, type_name) {
	for (let section in sections)
		if (section.type == type_name)
			return section;

	return null;
}

function valid_section_ref(ref) {
	return match(ref ?? '', /^[A-Za-z0-9_.-]+$/);
}

function parse_port(value) {
	let str = sprintf('%s', value ?? '');

	if (!match(str, /^[0-9]+$/))
		return 0;

	return int(str);
}

function nut_credentials() {
	let reference = null;
	let fallback = null;

	for (let section in uci_sections()) {
		if (section.type != 'user')
			continue;

		let username = uci_get('nut_server', section.ref, 'username') || section.ref;

		if (username == 'admin' || section.ref == 'admin')
			reference = section.ref;
		else if (fallback == null)
			fallback = section.ref;
	}

	if (reference == null)
		reference = fallback;

	let username = '';
	let password = '';

	if (reference != null) {
		username = uci_get('nut_server', reference, 'username') || reference;
		password = uci_get('nut_server', reference, 'password') || '';
	}

	return {
		username: length(username) ? username : 'admin',
		password: length(password) ? password : 'admin'
	};
}

function run_command(name, command) {
	name = normalize_name(name);
	
	if (!match(command ?? '', /^[a-zA-Z0-9._-]+$/))
		return { success: false, error: 'Invalid command name' };

	let credentials = nut_credentials();
	
	let handle = fs.popen(sprintf('/usr/bin/upscmd -u %s -p %s %s %s 2>&1', shell_quote(credentials.username), shell_quote(credentials.password), name, command));
	
	if (!handle)
		return { success: false, error: 'Failed to execute command' };
	
	let output = handle.read('all');
	let exit_code = handle.close();
	
	if (exit_code == 0)
		return { success: true, message: trim(output) };
	else
		return { success: false, error: trim(output) };
}

function action_commands() {
	let query = http.getenv('QUERY_STRING') ?? '';
	let name = DEFAULT_UPS;
	
	for (let part in split(query, '&')) {
		let pair = split(part, '=');
		
		if (pair[0] == 'ups' && length(pair[1])) {
			name = pair[1];
			break;
		}
	}
	
	http.prepare_content('application/json; charset=UTF-8');
	http.write_json({ commands: get_commands(name) });
}

function action_run_command() {
	let query = http.getenv('QUERY_STRING') ?? '';
	let name = DEFAULT_UPS;
	let command = '';
	
	for (let part in split(query, '&')) {
		let pair = split(part, '=');
		
		if (pair[0] == 'ups' && length(pair[1]))
			name = pair[1];
		else if (pair[0] == 'command' && length(pair[1]))
			command = pair[1];
	}
	
	http.prepare_content('application/json; charset=UTF-8');
	http.write_json(run_command(name, command));
}


const DISCHARGE_CONFIG = 'ups_monitor';
const DISCHARGE_SECTION = 'discharge';
// The scheduler only ever runs a shallow self-test. A deep discharge stays a
// manual, supervised action and is intentionally not accepted here.
const DISCHARGE_DEFAULT_COMMAND = 'test.battery.start.quick';
const DISCHARGE_COMMANDS = [ 'test.battery.start.quick', 'test.battery.start' ];

function discharge_get(option) {
	return uci_get(DISCHARGE_CONFIG, DISCHARGE_SECTION, option);
}

function bounded_int(value, fallback, min, max) {
	if (value == null)
		return fallback;

	let text = trim(sprintf('%s', value));

	if (!match(text, /^[0-9]+$/))
		return fallback;

	let number = int(text);

	if (number < min || number > max)
		return fallback;

	return number;
}

function discharge_int(option, fallback, min, max) {
	return bounded_int(discharge_get(option), fallback, min, max);
}

function discharge_flag(option) {
	return (discharge_get(option) ?? '') == '1';
}

function normalize_discharge_command(value) {
	let command = trim(sprintf('%s', value ?? ''));

	for (let allowed in DISCHARGE_COMMANDS)
		if (command == allowed)
			return command;

	return DISCHARGE_DEFAULT_COMMAND;
}

function get_discharge_config() {
	let last_run = discharge_int('last_run', 0, 0, 2147483647);
	let interval_days = discharge_int('interval_days', 90, 1, 3650);
	let next_due = 0;

	if (last_run > 0)
		next_due = last_run + interval_days * 86400;

	return {
		enabled: discharge_flag('enabled'),
		interval_days: interval_days,
		run_hour: discharge_int('run_hour', 3, 0, 23),
		max_minutes: discharge_int('max_minutes', 5, 1, 120),
		min_charge: discharge_int('min_charge', 80, 50, 100),
		stop_charge: discharge_int('stop_charge', 50, 20, 100),
		command: normalize_discharge_command(discharge_get('command')),
		last_run: last_run,
		last_result: trim(sprintf('%s', discharge_get('last_result') ?? '')),
		next_due: next_due,
		dry_run: discharge_flag('dry_run'),
		ups_name: normalize_name(discharge_get('ups_name'))
	};
}

function validate_discharge(data) {
	if (type(data) != 'object')
		return 'Invalid battery self-test configuration';

	let ranges = {
		interval_days: [ 1, 3650 ],
		run_hour: [ 0, 23 ],
		max_minutes: [ 1, 120 ],
		min_charge: [ 50, 100 ],
		stop_charge: [ 20, 100 ]
	};

	for (let key in [ 'interval_days', 'run_hour', 'max_minutes', 'min_charge', 'stop_charge' ]) {
		let value = data[key];

		if (value == null || value == '')
			continue;

		let text = trim(sprintf('%s', value));

		if (!match(text, /^[0-9]+$/))
			return sprintf('Invalid %s value', key);

		let number = int(text);

		if (number < ranges[key][0] || number > ranges[key][1])
			return sprintf('Invalid %s range (%d-%d)', key, ranges[key][0], ranges[key][1]);
	}

	let command = trim(sprintf('%s', data.command ?? ''));

	if (length(command) && command != 'test.battery.start.quick' && command != 'test.battery.start')
		return 'Invalid battery self-test command';

	return null;
}

function save_discharge(data) {
	let error = validate_discharge(data);

	if (error)
		return error;

	let was_enabled = discharge_flag('enabled');

	// Create /etc/config/ups_monitor and the section when they are missing,
	// for example after upgrading from a build without this feature.
	uci_set(sprintf('%s.%s', DISCHARGE_CONFIG, DISCHARGE_SECTION), DISCHARGE_SECTION);

	let enabled = (data.enabled == true || data.enabled == 1 || data.enabled == '1');
	let interval_days = bounded_int(data.interval_days, 90, 1, 3650);
	let run_hour = bounded_int(data.run_hour, 3, 0, 23);
	let max_minutes = bounded_int(data.max_minutes, 5, 1, 120);
	let min_charge = bounded_int(data.min_charge, 80, 50, 100);
	let stop_charge = bounded_int(data.stop_charge, 50, 20, 100);
	let dry_run = discharge_flag('dry_run');

	// dry_run is a testing switch that the UI does not expose; keep the stored
	// value unless the request explicitly sets it.
	if (data.dry_run != null)
		dry_run = (data.dry_run == true || data.dry_run == 1 || data.dry_run == '1');

	uci_set('ups_monitor.discharge.enabled', enabled ? '1' : '0');
	uci_set('ups_monitor.discharge.interval_days', sprintf('%d', interval_days));
	uci_set('ups_monitor.discharge.run_hour', sprintf('%d', run_hour));
	uci_set('ups_monitor.discharge.max_minutes', sprintf('%d', max_minutes));
	uci_set('ups_monitor.discharge.min_charge', sprintf('%d', min_charge));
	uci_set('ups_monitor.discharge.stop_charge', sprintf('%d', stop_charge));
	uci_set('ups_monitor.discharge.command', normalize_discharge_command(data.command));
	uci_set('ups_monitor.discharge.ups_name', normalize_name(data.ups_name ?? DEFAULT_UPS));
	uci_set('ups_monitor.discharge.dry_run', dry_run ? '1' : '0');

	// last_run / last_result are owned by the daemon; only seed last_run when
	// the feature is switched on for the first time so it does not self-test
	// immediately after being enabled.
	let last_run = discharge_int('last_run', 0, 0, 2147483647);

	if (!was_enabled && enabled && last_run < 1)
		last_run = int(time());

	uci_set('ups_monitor.discharge.last_run', sprintf('%d', last_run));

	if (system('uci commit ups_monitor >/dev/null 2>&1') != 0)
		return 'Failed to commit battery self-test configuration';

	// Restart the scheduler so the new interval / hour is picked up at once.
	system('/etc/init.d/ups-discharge restart >/dev/null 2>&1');

	return null;
}

function action_run_discharge() {
	http.prepare_content('application/json; charset=UTF-8');

	let script = '/usr/lib/ups-monitor/discharge-daemon.sh';

	if (system(sprintf('test -f %s', shell_quote(script))) != 0) {
		http.write_json({
			success: false,
			accepted: false,
			error: 'Battery self-test daemon is not installed'
		});
		return;
	}

	// Detach the run so the CGI request returns immediately instead of
	// blocking until the self-test finished. The daemon keeps its own lock,
	// logging and UCI bookkeeping.
	system('( sh /usr/lib/ups-monitor/discharge-daemon.sh --run-now >/dev/null 2>&1 </dev/null & ) >/dev/null 2>&1');

	http.write_json({
		success: true,
		accepted: true,
		message: 'Battery self-test triggered'
	});
}

/* ------------------------------------------------------------------ */
/* Manual battery capacity evaluation                                  */
/* ------------------------------------------------------------------ */
/* The operator starts a deep discharge / mains outage themselves (the UI
 * never triggers one), then records the start and the end of the run here.
 * The stored estimate assumes a constant load and an inverter efficiency. */

function get_config() {
	let config = {
		drivers: [],
		upsd: {
			enabled: true,
			listen_address: '127.0.0.1',
			listen_port: 3493,
			runas: 'nut'
		},
		users: []
	};
	let sections = uci_sections();
	let listen_section = null;
	let upsd_section = null;

	for (let section in sections) {
		if (section.type == 'driver' || section.type == 'disabled_driver') {
			push(config.drivers, {
				name: section.ref,
				enabled: section.type == 'driver',
				driver: uci_get('nut_server', section.ref, 'driver') || 'usbhid-ups',
				port: uci_get('nut_server', section.ref, 'port') || 'auto',
				desc: uci_get('nut_server', section.ref, 'desc') || '',
				vendorid: uci_get('nut_server', section.ref, 'vendorid') || '',
				productid: uci_get('nut_server', section.ref, 'productid') || '',
				serial: uci_get('nut_server', section.ref, 'serial') || ''
			});
		}
		else if (section.type == 'user') {
			push(config.users, {
				name: section.ref,
				username: uci_get('nut_server', section.ref, 'username') || section.ref,
				password: uci_get('nut_server', section.ref, 'password') || '',
				actions: uci_get('nut_server', section.ref, 'actions') || '',
				instcmds: uci_get('nut_server', section.ref, 'instcmd') || '',
				upsmon: uci_get('nut_server', section.ref, 'upsmon') || ''
			});
		}
		else if (section.type == 'listen_address') {
			listen_section = section;
		}
		else if (section.type == 'upsd') {
			upsd_section = section;
		}
	}

	if (upsd_section) {
		config.upsd.enabled = uci_get('nut_server', upsd_section.ref, 'enabled') != '0';
		config.upsd.runas = uci_get('nut_server', upsd_section.ref, 'runas') || 'nut';
	}

	if (listen_section) {
		config.upsd.listen_address = uci_get('nut_server', listen_section.ref, 'address') || '::1';

		let port = parse_port(uci_get('nut_server', listen_section.ref, 'port'));

		if (port > 0)
			config.upsd.listen_port = port;
	}
	else if (upsd_section) {
		// Migrate legacy options from the pre-fix schema.
		let legacy_address = uci_get('nut_server', upsd_section.ref, 'listen_address');
		let legacy_port = parse_port(uci_get('nut_server', upsd_section.ref, 'listen_port'));

		if (length(legacy_address))
			config.upsd.listen_address = legacy_address;

		if (legacy_port > 0)
			config.upsd.listen_port = legacy_port;
	}

	config.discharge = get_discharge_config();

	return config;
}

function validate_config(config_data) {
	if (type(config_data) != 'object')
		return 'Invalid configuration data';

	if (type(config_data.drivers) == 'array') {
		for (let driver in config_data.drivers) {
			let name = sprintf('%s', driver.name ?? '');

			if (!valid_section_ref(name))
				return 'Invalid driver section name';

			if (!match(sprintf('%s', driver.driver ?? ''), /^[A-Za-z0-9_.-]+$/))
				return 'Invalid driver for UPS section ' + name;
		}
	}

	if (type(config_data.users) == 'array') {
		for (let user in config_data.users) {
			let name = sprintf('%s', user.name ?? '');

			if (!valid_section_ref(name))
				return 'Invalid user section name';
		}
	}

	if (type(config_data.discharge) == 'object') {
		let discharge_error = validate_discharge(config_data.discharge);

		if (discharge_error)
			return discharge_error;
	}

	if (type(config_data.upsd) == 'object') {
		let address = sprintf('%s', config_data.upsd.listen_address ?? '127.0.0.1');

		if (!match(address, /^[A-Za-z0-9_.:-]+$/))
			return 'Invalid upsd listen address';

		let port = parse_port(config_data.upsd.listen_port ?? 3493);

		if (port < 1 || port > 65535)
			return 'Invalid upsd listen port';

		let runas = sprintf('%s', config_data.upsd.runas ?? 'nut');

		if (!match(runas, /^[A-Za-z_][A-Za-z0-9_-]*$/))
			return 'Invalid upsd runas user';
	}

	return null;
}

function drivers_include_name(drivers, name) {
	for (let item in drivers)
		if (sprintf('%s', item.name ?? '') == name)
			return true;

	return false;
}

function save_config(config_data) {
	let error = validate_config(config_data);

	if (error)
		return { success: false, error: error };

	// Periodic battery self-test settings live in their own UCI file.
	if (type(config_data.discharge) == 'object') {
		let discharge_error = save_discharge(config_data.discharge);

		if (discharge_error)
			return { success: false, error: discharge_error };
	}

	let sections = uci_sections();

	// Driver (UPS) sections. The section type carries the enabled state so
	// the stock init script skips disabled UPSes without losing their options.
	if (type(config_data.drivers) == 'array') {
		for (let driver in config_data.drivers) {
			let name = sprintf('%s', driver.name);
			let enabled = (driver.enabled == false) ? false : true;
			let want_type = enabled ? 'driver' : 'disabled_driver';
			let exists = section_exists(sections, name);

			if (!exists)
				uci_set(sprintf('nut_server.%s', name), want_type);

			uci_set(sprintf('nut_server.%s.driver', name), sprintf('%s', driver.driver));
			uci_set(sprintf('nut_server.%s.port', name), sprintf('%s', driver.port ?? 'auto'));
			uci_set(sprintf('nut_server.%s.desc', name), sprintf('%s', driver.desc ?? ''));

			if (length(sprintf('%s', driver.vendorid ?? '')))
				uci_set(sprintf('nut_server.%s.vendorid', name), sprintf('%s', driver.vendorid));

			if (length(sprintf('%s', driver.productid ?? '')))
				uci_set(sprintf('nut_server.%s.productid', name), sprintf('%s', driver.productid));

			if (length(sprintf('%s', driver.serial ?? '')))
				uci_set(sprintf('nut_server.%s.serial', name), sprintf('%s', driver.serial));

			// Change the section type last so the section reference stays
			// valid for the option writes above.
			if (exists)
				uci_set(sprintf('nut_server.%s', name), want_type);

			// Renaming a UPS in the simple mode must not leave the old
			// "config driver" section (and its stale port) behind.
			let original = trim(sprintf('%s', driver.original_name ?? ''));

			if (length(original) && original != name && valid_section_ref(original)
			    && !drivers_include_name(config_data.drivers, original))
				uci_delete(sprintf('nut_server.%s', original));
		}
	}

	// upsd section: keep it named 'upsd' (required by the stock init script)
	// and never drop options such as runas, maxage or statepath.
	let upsd_section = first_section(sections, 'upsd');

	if (!upsd_section) {
		uci_set('nut_server.upsd', 'upsd');
		upsd_section = { ref: 'upsd', type: 'upsd' };
	}

	let upsd_config = (type(config_data.upsd) == 'object') ? config_data.upsd : {};
	let runas = sprintf('%s', upsd_config.runas ?? '');

	if (!length(runas))
		runas = uci_get('nut_server', upsd_section.ref, 'runas') || 'nut';

	uci_set(sprintf('nut_server.%s.runas', upsd_section.ref), runas);
	uci_set(sprintf('nut_server.%s.enabled', upsd_section.ref), upsd_config.enabled == false ? '0' : '1');

	if (type(config_data.upsd) == 'object') {
		// The upsd listen address is a separate 'config listen_address'
		// section in the stock UCI schema.
		let listen_section = first_section(sections, 'listen_address');
		let listen_ref = listen_section ? listen_section.ref : 'listen';

		uci_set(sprintf('nut_server.%s', listen_ref), 'listen_address');
		uci_set(sprintf('nut_server.%s.address', listen_ref), sprintf('%s', upsd_config.listen_address ?? '127.0.0.1'));
		uci_set(sprintf('nut_server.%s.port', listen_ref), sprintf('%d', parse_port(upsd_config.listen_port ?? 3493)));

		// Drop legacy options from the pre-fix schema.
		uci_delete(sprintf('nut_server.%s.listen_address', upsd_section.ref));
		uci_delete(sprintf('nut_server.%s.listen_port', upsd_section.ref));
	}

	// User sections.
	if (type(config_data.users) == 'array') {
		for (let user in config_data.users) {
			let name = sprintf('%s', user.name);
			let exists = section_exists(sections, name);
			let username = sprintf('%s', user.username ?? '');

			if (!length(username))
				username = name;

			if (!exists)
				uci_set(sprintf('nut_server.%s', name), 'user');

			uci_set(sprintf('nut_server.%s.username', name), username);
			uci_set(sprintf('nut_server.%s.password', name), sprintf('%s', user.password ?? ''));
			uci_set(sprintf('nut_server.%s.actions', name), sprintf('%s', user.actions ?? ''));

			// 'instcmd' is a UCI list in the stock schema; recreate it.
			uci_delete(sprintf('nut_server.%s.instcmd', name));
			uci_delete(sprintf('nut_server.%s.instcmds', name));

			let instcmds = trim(sprintf('%s', user.instcmds ?? ''));

			for (let instcmd in split(instcmds, ' ')) {
				instcmd = trim(instcmd);

				if (length(instcmd))
					uci_add_list(sprintf('nut_server.%s.instcmd', name), instcmd);
			}

			if (length(sprintf('%s', user.upsmon ?? '')))
				uci_set(sprintf('nut_server.%s.upsmon', name), sprintf('%s', user.upsmon));
			else
				uci_delete(sprintf('nut_server.%s.upsmon', name));
		}
	}

	let commit_result = system('uci commit nut_server >/dev/null 2>&1');

	if (commit_result != 0)
		return { success: false, error: 'Failed to commit UCI configuration' };

	// The stock nut-server init script regenerates /var/etc/nut/*.conf from
	// UCI. Keep the converter output out of the CGI response, otherwise
	// uhttpd rejects the mixed output and returns 502.
	let convert_result = system('/usr/lib/nut/uci-to-nut.sh >/dev/null 2>&1');

	if (convert_result != 0)
		return { success: false, error: 'Failed to convert UCI configuration' };

	let restart_result = system('/etc/init.d/nut-server restart >/dev/null 2>&1');

	if (restart_result != 0)
		return { success: false, error: 'Failed to restart NUT service' };

	return { success: true, message: 'Configuration saved and service restarted' };
}

/* ------------------------------------------------------------------ */
/* Periodic battery self-test (/etc/config/ups_monitor)                */
/* ------------------------------------------------------------------ */

const CAPACITY_DIR = '/etc/ups-monitor';
const CAPACITY_FILE = '/etc/ups-monitor/capacity.json';
const CAPACITY_HISTORY_MAX = 20;

function capacity_number(value, fallback) {
	if (value == null)
		return fallback;

	let text = trim(sprintf('%s', value));

	if (!match(text, /^-?[0-9]+(\.[0-9]+)?$/))
		return fallback;

	return +text;
}

function capacity_ups_name() {
	let name = DEFAULT_UPS;

	for (let part in split(http.getenv('QUERY_STRING') ?? '', '&')) {
		let pair = split(part, '=');

		if (pair[0] == 'ups' && length(pair[1])) {
			name = pair[1];
			break;
		}
	}

	return normalize_name(name);
}

function capacity_empty() {
	return { active: null, history: [] };
}

function capacity_load() {
	let handle = fs.popen(sprintf('cat %s 2>/dev/null', shell_quote(CAPACITY_FILE)));
	let text = '';

	if (handle) {
		text = handle.read('all');
		handle.close();
	}

	text = trim(text ?? '');

	// Cheap sanity check before handing the file to json(): a corrupted file
	// must not break the endpoint (the write path is atomic, so this is only
	// a safety net for files edited by hand).
	if (!length(text) || substr(text, 0, 1) != '{' || !match(text, /"active".*"history"/))
		return capacity_empty();

	let data = json(text);

	if (type(data) != 'object')
		return capacity_empty();

	return {
		active: (type(data.active) == 'object') ? data.active : null,
		history: (type(data.history) == 'array') ? data.history : []
	};
}

function capacity_float(value) {
	return sprintf('%.2f', capacity_number(value, 0));
}

function capacity_active_json(active) {
	return sprintf('{"start_ts":%d,"ups":"%s","load_w":%s,"efficiency":%s,"nominal_ah":%s,"nominal_wh":%s,"start_voltage":%s,"start_charge":%s}',
		int(capacity_number(active.start_ts, 0)),
		normalize_name(active.ups ?? DEFAULT_UPS),
		capacity_float(active.load_w),
		capacity_float(active.efficiency),
		capacity_float(active.nominal_ah),
		capacity_float(active.nominal_wh),
		capacity_float(active.start_voltage),
		capacity_float(active.start_charge));
}

function capacity_record_json(record) {
	return sprintf('{"start_ts":%d,"end_ts":%d,"duration_s":%d,"ups":"%s","load_w":%s,"efficiency":%s,"nominal_ah":%s,"nominal_wh":%s,"start_voltage":%s,"end_voltage":%s,"start_charge":%s,"end_charge":%s,"output_wh":%s,"battery_wh":%s,"avg_voltage":%s,"capacity_ah":%s,"percent_ah":%s,"percent_wh":%s}',
		int(capacity_number(record.start_ts, 0)),
		int(capacity_number(record.end_ts, 0)),
		int(capacity_number(record.duration_s, 0)),
		normalize_name(record.ups ?? DEFAULT_UPS),
		capacity_float(record.load_w),
		capacity_float(record.efficiency),
		capacity_float(record.nominal_ah),
		capacity_float(record.nominal_wh),
		capacity_float(record.start_voltage),
		capacity_float(record.end_voltage),
		capacity_float(record.start_charge),
		capacity_float(record.end_charge),
		capacity_float(record.output_wh),
		capacity_float(record.battery_wh),
		capacity_float(record.avg_voltage),
		capacity_float(record.capacity_ah),
		capacity_float(record.percent_ah),
		capacity_float(record.percent_wh));
}

function capacity_save(store) {
	let history = (type(store.history) == 'array') ? store.history : [];
	let records = [];
	let i = 0;

	while (i < length(history) && i < CAPACITY_HISTORY_MAX) {
		if (type(history[i]) == 'object')
			push(records, capacity_record_json(history[i]));
		i++;
	}

	let active_json = (type(store.active) == 'object') ? capacity_active_json(store.active) : 'null';
	let payload = sprintf('{"active":%s,"history":[%s]}', active_json, join(',', records));

	// Written through the shell like every other privileged operation in this
	// controller; the payload is shell_quote()d and the file is 0600 because it
	// lives under /etc. The write goes through a temporary file so a power loss
	// cannot leave a half written JSON behind.
	return system(sprintf('mkdir -p %s && printf %%s %s > %s.tmp && chmod 600 %s.tmp && mv %s.tmp %s',
		shell_quote(CAPACITY_DIR),
		shell_quote(payload),
		shell_quote(CAPACITY_FILE),
		shell_quote(CAPACITY_FILE),
		shell_quote(CAPACITY_FILE),
		shell_quote(CAPACITY_FILE))) == 0;
}

function capacity_history_response(store) {
	return {
		success: true,
		active: store.active,
		history: store.history
	};
}

function action_capacity_history() {
	http.prepare_content('application/json; charset=UTF-8');
	http.write_json(capacity_history_response(capacity_load()));
}

function action_capacity_start() {
	http.prepare_content('application/json; charset=UTF-8');

	let body = http.content();
	let request = (type(body) == 'string' && length(trim(body))) ? json(body) : null;

	if (type(request) != 'object')
		request = {};

	let load_w = capacity_number(request.load_w, 0);

	if (load_w < 1 || load_w > 10000) {
		http.write_json({ success: false, error: 'Invalid load (1-10000 W)' });
		return;
	}

	let efficiency = capacity_number(request.efficiency, 90);

	if (efficiency < 50 || efficiency > 100) {
		http.write_json({ success: false, error: 'Invalid efficiency (50-100 %)' });
		return;
	}

	let nominal_ah = capacity_number(request.nominal_ah, 0);
	let nominal_wh = capacity_number(request.nominal_wh, 0);

	if (nominal_ah < 0 || nominal_ah > 100000)
		nominal_ah = 0;

	if (nominal_wh < 0 || nominal_wh > 100000)
		nominal_wh = 0;

	let store = capacity_load();

	if (type(store.active) == 'object') {
		http.write_json({ success: false, error: 'A capacity evaluation is already running' });
		return;
	}

	let name = capacity_ups_name();
	let voltage = num(upsc(name, 'battery.voltage'), 0);

	if (voltage <= 0) {
		http.write_json({ success: false, error: 'UPS does not report battery.voltage' });
		return;
	}

	let active = {
		start_ts: int(time()),
		ups: name,
		load_w: load_w,
		efficiency: efficiency,
		nominal_ah: nominal_ah,
		nominal_wh: nominal_wh,
		start_voltage: voltage,
		start_charge: num(upsc(name, 'battery.charge'), 0)
	};

	store.active = active;

	if (!capacity_save(store)) {
		http.write_json({ success: false, error: 'Failed to store the capacity record' });
		return;
	}

	http.write_json({ success: true, active: active });
}

function action_capacity_stop() {
	http.prepare_content('application/json; charset=UTF-8');

	let store = capacity_load();

	if (type(store.active) != 'object') {
		http.write_json({ success: false, error: 'No capacity evaluation is running' });
		return;
	}

	let active = store.active;
	let name = normalize_name(active.ups ?? DEFAULT_UPS);
	let end_voltage = num(upsc(name, 'battery.voltage'), 0);

	if (end_voltage <= 0) {
		http.write_json({ success: false, error: 'UPS does not report battery.voltage' });
		return;
	}

	let start_ts = int(capacity_number(active.start_ts, 0));
	let end_ts = int(time());
	let duration_s = end_ts - start_ts;

	if (duration_s < 1)
		duration_s = 1;

	let load_w = capacity_number(active.load_w, 0);
	let efficiency = capacity_number(active.efficiency, 90);
	let start_voltage = capacity_number(active.start_voltage, 0);
	let nominal_ah = capacity_number(active.nominal_ah, 0);
	let nominal_wh = capacity_number(active.nominal_wh, 0);

	let duration_h = duration_s / 3600.0;
	let output_wh = load_w * duration_h;
	let battery_wh = (efficiency > 0) ? (output_wh / (efficiency / 100.0)) : output_wh;
	let avg_voltage = (start_voltage + end_voltage) / 2.0;
	let capacity_ah = (avg_voltage > 0) ? (battery_wh / avg_voltage) : 0;

	let record = {
		start_ts: start_ts,
		end_ts: end_ts,
		duration_s: duration_s,
		ups: name,
		load_w: load_w,
		efficiency: efficiency,
		nominal_ah: nominal_ah,
		nominal_wh: nominal_wh,
		start_voltage: start_voltage,
		end_voltage: end_voltage,
		start_charge: capacity_number(active.start_charge, 0),
		end_charge: num(upsc(name, 'battery.charge'), 0),
		output_wh: output_wh,
		battery_wh: battery_wh,
		avg_voltage: avg_voltage,
		capacity_ah: capacity_ah,
		percent_ah: (nominal_ah > 0) ? (capacity_ah / nominal_ah * 100.0) : 0,
		percent_wh: (nominal_wh > 0) ? (battery_wh / nominal_wh * 100.0) : 0
	};

	let history = [];
	push(history, record);

	let previous = (type(store.history) == 'array') ? store.history : [];

	for (let item in previous) {
		if (length(history) >= CAPACITY_HISTORY_MAX)
			break;

		if (type(item) == 'object')
			push(history, item);
	}

	if (!capacity_save({ active: null, history: history })) {
		http.write_json({ success: false, error: 'Failed to store the capacity record' });
		return;
	}

	http.write_json({ success: true, record: record, active: null, history: history });
}

function action_capacity_clear() {
	http.prepare_content('application/json; charset=UTF-8');

	let store = capacity_load();
	let keep_active = (type(store.active) == 'object') ? store.active : null;

	if (!capacity_save({ active: keep_active, history: [] })) {
		http.write_json({ success: false, error: 'Failed to clear the capacity history' });
		return;
	}

	http.write_json({
		success: true,
		active: keep_active,
		history: []
	});
}

function suggest_driver(vendor_id, product_id) {
	let vid = trim(sprintf('%s', vendor_id ?? ''));
	let pid = trim(sprintf('%s', product_id ?? ''));

	// HID_ID reports 8-digit zero padded IDs, e.g. 00000665:00005161.
	while (length(vid) > 4 && substr(vid, 0, 1) == '0')
		vid = substr(vid, 1);

	while (length(pid) > 4 && substr(pid, 0, 1) == '0')
		pid = substr(pid, 1);

	// INNO TECH USB to Serial (Megatec/Q1) is driven by blazer_usb.
	if (vid == '0665' && pid == '5161')
		return 'blazer_usb';

	return 'usbhid-ups';
}

function detect_devices() {
	let devices = [];
	
	// Check for hidraw devices
	let handle = fs.popen('ls /dev/hidraw* 2>/dev/null');
	if (handle) {
		let output = handle.read('all');
		handle.close();
		
		for (let device in split(output, '\n')) {
			device = trim(device);
			if (!length(device)) continue;
			
			// Try to get device info
			let info_handle = fs.popen(sprintf('cat /sys/class/hidraw/%s/device/uevent 2>/dev/null', replace(device, '/dev/', '')));
			if (info_handle) {
				let info = info_handle.read('all');
				info_handle.close();
				
				let name = '';
				let vendor_id = '';
				let product_id = '';
				
				for (let line in split(info, '\n')) {
					if (match(line, /^HID_NAME=/))
						name = replace(line, 'HID_NAME=', '');
					else if (match(line, /^HID_ID=/)) {
						let parts = split(replace(line, 'HID_ID=', ''), ':');
						if (length(parts) >= 3) {
							vendor_id = parts[1];
							product_id = parts[2];
						}
					}
				}
				
				push(devices, {
					path: device,
					name: name,
					vendor_id: vendor_id,
					product_id: product_id,
					suggested_driver: suggest_driver(vendor_id, product_id)
				});
			}
		}
	}
	
	return devices;
}

function list_drivers() {
	let drivers = [
		{ name: 'usbhid-ups', desc: 'USB HID UPS driver (most common)' },
		{ name: 'blazer_usb', desc: 'Megatec/Q1 protocol USB driver' },
		{ name: 'nutdrv_qx', desc: 'Q* protocol driver (Qx/Megatec)' },
		{ name: 'blazer_ser', desc: 'Megatec/Q1 protocol serial driver' },
		{ name: 'apcsmart', desc: 'APC Smart protocol serial driver' },
		{ name: 'bcmxcp_usb', desc: 'BCM/XCP protocol USB driver' },
		{ name: 'dummy-ups', desc: 'Dummy driver for testing' }
	];
	
	return drivers;
}

function action_get_config() {
	http.prepare_content('application/json; charset=UTF-8');
	http.write_json(get_config());
}

function action_save_config() {
	let content_type = http.getenv('CONTENT_TYPE') ?? '';
	let content_length = int(http.getenv('CONTENT_LENGTH') ?? '0');
	
	if (content_length == 0) {
		http.prepare_content('application/json; charset=UTF-8');
		http.write_json({ success: false, error: 'No configuration data provided' });
		return;
	}
	
	let body = http.content();
	let config_data = json(body);
	
	http.prepare_content('application/json; charset=UTF-8');
	http.write_json(save_config(config_data));
}

function action_detect_devices() {
	http.prepare_content('application/json; charset=UTF-8');
	http.write_json({ devices: detect_devices() });
}

function action_list_drivers() {
	http.prepare_content('application/json; charset=UTF-8');
	http.write_json({ drivers: list_drivers() });
}

/* ------------------------------------------------------------------ */
/* Power event hooks (/etc/config/ups_monitor, section 'events')       */
/* ------------------------------------------------------------------ */
/* The event daemon polls upsc and runs user hooks when mains is lost or
 * restored. This block only reads/writes the configuration, the hook
 * scripts and the event log; the daemon itself does the triggering. */

const EVENTS_CONFIG = 'ups_monitor';
const EVENTS_SECTION = 'events';
const HOOK_DIR = '/etc/ups-monitor/hooks';
const HOOK_DEFAULT_DIR = '/usr/share/ups-monitor/hooks';
const HOOK_MAX_BYTES = 65536;
const HOOK_NAMES = [ 'on-battery', 'on-line', 'on-lowbattery' ];
const EVENTS_LOG_FILE = '/tmp/ups-monitor/events.jsonl';
const EVENTS_LOG_LINES = 50;

function events_get(option) {
	return uci_get(EVENTS_CONFIG, EVENTS_SECTION, option);
}

function events_flag(option, fallback) {
	let value = events_get(option);

	if (value == null || value == '')
		return fallback;

	return (value == '1');
}

function get_events_config() {
	return {
		enabled: events_flag('enabled', false),
		poll_interval: bounded_int(events_get('poll_interval'), 2, 1, 300),
		on_battery_delay: bounded_int(events_get('on_battery_delay'), 120, 0, 86400),
		on_line_delay: bounded_int(events_get('on_line_delay'), 0, 0, 86400),
		hook_timeout: bounded_int(events_get('hook_timeout'), 120, 1, 3600),
		low_battery_enabled: events_flag('low_battery_enabled', true),
		low_battery_charge: bounded_int(events_get('low_battery_charge'), 20, 1, 100),
		low_battery_delay: bounded_int(events_get('low_battery_delay'), 0, 0, 86400),
		fire_on_start: events_flag('fire_on_start', false),
		ups_name: normalize_name(events_get('ups_name') ?? DEFAULT_UPS)
	};
}

function validate_events(data) {
	if (type(data) != 'object')
		return 'Invalid power event configuration';

	let ranges = {
		poll_interval: [ 1, 300 ],
		on_battery_delay: [ 0, 86400 ],
		on_line_delay: [ 0, 86400 ],
		hook_timeout: [ 1, 3600 ],
		low_battery_charge: [ 1, 100 ],
		low_battery_delay: [ 0, 86400 ]
	};

	for (let key in [ 'poll_interval', 'on_battery_delay', 'on_line_delay', 'hook_timeout', 'low_battery_charge', 'low_battery_delay' ]) {
		let value = data[key];

		if (value == null || value == '')
			continue;

		let text = trim(sprintf('%s', value));

		if (!match(text, /^[0-9]+$/))
			return sprintf('Invalid %s value', key);

		let number = int(text);

		if (number < ranges[key][0] || number > ranges[key][1])
			return sprintf('Invalid %s range (%d-%d)', key, ranges[key][0], ranges[key][1]);
	}

	let ups_name = sprintf('%s', data.ups_name ?? DEFAULT_UPS);

	if (!match(ups_name, /^[A-Za-z0-9_.-]+$/))
		return 'Invalid UPS name';

	return null;
}

function save_events_config(data) {
	let error = validate_events(data);

	if (error)
		return { success: false, error: error };

	let enabled = (data.enabled == true || data.enabled == 1 || data.enabled == '1');
	let low_battery_enabled = (data.low_battery_enabled == true || data.low_battery_enabled == 1 || data.low_battery_enabled == '1');
	let fire_on_start = (data.fire_on_start == true || data.fire_on_start == 1 || data.fire_on_start == '1');

	// Create the section when it is missing (e.g. after an upgrade from a
	// build without the feature); existing options are overwritten on save.
	uci_set(sprintf('%s.%s', EVENTS_CONFIG, EVENTS_SECTION), EVENTS_SECTION);

	uci_set('ups_monitor.events.enabled', enabled ? '1' : '0');
	uci_set('ups_monitor.events.poll_interval', sprintf('%d', bounded_int(data.poll_interval, 2, 1, 300)));
	uci_set('ups_monitor.events.on_battery_delay', sprintf('%d', bounded_int(data.on_battery_delay, 120, 0, 86400)));
	uci_set('ups_monitor.events.on_line_delay', sprintf('%d', bounded_int(data.on_line_delay, 0, 0, 86400)));
	uci_set('ups_monitor.events.hook_timeout', sprintf('%d', bounded_int(data.hook_timeout, 120, 1, 3600)));
	uci_set('ups_monitor.events.low_battery_enabled', low_battery_enabled ? '1' : '0');
	uci_set('ups_monitor.events.low_battery_charge', sprintf('%d', bounded_int(data.low_battery_charge, 20, 1, 100)));
	uci_set('ups_monitor.events.low_battery_delay', sprintf('%d', bounded_int(data.low_battery_delay, 0, 0, 86400)));
	uci_set('ups_monitor.events.fire_on_start', fire_on_start ? '1' : '0');
	uci_set('ups_monitor.events.ups_name', normalize_name(data.ups_name ?? DEFAULT_UPS));

	if (system('uci commit ups_monitor >/dev/null 2>&1') != 0)
		return { success: false, error: 'Failed to commit UCI configuration' };

	system('/etc/init.d/ups-eventd restart >/dev/null 2>&1');

	return { success: true, message: 'Power event settings saved and the event daemon restarted' };
}

function read_text_file(path) {
	let handle = fs.popen(sprintf('cat %s 2>/dev/null', shell_quote(path)));
	let text = '';

	if (handle) {
		text = handle.read('all');
		handle.close();
	}

	return text ?? '';
}

function valid_hook_name(name) {
	for (let allowed in HOOK_NAMES)
		if (allowed == name)
			return true;

	return false;
}

function hook_path(name) {
	return sprintf('%s/%s.sh', HOOK_DIR, name);
}

function hook_info(name) {
	let path = hook_path(name);

	return {
		path: path,
		exists: system(sprintf('test -f %s', shell_quote(path))) == 0,
		executable: system(sprintf('test -x %s', shell_quote(path))) == 0,
		content: read_text_file(path)
	};
}

function get_hooks() {
	let hooks = {};
	let defaults = {};

	for (let name in HOOK_NAMES) {
		hooks[name] = hook_info(name);
		defaults[name] = read_text_file(sprintf('%s/%s.sh', HOOK_DEFAULT_DIR, name));
	}

	return { hooks: hooks, defaults: defaults };
}

function hook_content_error(content) {
	if (type(content) != 'string')
		return 'Hook script content is missing';

	if (length(content) > HOOK_MAX_BYTES)
		return sprintf('Hook script is too large (%d KB max)', HOOK_MAX_BYTES / 1024);

	return null;
}

function save_hook_script(data) {
	if (type(data) != 'object')
		return { success: false, error: 'Invalid hook request' };

	let name = sprintf('%s', data.name ?? '');

	if (!valid_hook_name(name))
		return { success: false, error: 'Unknown hook name' };

	let error = hook_content_error(data.content);

	if (error)
		return { success: false, error: error };

	let content = data.content;
	let path = hook_path(name);
	let tmp = '/tmp/ups-monitor-hook.tmp';

	// The script is written through the shell like every other privileged
	// operation in this controller; shell_quote() keeps it inert. The final
	// file is root only (0700) because hooks run as root.
	let command = sprintf('mkdir -p %s && chmod 700 %s && umask 077 && printf %%s %s > %s && chmod 700 %s && mv -f %s %s',
		shell_quote(HOOK_DIR),
		shell_quote(HOOK_DIR),
		shell_quote(content),
		shell_quote(tmp),
		shell_quote(tmp),
		shell_quote(tmp),
		shell_quote(path));

	if (system(command) != 0)
		return { success: false, error: 'Failed to write the hook script' };

	return { success: true, message: sprintf('Hook %s saved', name) };
}

function check_hook_script(data) {
	let content = null;

	if (type(data) == 'object' && type(data.content) == 'string')
		content = data.content;
	else if (type(data) == 'object' && valid_hook_name(sprintf('%s', data.name ?? '')))
		content = read_text_file(hook_path(sprintf('%s', data.name)));
	else
		return { success: false, error: 'Hook script content is missing' };

	let error = hook_content_error(content);

	if (error)
		return { success: false, error: error };

	let tmp = '/tmp/ups-monitor-hook-check.sh';
	let command = sprintf('umask 077 && printf %%s %s > %s && sh -n %s 2>&1; rc=$?; rm -f %s; exit $rc',
		shell_quote(content),
		shell_quote(tmp),
		shell_quote(tmp),
		shell_quote(tmp));

	let handle = fs.popen(command);

	if (!handle)
		return { success: false, error: 'Failed to run the syntax check' };

	let output = handle.read('all');
	let exit_code = handle.close();
	let detail = trim(output ?? '');

	if (exit_code == 0)
		return { success: true, message: 'Syntax OK' };

	return { success: false, error: length(detail) ? detail : 'Syntax error' };
}

function read_events_log() {
	let events = [];
	let handle = fs.popen(sprintf('tail -n %d %s 2>/dev/null', EVENTS_LOG_LINES, shell_quote(EVENTS_LOG_FILE)));

	if (!handle)
		return events;

	let output = handle.read('all');
	handle.close();

	for (let line in split(output ?? '', '\n')) {
		line = trim(line);

		if (!length(line) || substr(line, 0, 1) != '{')
			continue;

		let entry = null;

		try {
			entry = json(line);
		} catch (e) {
			continue;
		}

		if (type(entry) != 'object')
			continue;

		let charge = entry.charge;
		let charge_value = null;

		if (type(charge) == 'int' || type(charge) == 'double')
			charge_value = charge;

		push(events, {
			ts: int(entry.ts ?? 0),
			event: sprintf('%s', entry.event ?? ''),
			status: sprintf('%s', entry.status ?? ''),
			charge: charge_value,
			exit: int(entry.exit ?? 0),
			duration: int(entry.duration ?? 0),
			timeout: (entry.timeout == true),
			hook: sprintf('%s', entry.hook ?? '')
		});
	}

	return events;
}

function request_json_body() {
	let body = http.content();

	if (type(body) != 'string' || !length(trim(body)))
		return null;

	let parsed = null;

	try {
		parsed = json(body);
	} catch (e) {
		return null;
	}

	return (type(parsed) == 'object') ? parsed : null;
}

/* ------------------------------------------------------------------ */
/* SSH key management (Dropbear format only)                           */
/* ------------------------------------------------------------------ */
/* Dropbear's ssh-keygen is a symlink to dropbearkey: it generates and
 * validates Dropbear private keys but rejects OpenSSH PEM/OPENSSH keys.
 * The private key is never sent to the browser; only the public key and the
 * fingerprint are returned. */

const SSH_KEY_DIR = '/etc/ups-monitor';
const SSH_KEY_FILE = '/etc/ups-monitor/id_ed25519';
const SSH_KEY_BACKUP = '/etc/ups-monitor/id_ed25519.bak';
const SSH_KEY_MAX_BYTES = 20000;
const SSH_OPENSSH_ERROR = '当前系统为 Dropbear，不支持 OpenSSH 私钥；请用网页生成或上传 Dropbear 格式';

function ssh_key_exists() {
	return system(sprintf('test -f %s', shell_quote(SSH_KEY_FILE))) == 0;
}

function probe_ssh_key(path) {
	let handle = fs.popen(sprintf('dropbearkey -y -f %s 2>/dev/null', shell_quote(path)));

	if (!handle)
		return { ok: false, public: '', fingerprint: '' };

	let output = handle.read('all');
	let exit_code = handle.close();
	let public_key = '';
	let fingerprint = '';

	for (let line in split(output ?? '', '\n')) {
		line = trim(line);

		if (match(line, /^ssh-[A-Za-z0-9-]+ /))
			public_key = line;
		else if (match(line, /^Fingerprint: /))
			fingerprint = trim(substr(line, 12));
	}

	return {
		ok: (exit_code == 0 && length(public_key) > 0),
		public: public_key,
		fingerprint: fingerprint
	};
}

function get_ssh_key_info() {
	if (!ssh_key_exists())
		return { exists: false, public: '', fingerprint: '' };

	let probe = probe_ssh_key(SSH_KEY_FILE);

	return {
		exists: true,
		public: probe.public,
		fingerprint: probe.fingerprint
	};
}

function backup_ssh_key() {
	if (!ssh_key_exists())
		return true;

	return system(sprintf('mv -f %s %s && chmod 600 %s',
		shell_quote(SSH_KEY_FILE),
		shell_quote(SSH_KEY_BACKUP),
		shell_quote(SSH_KEY_BACKUP))) == 0;
}

function generate_ssh_key() {
	if (system(sprintf('mkdir -p %s && chmod 700 %s', shell_quote(SSH_KEY_DIR), shell_quote(SSH_KEY_DIR))) != 0)
		return { success: false, error: '无法创建 /etc/ups-monitor 目录' };

	if (!backup_ssh_key())
		return { success: false, error: '无法备份现有的 SSH 私钥' };

	let handle = fs.popen(sprintf('umask 077 && dropbearkey -t ed25519 -f %s 2>&1', shell_quote(SSH_KEY_FILE)));

	if (!handle)
		return { success: false, error: '无法执行 dropbearkey' };

	let output = trim(handle.read('all') ?? '');
	let exit_code = handle.close();

	if (exit_code != 0)
		return {
			success: false,
			error: length(output) ? sprintf('生成 SSH 私钥失败：%s', output) : '生成 SSH 私钥失败'
		};

	system(sprintf('chmod 600 %s', shell_quote(SSH_KEY_FILE)));

	let probe = probe_ssh_key(SSH_KEY_FILE);

	if (!probe.ok)
		return { success: false, error: 'SSH 私钥已生成，但无法读取公钥（dropbearkey -y 失败）' };

	return {
		success: true,
		public: probe.public,
		fingerprint: probe.fingerprint,
		message: 'SSH 私钥已生成（dropbearkey, ed25519）'
	};
}

function upload_ssh_key(data) {
	if (type(data) != 'object')
		return { success: false, error: 'Invalid SSH key request' };

	let text = sprintf('%s', data.private_key ?? '');
	let encoded = replace(trim(sprintf('%s', data.private_key_base64 ?? '')), /[ \t\r\n]+/g, '');
	let tmp = '/tmp/ups-monitor-key.tmp';
	let is_encoded = length(encoded) > 0;

	if (!is_encoded && !length(trim(text)))
		return { success: false, error: '私钥内容为空' };

	if (is_encoded) {
		if (!match(encoded, /^[A-Za-z0-9+\/=\r\n]+$/))
			return { success: false, error: '私钥 base64 编码无效' };

		if (length(encoded) > SSH_KEY_MAX_BYTES * 2)
			return { success: false, error: sprintf('私钥文件过大（上限 %d KB）', SSH_KEY_MAX_BYTES / 1024) };

		let raw = b64dec(encoded);

		if (raw == null || !length(raw))
			return { success: false, error: '私钥 base64 解码失败' };

		if (match(raw, /BEGIN (OPENSSH|RSA|EC|DSA) PRIVATE KEY/) || match(raw, /BEGIN PRIVATE KEY/))
			return { success: false, error: SSH_OPENSSH_ERROR };

		// Dropbear private keys are binary. Decode the base64 payload inside a
		// small ucode process and redirect its binary stdout to the temp file;
		// this avoids shell quoting of NUL bytes.
		if (system(sprintf('umask 077 && ucode -e %s > %s && chmod 600 %s',
			shell_quote(sprintf('print(b64dec("%s"))', encoded)),
			shell_quote(tmp),
			shell_quote(tmp))) != 0)
			return { success: false, error: '无法写入临时私钥文件' };
	}
	else {
		if (length(text) > SSH_KEY_MAX_BYTES)
			return { success: false, error: sprintf('私钥文件过大（上限 %d KB）', SSH_KEY_MAX_BYTES / 1024) };

		if (match(text, /BEGIN (OPENSSH|RSA|EC|DSA) PRIVATE KEY/) || match(text, /BEGIN PRIVATE KEY/))
			return { success: false, error: SSH_OPENSSH_ERROR };

		if (system(sprintf('umask 077 && printf %%s %s > %s && chmod 600 %s',
			shell_quote(text),
			shell_quote(tmp),
			shell_quote(tmp))) != 0)
			return { success: false, error: '无法写入临时私钥文件' };
	}

	let handle = fs.popen(sprintf('dropbearkey -y -f %s 2>&1', shell_quote(tmp)));

	if (!handle) {
		system(sprintf('rm -f %s', shell_quote(tmp)));
		return { success: false, error: '无法执行 dropbearkey' };
	}

	let output = trim(handle.read('all') ?? '');
	let exit_code = handle.close();

	if (exit_code != 0) {
		system(sprintf('rm -f %s', shell_quote(tmp)));

		return {
			success: false,
			error: length(output) ? sprintf('不是有效的 Dropbear 私钥：%s', output) : '不是有效的 Dropbear 私钥'
		};
	}

	if (system(sprintf('mkdir -p %s && chmod 700 %s', shell_quote(SSH_KEY_DIR), shell_quote(SSH_KEY_DIR))) != 0) {
		system(sprintf('rm -f %s', shell_quote(tmp)));
		return { success: false, error: '无法创建 /etc/ups-monitor 目录' };
	}

	if (!backup_ssh_key()) {
		system(sprintf('rm -f %s', shell_quote(tmp)));
		return { success: false, error: '无法备份现有的 SSH 私钥' };
	}

	if (system(sprintf('mv -f %s %s && chmod 600 %s',
		shell_quote(tmp),
		shell_quote(SSH_KEY_FILE),
		shell_quote(SSH_KEY_FILE))) != 0)
		return { success: false, error: '无法安装上传的 SSH 私钥' };

	let probe = probe_ssh_key(SSH_KEY_FILE);

	if (!probe.ok)
		return { success: false, error: '私钥已保存，但无法读取公钥' };

	return {
		success: true,
		public: probe.public,
		fingerprint: probe.fingerprint,
		message: 'SSH 私钥已上传（Dropbear 格式）'
	};
}

function delete_ssh_key() {
	system(sprintf('rm -f %s %s', shell_quote(SSH_KEY_FILE), shell_quote(SSH_KEY_BACKUP)));

	return { success: true, message: 'SSH 私钥已删除' };
}

/* ------------------------------------------------------------------ */
/* Power event / SSH key actions                                       */
/* ------------------------------------------------------------------ */

function action_get_events_config() {
	http.prepare_content('application/json; charset=UTF-8');
	http.write_json(get_events_config());
}

function action_save_events_config() {
	let data = request_json_body();

	http.prepare_content('application/json; charset=UTF-8');

	if (type(data) != 'object') {
		http.write_json({ success: false, error: 'No power event configuration provided' });
		return;
	}

	http.write_json(save_events_config(data));
}

function action_get_hooks() {
	http.prepare_content('application/json; charset=UTF-8');
	http.write_json(get_hooks());
}

function action_save_hook() {
	let data = request_json_body();

	http.prepare_content('application/json; charset=UTF-8');

	if (type(data) != 'object') {
		http.write_json({ success: false, error: 'No hook data provided' });
		return;
	}

	http.write_json(save_hook_script(data));
}

function action_check_hook() {
	let data = request_json_body();

	http.prepare_content('application/json; charset=UTF-8');
	http.write_json(check_hook_script(data));
}

function action_events_log() {
	http.prepare_content('application/json; charset=UTF-8');
	http.write_json({ events: read_events_log() });
}

function action_get_ssh_key() {
	http.prepare_content('application/json; charset=UTF-8');
	http.write_json(get_ssh_key_info());
}

function action_generate_ssh_key() {
	http.prepare_content('application/json; charset=UTF-8');
	http.write_json(generate_ssh_key());
}

function action_upload_ssh_key() {
	let data = request_json_body();

	http.prepare_content('application/json; charset=UTF-8');

	if (type(data) != 'object') {
		http.write_json({ success: false, error: 'No SSH key data provided' });
		return;
	}

	http.write_json(upload_ssh_key(data));
}

function action_delete_ssh_key() {
	http.prepare_content('application/json; charset=UTF-8');
	http.write_json(delete_ssh_key());
}

return {
	action_data,
	action_commands,
	action_run_command,
	action_get_config,
	action_save_config,
	action_detect_devices,
	action_list_drivers,
	action_run_discharge,
	action_capacity_start,
	action_capacity_stop,
	action_capacity_history,
	action_capacity_clear,
	action_get_events_config,
	action_save_events_config,
	action_get_hooks,
	action_save_hook,
	action_check_hook,
	action_events_log,
	action_get_ssh_key,
	action_generate_ssh_key,
	action_upload_ssh_key,
	action_delete_ssh_key,
	get_data,
	get_commands,
	run_command,
	get_config,
	save_config,
	detect_devices,
	list_drivers,
	get_discharge_config,
	save_discharge,
	nut_credentials,
	capacity_load,
	capacity_save,
	get_events_config,
	save_events_config,
	get_hooks,
	save_hook_script,
	check_hook_script,
	read_events_log,
	get_ssh_key_info,
	generate_ssh_key,
	upload_ssh_key,
	delete_ssh_key
};