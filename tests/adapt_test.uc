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

const singbox = (() => {
	let p = fs.popen('command -v sing-box 2>/dev/null');
	let path = trim(p.read('all') ?? '');
	p.close();
	return path != '' ? path : null;
})();

// sing-box opens local rule sets while checking, so compile tiny stand-ins.
function check_config(cfg, what) {
	if (!singbox)
		return;
	for (let rs in cfg.route?.rule_set ?? []) {
		if (fs.access(rs.path))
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

const RULES = {
	direct: {
		sets: [
			{ tag: 'sota-geoip-ru', path: '/tmp/sota-test-rules/sota-geoip-ru.srs', kind: 'ip' },
			{ tag: 'sota-geosite-ru', path: '/tmp/sota-test-rules/sota-geosite-ru.srs', kind: 'domain' }
		],
		domains: [ 'example.ru', 'full:only.example.org', 'keyword:yandex', '# comment', '' ],
		ips: [ '203.0.113.7', '198.51.100.0/24', 'garbage' ]
	},
	proxy: {
		sets: [ { tag: 'sg-geosite-youtube', path: '/tmp/sota-test-rules/sg-geosite-youtube.srs', kind: 'domain' } ],
		domains: [ '*.openai.com' ],
		ips: []
	}
};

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

	let b = adapt.build({ ...r, rules: RULES, clash: { port: 29090, secret: 's3cr3t' }, mixed_port: 2080,
		listen: [ '127.0.0.1', '192.168.1.1' ], final: 'proxy' });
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
	eq(find(c.inbounds, 'mixed-in').listen, '127.0.0.1', 'build: loopback mixed inbound');
	eq(find(c.inbounds, 'mixed-lan').listen, '192.168.1.1', 'build: LAN mixed inbound');

	eq(c.experimental.clash_api, { external_controller: '127.0.0.1:29090', secret: 's3cr3t' }, 'build: clash api');
	eq(c.route.final, 'proxy', 'build: final');
	eq(c.route.default_domain_resolver, 'dns-direct', 'build: server names resolve directly');

	let rules = c.route.rules;
	eq(rules[0], { action: 'sniff' }, 'build: sniff first');
	eq(rules[1], { protocol: 'dns', action: 'hijack-dns' }, 'build: dns hijack');
	eq(rules[3], { domain_suffix: [ 'openai.com' ], outbound: 'proxy' }, 'build: forced proxy domains before direct');
	eq(rules[4], { rule_set: [ 'sg-geosite-youtube' ], outbound: 'proxy' }, 'build: forced proxy rule sets');
	eq(rules[5], { domain: [ 'only.example.org' ], domain_suffix: [ 'example.ru' ], domain_keyword: [ 'yandex' ],
		outbound: 'direct' }, 'build: direct domains');
	eq(rules[6], { ip_cidr: [ '203.0.113.7/32', '198.51.100.0/24' ], outbound: 'direct' }, 'build: direct cidrs');
	eq(rules[7], { rule_set: [ 'sota-geoip-ru', 'sota-geosite-ru' ], outbound: 'direct' }, 'build: direct rule sets');
	eq(length(c.route.rule_set), 3, 'build: rule set definitions');
	eq(c.route.rule_set[0], { type: 'local', tag: 'sg-geosite-youtube', format: 'binary',
		path: '/tmp/sota-test-rules/sg-geosite-youtube.srs' }, 'build: local binary rule set');

	let dnsr = c.dns.rules;
	eq(dnsr[length(dnsr) - 1], { rule_set: [ 'sota-geosite-ru' ], server: 'dns-direct' },
		'build: only domain rule sets drive split DNS');
	eq(c.dns.final, 'dns-remote', 'build: dns final follows route final');
	eq(c.dns.servers[0].detour, 'proxy', 'build: remote DNS goes through the proxy');
	ok(!exists(c.dns.servers[1], 'detour'), 'build: direct DNS has no detour');

	check_config(c, 'fork-tun');
}

// Plain config, proxy mode, direct final, reserved tag collision.
{
	let r = adapt.extract(json(fixture('server-1.12.json')), '1.12.22');
	eq(map(r.proxies, p => p.tag), [ 'proxy-1', 'node-2' ], 'plain: reserved tag renamed');
	eq(r.group.outbounds, [ 'proxy-1', 'node-2' ], 'plain: group follows rename');
	eq(r.group.interval, '3m', 'plain: short interval kept');
	eq(r.group.tolerance, 50, 'plain: tolerance kept');
	eq(find(r.proxies, 'node-2').transport, { type: 'ws', path: '/ws', headers: { Host: 'example.org' } }, 'plain: ws transport kept');
	eq(find(r.proxies, 'proxy-1').tls.utls.fingerprint, 'firefox', 'plain: known fingerprint kept');

	let b = adapt.build({ ...r, mode: 'proxy', final: 'direct', selected: 'node-2', mixed_port: 3128,
		listen: [ '127.0.0.1' ], dns: { remote: 'tls://dns.google', direct: 'udp://77.88.8.8:53' },
		rules: { proxy: { domains: [ 'chatgpt.com' ] } }, clash: { port: 29091, secret: 'x' } });
	let c = b.config;

	ok(find(c.inbounds, 'tun-in') == null, 'proxy mode: no tun');
	eq(c.inbounds, [ { type: 'mixed', tag: 'mixed-in', listen: '127.0.0.1', listen_port: 3128 } ], 'proxy mode: one mixed inbound');
	eq(c.outbounds[0].default, 'node-2', 'proxy mode: selector keeps chosen node');
	eq(c.route.final, 'direct', 'proxy mode: direct final');
	eq(c.dns.final, 'dns-direct', 'proxy mode: dns final direct');
	eq(c.dns.servers[0], { tag: 'dns-remote', type: 'tls', server: 'dns.google', domain_resolver: 'dns-direct',
		detour: 'proxy' }, 'proxy mode: DoT by name gets a resolver');
	eq(c.dns.servers[1], { tag: 'dns-direct', type: 'udp', server: '77.88.8.8', server_port: 53 }, 'proxy mode: direct dns');
	eq(c.dns.rules, [ { domain_suffix: [ 'chatgpt.com' ], server: 'dns-remote' } ], 'proxy mode: forced domains use remote dns');
	ok(c.route.rule_set == null, 'proxy mode: no rule sets');

	check_config(c, 'plain-proxy');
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

// The live v1 connect shape: configuration object, empty multiplex/transport.
{
	let resp = json(fixture('connect-v1.json'));
	let r = adapt.extract(resp.configuration, '1.12.22');
	eq(map(r.proxies, p => p.tag), [ 'proxy-1', 'proxy-2' ], 'v1: proxies');
	ok(!exists(r.proxies[0], 'transport'), 'v1: empty transport omitted');
	eq(r.proxies[0].tls.utls.fingerprint, 'chrome', 'v1: qq mapped');
	eq(r.group, { type: 'urltest', tag: 'auto', outbounds: [ 'proxy-1', 'proxy-2' ], interval: '10m',
		idle_timeout: '12h', tolerance: 1000 }, 'v1: group');
	eq(length(r.warnings), 1, 'v1: only the fingerprint is reported');
	check_config(adapt.build({ ...r, clash: { port: 29090, secret: 'x' } }).config, 'v1-tun');
}

// DNS spec parsing.
eq(adapt.parse_dns('https://1.1.1.1/dns-query'), { type: 'https', server: '1.1.1.1', path: '/dns-query' }, 'parse_dns https');
eq(adapt.parse_dns('9.9.9.9'), { type: 'udp', server: '9.9.9.9' }, 'parse_dns bare');
eq(adapt.parse_dns('tcp://[2606:4700:4700::1111]:53'), { type: 'tcp', server: '2606:4700:4700::1111', server_port: 53 }, 'parse_dns v6');
eq(adapt.parse_dns('ftp://x'), null, 'parse_dns rejects junk');

printf('%d passed, %d failed%s\n', passed, failed, singbox ? '' : ' (sing-box not found, schema checks skipped)');
exit(failed ? 1 : 0);
