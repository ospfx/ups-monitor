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

	let status_text = ' ' + upsc(name, 'ups.status') + ' ';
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
			status: upsc(name, 'ups.beeper.status')
		},
		test: {
			result: upsc(name, 'ups.test.result')
		},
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

function run_command(name, command) {
	name = normalize_name(name);
	
	if (!match(command ?? '', /^[a-zA-Z0-9._-]+$/))
		return { success: false, error: 'Invalid command name' };
	
	let handle = fs.popen(sprintf('/usr/bin/upscmd -u admin -p admin %s %s 2>&1', name, command));
	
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
	return match(ref ?? '', /^[A-Za-z0-9_@\[\]-]+$/);
}

function parse_port(value) {
	let str = sprintf('%s', value ?? '');

	if (!match(str, /^[0-9]+$/))
		return 0;

	return int(str);
}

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

	if (type(config_data.upsd) == 'object') {
		let address = sprintf('%s', config_data.upsd.listen_address ?? '127.0.0.1');

		if (!match(address, /^[A-Za-z0-9_.:\[\]-]+$/))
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

function save_config(config_data) {
	let error = validate_config(config_data);

	if (error)
		return { success: false, error: error };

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

return {
	action_data,
	action_commands,
	action_run_command,
	action_get_config,
	action_save_config,
	action_detect_devices,
	action_list_drivers,
	get_data,
	get_commands,
	run_command,
	get_config,
	save_config,
	detect_devices,
	list_drivers
};
