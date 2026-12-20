// SPDX-License-Identifier: MIT
// Adapter tests. Run: ucode tests/adapt_test.uc
// With sing-box in PATH every built config is also checked by `sing-box check`.

'use strict';

const fs = require('fs');
const dir = sourcepath(0, true);
const adapt = loadfile(`${dir}/../root/usr/share/sota/adapt.uc`)();

let failed = 0, passed = 0;

function ok(cond, what) {
	if (cond) {
		passed++;
	}
	else {
		failed++;
		warn(`FAIL: ${what}\n`);
	}
}

function eq(a, b, what) {
	let sa = sprintf('%J', a), sb = sprintf('%J', b);
	ok(sa == sb, `${what}: got ${sa}, want ${sb}`);
}

function fixture(name) {
	return fs.readfile(`${dir}/fixtures/${name}`);
}

function find(list, tag) {
	for (let x in list)
		if (x.tag == tag)
			return x;
	return null;
}

function has_warning(warnings, re) {
	for (let w in warnings)
		if (match(w, re))
			return true;
	return false;
}

function which(cmd) {
	let p = fs.popen(`command -v ${cmd} 2>/dev/null`);
	let path = trim(p.read('all') ?? '');
	p.close();
	return path != '' ? path : null;
}

const singbox = which('sing-box');
const nft = which('nft');
let nft_checked = false;

// `nft -c` asks the kernel, so it needs CAP_NET_ADMIN and the modules; an
// unprivileged run skips it.
function check_nft(text, what) {
	if (!nft)
		return;
	let path = `/tmp/sota-test-${what}.nft`;
	fs.writefile(path, text);
	let p = fs.popen(`${nft} -c -f ${path} 2>&1`);
	let out = p.read('all');
	let rc = p.close();
	fs.unlink(path);
	if (rc != 0 && match(out, /Operation not permitted/))
		return;
	nft_checked = true;
	ok(rc == 0, `nft -c (${what}): ${out}`);
}

// sing-box opens local rule sets while checking, so compile tiny stand-ins.
function check_config(cfg, what) {
	if (!singbox)
		return;
	for (let rs in cfg.route?.rule_set ?? []) {
		if (rs.type != 'local' || fs.access(rs.path))
			continue;
		fs.mkdir(fs.dirname(rs.path));
		let src = `${rs.path}.json`;
		fs.writefile(src, '{"version":3,"rules":[{"domain_suffix":["example.org"]}]}');
		system(`${singbox} rule-set compile -o ${rs.path} ${src}`);
		fs.unlink(src);
	}
	let path = `/tmp/sota-test-${what}.json`;
	fs.writefile(path, sprintf('%.J', cfg));
	let p = fs.popen(`${singbox} check -c ${path} 2>&1`);
	let out = p.read('all');
	let rc = p.close();
	ok(rc == 0, `sing-box check (${what}): ${out}`);
	fs.unlink(path);
}

const RU_SETS = [
	{ tag: 'sota-ru-geoip', path: '/tmp/sota-test-rules/sota-ru-geoip.srs', kind: 'ip' },
	{ tag: 'sota-ru-geosite', path: '/tmp/sota-test-rules/sota-ru-geosite.srs', kind: 'domain' }
];

// Version parsing.
eq(adapt.parse_version('sing-box version 1.12.22'), [ 1, 12, 22 ], 'parse_version');
eq(adapt.parse_version('1.14.7-catconnect.2'), [ 1, 14, 7 ], 'parse_version fork');
ok(adapt.version_ge([ 1, 12, 22 ], [ 1, 12 ]), 'version_ge equal minor');
ok(!adapt.version_ge([ 1, 11, 9 ], [ 1, 12 ]), 'version_ge older');

// A 1.14-fork config with unknown fields, against sing-box 1.12.22.
{
	let r = adapt.extract(fixture('server-1.14.json'), 'sing-box version 1.12.22');
	let tags = map(r.proxies, p => p.tag);

	eq(tags, [ 'proxy-1', 'proxy-2' ], '1.14: kept proxies');
	eq(sort(r.dropped), [ 'proxy-3', 'proxy-4', 'wg-ep' ], '1.14: dropped outbounds');

	let vless = find(r.proxies, 'proxy-1');
	eq(vless.tls.utls, { enabled: true, fingerprint: 'chrome' }, '1.14: qq fingerprint mapped to chrome');
	eq(vless.tls.reality, { enabled: true, public_key: 'AQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRobHB0eHyA',
		short_id: '0123456789abcdef' }, '1.14: reality without fork fields');
	ok(!exists(vless.tls, 'certificate_public_key_sha256'), '1.14: unknown tls field dropped');
	eq(vless.tls.ech, { enabled: false }, '1.14: unknown ech field dropped');
	ok(!exists(vless, 'bind_interface') && !exists(vless, 'domain_resolver'), '1.14: device dial fields dropped');
	eq(vless.multiplex, { enabled: false, protocol: 'h2mux' }, '1.14: multiplex sanitized');
	eq(vless.flow, 'xtls-rprx-vision', '1.14: flow kept');

	let hy2 = find(r.proxies, 'proxy-2');
	ok(!exists(hy2, 'user_agent'), '1.14: hysteria2 user_agent dropped');
	ok(!exists(hy2, 'kitten_port_hopping'), '1.14: fork field dropped');
	eq(hy2.tls, { enabled: true, server_name: 'example.net', alpn: [ 'h3' ] }, '1.14: hysteria2 tls kept');
	eq([ hy2.up_mbps, hy2.down_mbps ], [ 50, 200 ], '1.14: bandwidth kept');

	eq(r.group.tag, 'auto', '1.14: urltest renamed');
	eq(r.group.outbounds, [ 'proxy-1', 'proxy-2' ], '1.14: group members filtered');
	eq(r.group.interval, '10m', '1.14: 12h interval capped');
	eq(r.group.url, 'https://cp.cloudflare.com/generate_204', '1.14: test url kept');
	ok(!exists(r.group, 'kitten_strategy'), '1.14: group fork field dropped');

	ok(has_warning(r.warnings, /user_agent: unknown field/), '1.14: user_agent reported');
	ok(has_warning(r.warnings, /'qq' mapped to 'chrome'/), '1.14: fingerprint mapping reported');
	ok(has_warning(r.warnings, /transport 'xhttp' is not supported/), '1.14: xhttp reported');
	ok(has_warning(r.warnings, /type 'naive' is not supported/), '1.14: naive reported');

	let b = adapt.build({ ...r, split: { mode: 'bypass', sets: RU_SETS,
			domains: [ 'Example.RU', '*.example.org', 'not a domain', 'example.ru', 'localhost' ] },
		clash: { port: 29090, secret: 's3cr3t' }, mixed_port: 2080, listen: [ '127.0.0.1', '192.168.1.1' ],
		tun: { exclude: [ '198.51.100.10', 'not-an-ip', '10.0.2.2', '198.51.100.10', 'fd00::1', '2001:db8::1' ] } });
	let c = b.config;

	eq(map(c.outbounds, o => o.tag), [ 'proxy', 'auto', 'proxy-1', 'proxy-2', 'direct' ], 'build: outbounds');
	eq(c.outbounds[0].outbounds, [ 'auto', 'proxy-1', 'proxy-2' ], 'build: selector members');
	eq(c.outbounds[0].default, 'auto', 'build: selector default');

	let tun = find(c.inbounds, 'tun-in');
	ok(tun != null, 'build: tun is the default mode');
	ok(tun.auto_route && tun.auto_redirect, 'build: tun auto_route + auto_redirect');
	ok('192.168.0.0/16' in tun.route_exclude_address && '10.0.0.0/8' in tun.route_exclude_address
		&& '172.16.0.0/12' in tun.route_exclude_address, 'build: RFC1918 excluded from tun');
	eq(tun.interface_name, 'sota-tun', 'build: tun interface name');
	eq(slice(tun.route_exclude_address, -2), [ '198.51.100.10/32', '2001:db8::1/128' ],
		'build: node addresses kept out of the tunnel, without overlapping the private ranges');
	eq(find(c.inbounds, 'mixed-in').listen, '127.0.0.1', 'build: loopback mixed inbound');
	eq(find(c.inbounds, 'mixed-lan').listen, '192.168.1.1', 'build: LAN mixed inbound');

	eq(c.experimental.clash_api, { external_controller: '127.0.0.1:29090', secret: 's3cr3t' }, 'build: clash api');
	eq(c.route.final, 'proxy', 'build: bypass mode sends the rest through Sota');
	eq(c.route.default_domain_resolver, 'dns-direct', 'build: server names resolve directly');

	eq(c.route.rules, [
		{ action: 'sniff' },
		{ protocol: 'dns', action: 'hijack-dns' },
		{ ip_is_private: true, outbound: 'direct' },
		{ domain_suffix: [ 'example.ru', 'example.org' ], outbound: 'direct' },
		{ rule_set: [ 'sota-ru-geoip', 'sota-ru-geosite' ], outbound: 'direct' }
	], 'build: bypass mode sends listed domains and rule sets direct');
	eq(c.route.rule_set[0], { type: 'local', tag: 'sota-ru-geoip', format: 'binary',
		path: '/tmp/sota-test-rules/sota-ru-geoip.srs' }, 'build: local binary rule set');
	eq(length(c.route.rule_set), 2, 'build: rule set definitions');
	eq(c.dns.rules, [
		{ domain_suffix: [ 'example.ru', 'example.org' ], server: 'dns-direct' },
		{ rule_set: [ 'sota-ru-geosite' ], server: 'dns-direct' }
	], 'build: listed domains resolve directly, ip sets stay out of DNS');
	eq(c.dns.final, 'dns-remote', 'build: dns final follows route final');
	eq(c.dns.servers[0].detour, 'proxy', 'build: remote DNS goes through the proxy');
	ok(!exists(c.dns.servers[1], 'detour'), 'build: direct DNS has no detour');

	check_config(c, 'fork-tun');
}

// Plain config, proxy mode, through-tunnel split, reserved tag collision.
{
	let r = adapt.extract(json(fixture('server-1.12.json')), '1.12.22');
	eq(map(r.proxies, p => p.tag), [ 'proxy-1', 'node-2' ], 'plain: reserved tag renamed');
	eq(r.group.outbounds, [ 'proxy-1', 'node-2' ], 'plain: group follows rename');
	eq(r.group.interval, '3m', 'plain: short interval kept');
	eq(r.group.tolerance, 50, 'plain: tolerance kept');
	eq(find(r.proxies, 'node-2').transport, { type: 'ws', path: '/ws', headers: { Host: 'example.org' } }, 'plain: ws transport kept');
	eq(find(r.proxies, 'proxy-1').tls.utls.fingerprint, 'firefox', 'plain: known fingerprint kept');

	let b = adapt.build({ ...r, mode: 'proxy', selected: 'node-2', mixed_port: 3128,
		listen: [ '127.0.0.1' ], dns: { remote: 'tls://dns.google', direct: 'udp://77.88.8.8:53' },
		split: { mode: 'through', sets: [ RU_SETS[1], RU_SETS[1] ] }, clash: { port: 29091, secret: 'x' } });
	let c = b.config;

	ok(find(c.inbounds, 'tun-in') == null, 'proxy mode: no tun');
	eq(c.inbounds, [ { type: 'mixed', tag: 'mixed-in', listen: '127.0.0.1', listen_port: 3128 } ], 'proxy mode: one mixed inbound');
	eq(c.outbounds[0].default, 'node-2', 'proxy mode: selector keeps chosen node');
	eq(c.route.final, 'direct', 'through mode: the rest goes direct');
	eq(c.route.rules[3], { rule_set: [ 'sota-ru-geosite' ], outbound: 'proxy' }, 'through mode: listed sets via Sota');
	eq(length(c.route.rule_set), 1, 'through mode: duplicate set listed once');
	eq(c.dns.final, 'dns-direct', 'through mode: dns final direct');
	eq(c.dns.servers[0], { tag: 'dns-remote', type: 'tls', server: 'dns.google', domain_resolver: 'dns-direct',
		detour: 'proxy' }, 'proxy mode: DoT by name gets a resolver');
	eq(c.dns.servers[1], { tag: 'dns-direct', type: 'udp', server: '77.88.8.8', server_port: 53 }, 'proxy mode: direct dns');
	eq(c.dns.rules, [ { rule_set: [ 'sota-ru-geosite' ], server: 'dns-remote' } ], 'through mode: listed domains resolve via Sota');

	check_config(c, 'plain-proxy');
}

// Sota's own servers go direct before anything else, as an inline rule set.
{
	let r = adapt.extract(json(fixture('connect.json')).configuration, '1.12.22');
	let c = adapt.build({ ...r, bypass: [ '192.0.2.0/24', '198.51.100.0/24', '192.0.2.0/24', 'junk' ],
		split: { mode: 'bypass', sets: RU_SETS }, clash: { port: 29090, secret: 'x' } }).config;
	eq(c.route.rules[3], { rule_set: [ 'sota-servers' ], outbound: 'direct' }, 'bypass: rule right after private ranges');
	eq(c.route.rule_set[length(c.route.rule_set) - 1], { type: 'inline', tag: 'sota-servers',
		rules: [ { ip_cidr: [ '192.0.2.0/24', '198.51.100.0/24' ] } ] }, 'bypass: inline rule set, deduplicated');
	ok(adapt.build({ ...r }).config.route.rule_set == null, 'bypass: absent when empty');
	check_config(c, 'bypass');
}

// Unknown selection falls back to auto; a server without urltest gets one.
{
	let r = adapt.extract({ outbounds: [
		{ type: 'hysteria2', tag: 'h', server: '192.0.2.1', server_port: 443, password: 'p',
		  tls: { enabled: true, server_name: 'example.org' } }
	] }, '1.12.0');
	eq(r.group, { type: 'urltest', tag: 'auto', outbounds: [ 'h' ], interval: '10m' }, 'no group: synthesized');
	eq(adapt.build({ ...r, selected: 'gone' }).config.outbounds[0].default, 'auto', 'stale selection falls back');
}

// Version gating: anytls exists only from 1.12.
{
	let cfg = { outbounds: [
		{ type: 'anytls', tag: 'a', server: '192.0.2.2', server_port: 443, password: 'p', tls: { enabled: true } },
		{ type: 'vless', tag: 'v', server: '192.0.2.3', server_port: 443, uuid: '00000000-0000-4000-8000-000000000004',
		  tls: { enabled: true, fragment: true } }
	] };
	let old = adapt.extract(cfg, '1.11.15');
	eq(map(old.proxies, p => p.tag), [ 'v' ], '1.11: anytls dropped');
	ok(!exists(old.proxies[0].tls, 'fragment'), '1.11: tls fragment dropped');
	let cur = adapt.extract(cfg, '1.12.22');
	eq(map(cur.proxies, p => p.tag), [ 'a', 'v' ], '1.12: anytls kept');
	eq(cur.proxies[1].tls.fragment, true, '1.12: tls fragment kept');
}

// Bad input fails loudly.
{
	let err = null;
	try { adapt.extract('{"outbounds":[{"type":"direct","tag":"direct"}]}', '1.12.22'); }
	catch (e) { err = e.message; }
	ok(err && match(err, /no usable proxy/), 'no proxies: error');

	err = null;
	try { adapt.extract('not json', '1.12.22'); }
	catch (e) { err = e.message; }
	ok(err && match(err, /not valid JSON/), 'bad json: error');
}

// The connect response shape: configuration object, empty multiplex/transport.
{
	let resp = json(fixture('connect.json'));
	let r = adapt.extract(resp.configuration, '1.12.22');
	eq(map(r.proxies, p => p.tag), [ 'proxy-1', 'proxy-2' ], 'connect: proxies');
	ok(!exists(r.proxies[0], 'transport'), 'connect: empty transport omitted');
	eq(r.proxies[0].tls.utls.fingerprint, 'chrome', 'connect: qq mapped');
	eq(r.group, { type: 'urltest', tag: 'auto', outbounds: [ 'proxy-1', 'proxy-2' ], interval: '10m',
		idle_timeout: '12h', tolerance: 1000 }, 'connect: group');
	eq(length(r.warnings), 1, 'connect: only the fingerprint is reported');
	check_config(adapt.build({ ...r, clash: { port: 29090, secret: 'x' } }).config, 'connect-tun');
}

// Protocol pin and fingerprint override.
{
	let r = adapt.extract(json(fixture('connect.json')).configuration, '1.12.22');
	let tags = (c) => map(filter(c.outbounds, o => !(o.type in [ 'selector', 'urltest', 'direct' ])), o => o.tag);

	let auto = adapt.build({ ...r, protocol: 'auto' }).config;
	eq(tags(auto), [ 'proxy-1', 'proxy-2' ], 'protocol auto: every node');
	eq(find(auto.outbounds, 'auto').outbounds, [ 'proxy-1', 'proxy-2' ], 'protocol auto: urltest over every node');

	let v = adapt.build({ ...r, protocol: 'vless', selected: 'proxy-2' });
	eq(tags(v.config), [ 'proxy-1' ], 'protocol vless: only vless nodes');
	eq(find(v.config.outbounds, 'auto').outbounds, [ 'proxy-1' ], 'protocol vless: urltest over vless');
	eq(find(v.config.outbounds, 'proxy').outbounds, [ 'auto', 'proxy-1' ], 'protocol vless: selector members');
	eq(find(v.config.outbounds, 'proxy').default, 'auto', 'protocol vless: pinned hysteria2 node falls back');
	eq(length(v.warnings), 0, 'protocol vless: no warning');
	check_config(v.config, 'protocol-vless');

	let h = adapt.build({ ...r, protocol: 'hysteria2' }).config;
	eq(tags(h), [ 'proxy-2' ], 'protocol hysteria2: only hysteria2 nodes');
	eq(find(h.outbounds, 'auto').outbounds, [ 'proxy-2' ], 'protocol hysteria2: urltest over hysteria2');
	eq(r.group.outbounds, [ 'proxy-1', 'proxy-2' ], 'protocol: extracted group left alone');
	check_config(h, 'protocol-hysteria2');

	let only_h = { ...r, proxies: [ find(r.proxies, 'proxy-2') ], group: { ...r.group, outbounds: [ 'proxy-2' ] } };
	let miss = adapt.build({ ...only_h, protocol: 'vless' });
	eq(tags(miss.config), [ 'proxy-2' ], 'protocol missing at location: every node kept');
	ok(has_warning(miss.warnings, /no vless node/), 'protocol missing at location: reported');

	let f = adapt.build({ ...r, fingerprint: 'firefox' });
	eq(find(f.config.outbounds, 'proxy-1').tls.utls, { enabled: true, fingerprint: 'firefox' }, 'fingerprint: utls node overridden');
	ok(find(f.config.outbounds, 'proxy-2').tls.utls == null, 'fingerprint: node without utls untouched');
	eq(r.proxies[0].tls.utls.fingerprint, 'chrome', 'fingerprint: extracted node left alone');
	check_config(f.config, 'fingerprint-firefox');

	let bad = adapt.build({ ...r, fingerprint: 'qq' });
	eq(find(bad.config.outbounds, 'proxy-1').tls.utls.fingerprint, 'chrome', 'fingerprint: unknown value ignored');
	ok(has_warning(bad.warnings, /fingerprint: unknown 'qq'/), 'fingerprint: unknown value reported');
}

// Full tunnel without auto_redirect: LAN traffic through a tproxy inbound.
{
	let r = adapt.extract(json(fixture('connect.json')).configuration, '1.12.22');
	let c = adapt.build({ ...r, tun: { auto_redirect: false, exclude: [ '198.51.100.10' ] }, tproxy: { port: 29091 },
		clash: { port: 29090, secret: 'x' } }).config;
	let tun = find(c.inbounds, 'tun-in');
	ok(tun.auto_route && !tun.auto_redirect, 'tproxy: router traffic stays on auto_route');
	eq(find(c.inbounds, 'tproxy-in'), { type: 'tproxy', tag: 'tproxy-in', listen: '127.0.0.1', listen_port: 29091 },
		'tproxy: inbound on loopback, TCP and UDP');
	ok(find(adapt.build({ ...r, mode: 'proxy', tproxy: { port: 29091 } }).config.inbounds, 'tproxy-in') == null,
		'tproxy: none in proxy mode');
	ok(find(adapt.build({ ...r }).config.inbounds, 'tproxy-in') == null, 'tproxy: none unless asked for');
	check_config(c, 'tproxy');

	let text = adapt.tproxy_nft({ port: 29091, lan: [ 'br-lan', 'br-lan', 'bad name' ],
		exclude: [ '198.51.100.10', '10.1.2.3', '2001:db8::1', 'junk', '255.255.255.255' ] });
	let lines = map(split(text, '\n'), l => trim(l));
	eq(slice(lines, 0, 2), [ 'table ip sota', 'delete table ip sota' ], 'nft: replaces its own table in one go');
	ok('iifname != { "br-lan" } return' in lines, 'nft: LAN interface only, bad names dropped');
	ok('ct direction reply return' in lines, 'nft: replies to inbound connections (port forwards) untouched');
	ok('fib daddr type local return' in lines, 'nft: traffic to the router itself untouched');
	eq(split(match(text, /elements = \{ ([^}]*) \}/)?.[1] ?? '', ', '), [ '0.0.0.0/8', '127.0.0.0/8', '240.0.0.0/4',
		'10.0.0.0/8', '172.16.0.0/12', '192.168.0.0/16', '100.64.0.0/10', '169.254.0.0/16', '224.0.0.0/4',
		'198.51.100.10/32' ], 'nft: the tun exclusions, IPv4 only, plus addresses never routed');
	ok('meta l4proto tcp socket transparent 1 meta mark set meta mark | 0x08000000 accept' in lines,
		'nft: established TCP found by its socket');
	ok('meta l4proto { tcp, udp } tproxy to 127.0.0.1:29091 meta mark set meta mark | 0x08000000 counter accept' in lines,
		'nft: TCP and UDP to the tproxy inbound');
	ok(!match(text, /ct mark|numgen|jhash|quota|table inet|table bridge|masquerade|redirect/),
		'nft: no conntrack marks, numgen, jhash, quota, NAT or fib outside the ip family');
	ok(adapt.TPROXY.priority < 9000, 'nft: fwmark rule ahead of sing-tun auto_route rules');
	ok((adapt.TPROXY.mark & (0x2023 | 0x2024)) == 0, 'nft: mark bit apart from sing-tun marks');
	check_nft(text, 'tproxy');

	let err = null;
	try { adapt.tproxy_nft({ port: 29091, lan: [ 'bad name' ] }); }
	catch (e) { err = e.message; }
	ok(err && match(err, /LAN interface/), 'nft: refuses without a LAN interface');
}

// LAN device for tproxy, with and without a netifd lan interface.
{
	let ip_addr = join('\n', [
		'1: lo: <LOOPBACK,UP,LOWER_UP> mtu 65536 qdisc noqueue state UNKNOWN qlen 1000',
		'    inet 127.0.0.1/8 scope host lo',
		'4: eth0.2@eth0: <BROADCAST,MULTICAST,UP,LOWER_UP> mtu 1500 qdisc noqueue state UP qlen 1000',
		'    inet 203.0.113.7/24 brd 203.0.113.255 scope global eth0.2',
		'7: lanbr: <BROADCAST,MULTICAST,UP,LOWER_UP> mtu 1500 qdisc noqueue state UP qlen 1000',
		'    inet 10.0.1.1/24 brd 10.0.1.255 scope global lanbr',
		''
	]);
	let devices = [ 'lo', 'eth0', 'eth0.2', 'lanbr', 'br-lan' ];
	eq(adapt.lan_device({ configured: 'eth1', netifd: 'lanbr', devices }), 'eth1', 'lan device: configured wins');
	eq(adapt.lan_device({ configured: 'not a name', devices }), null, 'lan device: bad configured name refused');
	eq(adapt.lan_device({ configured: '', netifd: 'lanbr', devices }), 'lanbr', 'lan device: netifd lan');
	eq(adapt.lan_device({ netifd: 'gone', devices, address: '10.0.1.1', ip_addr }), 'br-lan',
		'lan device: br-lan when netifd has none');
	eq(adapt.lan_device({ devices: [ 'lo', 'lanbr' ], address: '10.0.1.1', ip_addr }), 'lanbr',
		'lan device: the device holding the LAN address');
	eq(adapt.lan_device({ devices: [ 'lo' ], address: '203.0.113.7', ip_addr }), 'eth0.2',
		'lan device: vlan device name without its parent');
	eq(adapt.lan_device({ devices: [ 'lo' ], address: '10.0.1.2', ip_addr }), null, 'lan device: none found');
}

// Redirect routes sing-tun left in the main table (`ip route show table all`).
{
	let iproute2 = join('\n', [
		'default via 192.0.2.1 dev pppoe-wan proto static ',
		'local 127.0.0.1 dev br-lan table 796908036 scope host ',
		'local 127.0.0.1 dev pppoe-wan scope host ',
		'local 127.0.0.1 dev br-lan scope host ',
		'local 127.0.0.1 dev lo table local proto kernel scope host src 127.0.0.1 ',
		'local 127.0.0.10 dev br-lan scope host ',
		'local ::1 dev wl1 metric 1024 pref medium',
		'local ::1 dev lo table local proto kernel metric 0 pref medium',
		''
	]);
	eq(adapt.redirect_leftovers(iproute2), [
		{ dst: '127.0.0.1', dev: 'pppoe-wan' }, { dst: '127.0.0.1', dev: 'br-lan' }, { dst: '::1', dev: 'wl1' }
	], 'redirect leftovers: main table only, not lo, not sing-tun\'s own table');
	let busybox = join('\n', [
		'local 127.0.0.1 dev eth0.2 scope host ',
		'local 127.0.0.1 dev lo table local scope host  src 127.0.0.1 ',
		'local ::1 dev br-lan  metric 1024 ',
		'local ::1 dev lo table local  metric 0 '
	]);
	eq(adapt.redirect_leftovers(busybox), [ { dst: '127.0.0.1', dev: 'eth0.2' }, { dst: '::1', dev: 'br-lan' } ],
		'redirect leftovers: busybox ip');
	eq(adapt.redirect_leftovers(null), [], 'redirect leftovers: no output');
}

// DNS spec parsing.
eq(adapt.parse_dns('https://1.1.1.1/dns-query'), { type: 'https', server: '1.1.1.1', path: '/dns-query' }, 'parse_dns https');
eq(adapt.parse_dns('9.9.9.9'), { type: 'udp', server: '9.9.9.9' }, 'parse_dns bare');
eq(adapt.parse_dns('tcp://[2606:4700:4700::1111]:53'), { type: 'tcp', server: '2606:4700:4700::1111', server_port: 53 }, 'parse_dns v6');
eq(adapt.parse_dns('ftp://x'), null, 'parse_dns rejects junk');

printf('%d passed, %d failed%s%s\n', passed, failed, singbox ? '' : ' (sing-box not found, schema checks skipped)',
	nft_checked ? '' : ' (nft not usable, rule checks skipped)');
exit(failed ? 1 : 0);
