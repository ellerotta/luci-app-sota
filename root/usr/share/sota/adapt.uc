// SPDX-License-Identifier: MIT
//
// Sota config adapter.
//
// The Sota API hands out a complete sing-box config written for its own
// sing-box 1.14 fork. This module keeps only the proxy outbounds and the
// urltest group from it, strips every field the installed sing-box does not
// know, and builds a fresh config around them: our inbounds, split DNS,
// routing and rule sets, and a local clash API.
//
// Pure functions only, no I/O, so it can be unit-tested on fixtures.
// Load with: const adapt = loadfile('/usr/share/sota/adapt.uc')();

'use strict';

// Oldest schema we know. Fields carry a `since` version when they appeared
// later; the installed version decides whether they survive.
const BASE_VERSION = [ 1, 12 ];

const KNOWN_FINGERPRINTS = {
	chrome: true, firefox: true, edge: true, safari: true, '360': true,
	ios: true, android: true, random: true, randomized: true
};

// Node protocols the user may pin.
const PROTOCOLS = [ 'auto', 'vless', 'hysteria2' ];

// Fingerprints the fork offers that we deliberately replace.
const FINGERPRINT_MAP = { qq: 'chrome' };

// Tags we create ourselves; proxy tags from the server must not collide.
const RESERVED_TAGS = {
	proxy: true, auto: true, direct: true, block: true,
	'dns-remote': true, 'dns-direct': true,
	'mixed-in': true, 'mixed-lan': true, 'tun-in': true, 'tproxy-in': true
};

// Kept out of the tunnel. No prefix may reach the top of the address space
// (255.255.255.255, ff00::/8): sing-box 1.12's auto_redirect then fails to
// build its nftables sets ("netlink receive: file exists").
const PRIVATE_V4 = [ '10.0.0.0/8', '172.16.0.0/12', '192.168.0.0/16',
	'100.64.0.0/10', '169.254.0.0/16', '224.0.0.0/4' ];
const PRIVATE_V6 = [ 'fc00::/7', 'fe80::/10' ];

// Full tunnel where auto_redirect doesn't work: LAN TCP and UDP (IPv4) reach
// the tproxy inbound through an nftables table of our own and a fwmark rule
// ahead of sing-tun's auto_route rules (from 9000); everything else, router
// traffic and IPv6 included, stays on the tun.
const TPROXY = { table: 'sota', mark: 0x08000000, route_table: 216, priority: 2080 };
// Never proxied: besides the tun's exclusions, addresses a tun never sees.
const TPROXY_V4 = [ '0.0.0.0/8', '127.0.0.0/8', '240.0.0.0/4' ];
const IFNAME_RE = /^[A-Za-z0-9._@-]{1,15}$/;

// Field schemas. A value of `1` keeps the field as-is, a string names a
// nested schema, an object adds a `since` version: { s: 1, since: [1, 13] }.
const DIAL = {
	connect_timeout: 1, tcp_fast_open: 1, tcp_multi_path: 1, udp_fragment: 1
};

const SCHEMAS = {
	tls: {
		enabled: 1, disable_sni: 1, server_name: 1, insecure: 1, alpn: 1,
		min_version: 1, max_version: 1, cipher_suites: 1, certificate: 1,
		certificate_path: 1,
		fragment: { s: 1, since: [ 1, 12 ] },
		fragment_fallback_delay: { s: 1, since: [ 1, 12 ] },
		record_fragment: { s: 1, since: [ 1, 12 ] },
		ech: 'ech', utls: 'utls', reality: 'reality'
	},
	ech: { enabled: 1, config: 1, config_path: 1 },
	utls: { enabled: 1, fingerprint: 1 },
	reality: { enabled: 1, public_key: 1, short_id: 1 },
	multiplex: {
		enabled: 1, protocol: 1, max_connections: 1, min_streams: 1,
		max_streams: 1, padding: 1, brutal: 'brutal'
	},
	brutal: { enabled: 1, up_mbps: 1, down_mbps: 1 },
	obfs: { type: 1, password: 1 },
	transport_http: { type: 1, host: 1, path: 1, method: 1, headers: 1, idle_timeout: 1, ping_timeout: 1 },
	transport_ws: { type: 1, path: 1, headers: 1, max_early_data: 1, early_data_header_name: 1 },
	transport_quic: { type: 1 },
	transport_grpc: { type: 1, service_name: 1, idle_timeout: 1, ping_timeout: 1, permit_without_stream: 1 },
	transport_httpupgrade: { type: 1, host: 1, path: 1, headers: 1 }
};

const SERVER = { server: 1, server_port: 1 };

const OUTBOUNDS = {
	vless: { uuid: 1, flow: 1, network: 1, tls: 'tls', packet_encoding: 1, multiplex: 'multiplex', transport: 'transport' },
	vmess: { uuid: 1, security: 1, alter_id: 1, global_padding: 1, authenticated_length: 1, network: 1,
		tls: 'tls', packet_encoding: 1, multiplex: 'multiplex', transport: 'transport' },
	trojan: { password: 1, network: 1, tls: 'tls', multiplex: 'multiplex', transport: 'transport' },
	shadowsocks: { method: 1, password: 1, plugin: 1, plugin_opts: 1, network: 1, udp_over_tcp: 1, multiplex: 'multiplex' },
	hysteria2: { server_ports: 1, hop_interval: 1, up_mbps: 1, down_mbps: 1, obfs: 'obfs', password: 1,
		network: 1, tls: 'tls', brutal_debug: 1 },
	hysteria: { server_ports: 1, hop_interval: 1, up: 1, up_mbps: 1, down: 1, down_mbps: 1, obfs: 1, auth: 1,
		auth_str: 1, recv_window_conn: 1, recv_window: 1, disable_mtu_discovery: 1, network: 1, tls: 'tls' },
	tuic: { uuid: 1, password: 1, congestion_control: 1, udp_relay_mode: 1, udp_over_stream: 1,
		zero_rtt_handshake: 1, heartbeat: 1, network: 1, tls: 'tls' },
	anytls: { s: { password: 1, idle_session_check_interval: 1, idle_session_timeout: 1, min_idle_session: 1, tls: 'tls' },
		since: [ 1, 12 ] }
};

const URLTEST = { url: 1, interval: 1, tolerance: 1, idle_timeout: 1, interrupt_exist_connections: 1 };

function parse_version(str) {
	let m = match(`${str ?? ''}`, /(\d+)\.(\d+)(\.(\d+))?/);
	return m ? [ +m[1], +m[2], +(m[4] ?? 0) ] : null;
}

function version_ge(v, want) {
	for (let i = 0; i < length(want); i++) {
		let a = v[i] ?? 0, b = want[i];
		if (a != b)
			return a > b;
	}
	return true;
}

function duration_seconds(d) {
	if (type(d) == 'int' || type(d) == 'double')
		return d / 1e9;   // Go durations in JSON numbers are nanoseconds
	let total = 0, rest = `${d ?? ''}`, m;
	const units = { h: 3600, m: 60, s: 1, ms: 0.001 };
	while ((m = match(rest, /^([0-9.]+)(ms|h|m|s)(.*)$/))) {
		total += +m[1] * units[m[2]];
		rest = m[3];
	}
	return (rest == '' && total > 0) ? total : null;
}

// Copies the fields of `obj` allowed by `schema`. Dropped fields are reported
// as "<path>.<field>" in ctx.warnings.
function sanitize(obj, schema, path, ctx) {
	if (type(obj) != 'object')
		return obj;

	let out = {};
	for (let k, v in obj) {
		let spec = schema[k];

		if (type(spec) == 'object') {
			if (!version_ge(ctx.version, spec.since)) {
				push(ctx.warnings, `${path}.${k}: needs sing-box ${join('.', spec.since)}, dropped`);
				continue;
			}
			spec = spec.s;
		}

		if (spec == null) {
			push(ctx.warnings, `${path}.${k}: unknown field, dropped`);
			continue;
		}

		if (spec === 1) {
			out[k] = v;
		}
		else if (spec == 'transport') {
			// An empty transport means plain TCP. An unknown one makes the
			// whole outbound unusable, so the caller drops it.
			if (type(v) != 'object' || v.type == null)
				continue;
			let schema = SCHEMAS[`transport_${v.type}`];
			if (!schema) {
				push(ctx.warnings, `${path}.${k}: transport '${v.type}' is not supported by this sing-box`);
				return false;
			}
			out[k] = sanitize(v, schema, `${path}.${k}`, ctx);
		}
		else {
			out[k] = sanitize(v, SCHEMAS[spec], `${path}.${k}`, ctx);
		}
	}

	if (schema === SCHEMAS.utls && out.fingerprint != null) {
		let fp = lc(`${out.fingerprint}`);
		if (FINGERPRINT_MAP[fp]) {
			push(ctx.warnings, `${path}.fingerprint: '${fp}' mapped to '${FINGERPRINT_MAP[fp]}'`);
			fp = FINGERPRINT_MAP[fp];
		}
		else if (!KNOWN_FINGERPRINTS[fp]) {
			push(ctx.warnings, `${path}.fingerprint: unknown '${fp}', using 'chrome'`);
			fp = 'chrome';
		}
		out.fingerprint = fp;
	}

	return out;
}

function sanitize_outbound(ob, ctx) {
	let spec = OUTBOUNDS[ob.type];
	let path = `outbound '${ob.tag}'`;

	if (type(spec) == 'object' && spec.since) {
		if (!version_ge(ctx.version, spec.since)) {
			push(ctx.warnings, `${path}: type '${ob.type}' needs sing-box ${join('.', spec.since)}, dropped`);
			return null;
		}
		spec = spec.s;
	}

	let schema = { type: 1, tag: 1, ...SERVER, ...DIAL, ...spec };
	let out = sanitize(ob, schema, path, ctx);
	if (out === false) {
		push(ctx.warnings, `${path}: dropped`);
		return null;
	}
	if (!out.server || !out.server_port) {
		push(ctx.warnings, `${path}: no server address, dropped`);
		return null;
	}
	return out;
}

// Accepts the sing-box config the API hands out (`configuration` object of
// the connect response, or a JSON string of it) and returns
// { proxies, group, warnings, dropped }.
function extract(server_config, version) {
	let ctx = { version: parse_version(version) ?? BASE_VERSION, warnings: [] };
	let cfg = server_config;

	if (type(cfg) == 'string') {
		try { cfg = json(cfg); }
		catch (e) { die('server config is not valid JSON'); }
	}
	if (type(cfg) != 'object')
		die('server config is not a JSON object');

	// The fork may also carry endpoints; only outbounds are of interest.
	let all = [];
	for (let section in [ 'outbounds', 'endpoints' ])
		if (type(cfg[section]) == 'array')
			for (let ob in cfg[section])
				if (type(ob) == 'object' && type(ob.type) == 'string')
					push(all, ob);

	let proxies = [], groups = [], dropped = [], renames = {}, used = {};

	for (let ob in all) {
		if (ob.type == 'urltest' || ob.type == 'selector') {
			push(groups, ob);
			continue;
		}
		if (ob.type in [ 'direct', 'block', 'dns' ])
			continue;
		if (!exists(OUTBOUNDS, ob.type)) {
			push(ctx.warnings, `outbound '${ob.tag}': type '${ob.type}' is not supported, dropped`);
			push(dropped, ob.tag);
			continue;
		}

		let clean = sanitize_outbound(ob, ctx);
		if (!clean) {
			push(dropped, ob.tag);
			continue;
		}

		let tag = `${clean.tag ?? ''}`;
		if (tag == '' || RESERVED_TAGS[tag] || used[tag]) {
			let n = length(proxies) + 1, alt;
			while (used[alt = `node-${n}`] || RESERVED_TAGS[alt])
				n++;
			push(ctx.warnings, `outbound '${tag}': renamed to '${alt}'`);
			renames[tag] = alt;
			tag = alt;
		}
		clean.tag = tag;
		used[tag] = true;
		push(proxies, clean);
	}

	if (!length(proxies))
		die('server_config contains no usable proxy outbound');

	// Keep the first urltest group that references our proxies.
	let group = null;
	for (let g in groups) {
		if (g.type != 'urltest' || type(g.outbounds) != 'array')
			continue;
		let members = filter(map(g.outbounds, t => renames[t] ?? t), t => used[t]);
		if (!length(members))
			continue;
		group = sanitize(g, { ...URLTEST, outbounds: 1, type: 1, tag: 1 }, `group '${g.tag}'`, ctx);
		delete group.type;
		delete group.tag;
		group.outbounds = uniq(members);
		break;
	}
	if (!group)
		group = { outbounds: map(proxies, p => p.tag) };

	// Fresh delays drive the status card; don't wait 12 hours for them.
	let secs = duration_seconds(group.interval);
	if (secs == null || secs > 600)
		group.interval = '10m';

	group = { type: 'urltest', tag: 'auto', ...group };

	return { proxies, group, warnings: ctx.warnings, dropped };
}

// "udp://1.1.1.1", "tls://1.1.1.1:853", "https://1.1.1.1/dns-query",
// "tcp://9.9.9.9" or a bare address (UDP).
function parse_dns(spec) {
	let s = trim(`${spec ?? ''}`);
	let m = match(s, /^(udp|tcp|tls|https|quic|h3):\/\/(\[[^\]]+\]|[^\/:]+)(:(\d+))?(\/.*)?$/);
	let out;

	if (m) {
		out = { type: m[1], server: replace(m[2], /^\[|\]$/g, '') };
		if (m[4])
			out.server_port = +m[4];
		if (m[5] && m[1] in [ 'https', 'h3' ])
			out.path = m[5];
	}
	else if (match(s, /^[0-9a-fA-F.:]+$/)) {
		out = { type: 'udp', server: s };
	}
	else {
		return null;
	}
	return out;
}

function is_ip(s) {
	return !!match(s, /^[0-9.]+$/) || !!match(s, /^[0-9a-fA-F:]+$/);
}

function cidr(s) {
	s = trim(s);
	if (s == '' || !match(s, /^[0-9a-fA-F.:]+(\/\d+)?$/))
		return null;
	if (index(s, '/') >= 0)
		return s;
	return index(s, ':') >= 0 ? `${s}/128` : `${s}/32`;
}

function v4_int(a) {
	let p = match(a, /^(\d+)\.(\d+)\.(\d+)\.(\d+)$/);
	return p ? ((+p[1] << 24) | (+p[2] << 16) | (+p[3] << 8) | +p[4]) & 0xffffffff : null;
}

// Extra single addresses to keep out of the tunnel. Overlapping prefixes make
// sing-box's auto_redirect nftables sets fail, so drop anything a built-in
// exclusion already covers.
function extra_excludes(list) {
	let out = [];
	for (let a in list ?? []) {
		a = trim(`${a}`);
		let n = v4_int(a), covered = a == '255.255.255.255';
		if (n == null) {
			if (!match(a, /^[0-9a-fA-F:]+$/) || index(a, ':') < 0 || match(lc(a), /^(f[cd]|fe[89ab]|ff)/))
				continue;
		}
		else {
			for (let c in PRIVATE_V4) {
				let m = split(c, '/'), bits = +m[1];
				let mask = bits == 0 ? 0 : (0xffffffff << (32 - bits)) & 0xffffffff;
				if ((n & mask) == (v4_int(m[0]) & mask))
					covered = true;
			}
		}
		if (!covered)
			push(out, cidr(a));
	}
	return uniq(out);
}

// opts:
//   proxies, group      from extract()
//   version             installed sing-box version string
//   mode                'tun' (default) | 'proxy'
//   mixed_port          int
//   listen              [ '127.0.0.1', '<lan ip>' ]
//   tun                 { name, mtu, stack, exclude: [ addresses kept out of the tunnel ],
//                         auto_redirect: false for kernels without nftables support for it }
//   tproxy              null or { port }: a tproxy inbound on 127.0.0.1 for LAN
//                       traffic (tun mode without auto_redirect, see tproxy_nft)
//   dns                 { remote, direct, strategy }   (spec strings)
//   split               null (everything through Sota) or
//                       { mode: 'bypass' | 'through', sets: [ { tag, path, kind } ],
//                         domains: [ 'example.com', … ] }
//                       bypass: listed traffic goes direct, the rest through Sota
//                       through: only listed traffic goes through Sota
//                       domains match themselves and their subdomains
//                       kind: 'domain' | 'ip'; DNS follows the same split
//   clash               { port, secret }
//   log_level           sing-box log level
//   selected            default member of the 'proxy' selector
//   protocol            'auto' (default): every node in the urltest group;
//                       'vless' | 'hysteria2': only that protocol's nodes, when
//                       the location has any
//   fingerprint         uTLS fingerprint for nodes that use uTLS; empty keeps
//                       the server's
//   bypass              [ cidrs ] sent direct before anything else, as an inline
//                       rule set: Sota's own servers, so LAN devices running their
//                       own Sota connection don't end up in a tunnel inside a tunnel
// Returns { config, warnings }.
function build(opts) {
	let warnings = [];
	let mode = opts.mode == 'proxy' ? 'proxy' : 'tun';
	let port = +(opts.mixed_port ?? 2080);

	let proxies = opts.proxies, group = opts.group;
	let proto = opts.protocol ?? 'auto';
	if (proto != 'auto') {
		let only = filter(proxies, p => p.type == proto);
		if (length(only)) {
			let tags = map(only, p => p.tag);
			proxies = only;
			group = { ...group, outbounds: filter(group.outbounds, t => t in tags) };
			if (!length(group.outbounds))
				group.outbounds = tags;
		}
		else {
			push(warnings, `protocol: this location has no ${proto} node, using all nodes`);
		}
	}

	let fp = opts.fingerprint;
	if (fp) {
		if (KNOWN_FINGERPRINTS[fp])
			proxies = map(proxies, p => p.tls?.utls ?
				{ ...p, tls: { ...p.tls, utls: { ...p.tls.utls, fingerprint: fp } } } : p);
		else
			push(warnings, `fingerprint: unknown '${fp}', keeping the server's`);
	}

	// Outbounds: selector -> [auto (urltest), nodes...], plus direct.
	let members = map(proxies, p => p.tag);
	let selected = opts.selected;
	if (selected != 'auto' && !(selected in members))
		selected = 'auto';

	let outbounds = [
		{ type: 'selector', tag: 'proxy', outbounds: [ 'auto', ...members ], default: selected,
		  interrupt_exist_connections: true },
		group,
		...proxies,
		{ type: 'direct', tag: 'direct' }
	];

	// Inbounds.
	let inbounds = [];
	let listen = uniq(filter(opts.listen ?? [ '127.0.0.1' ], a => a));
	for (let i, addr in listen)
		push(inbounds, {
			type: 'mixed', tag: i == 0 ? 'mixed-in' : (i == 1 ? 'mixed-lan' : `mixed-${i}`),
			listen: addr, listen_port: port
		});

	if (mode == 'tun') {
		let t = opts.tun ?? {};
		push(inbounds, {
			type: 'tun', tag: 'tun-in',
			interface_name: t.name ?? 'sota-tun',
			address: [ '172.19.0.1/30', 'fdfe:dcba:9876::1/126' ],
			mtu: +(t.mtu ?? 1500),
			stack: t.stack ?? 'mixed',
			auto_route: true,
			auto_redirect: t.auto_redirect !== false,
			strict_route: true,
			route_exclude_address: [ ...PRIVATE_V4, ...PRIVATE_V6,
				...extra_excludes(t.exclude) ]
		});
		if (opts.tproxy)
			push(inbounds, { type: 'tproxy', tag: 'tproxy-in', listen: '127.0.0.1', listen_port: +opts.tproxy.port });
	}

	let split = opts.split;
	let listed = split?.mode == 'through' ? 'proxy' : 'direct';
	let final = (split && split.mode == 'through') ? 'direct' : 'proxy';

	let rule_set = [], dns_rules = [], tags = [], domainTags = [];
	for (let s in split?.sets ?? []) {
		if (!s?.tag || !s?.path || s.tag in tags)
			continue;
		push(rule_set, { type: 'local', tag: s.tag, format: 'binary', path: s.path });
		push(tags, s.tag);
		if (s.kind != 'ip')
			push(domainTags, s.tag);
	}

	let domains = uniq(filter(map(split?.domains ?? [], d => replace(lc(trim(`${d}`)), /^\*?\./, '')),
		d => match(d, /^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z0-9-]{2,}$/)));
	let dnsServer = listed == 'direct' ? 'dns-direct' : 'dns-remote';

	let route_rules = [
		{ action: 'sniff' },
		{ protocol: 'dns', action: 'hijack-dns' },
		{ ip_is_private: true, outbound: 'direct' }
	];
	let bypass = uniq(filter(map(opts.bypass ?? [], cidr), c => c != null));
	if (length(bypass)) {
		push(rule_set, { type: 'inline', tag: 'sota-servers', rules: [ { ip_cidr: bypass } ] });
		push(route_rules, { rule_set: [ 'sota-servers' ], outbound: 'direct' });
	}
	if (length(domains)) {
		push(route_rules, { domain_suffix: domains, outbound: listed });
		push(dns_rules, { domain_suffix: domains, server: dnsServer });
	}
	if (length(tags))
		push(route_rules, { rule_set: tags, outbound: listed });
	if (length(domainTags))
		push(dns_rules, { rule_set: domainTags, server: dnsServer });

	// DNS. The direct resolver also resolves proxy server names.
	let remote = parse_dns(opts.dns?.remote ?? 'udp://1.1.1.1');
	let direct = parse_dns(opts.dns?.direct ?? 'udp://77.88.8.8');
	if (!remote) {
		push(warnings, `remote DNS '${opts.dns?.remote}' is not valid, using 1.1.1.1`);
		remote = { type: 'udp', server: '1.1.1.1' };
	}
	if (!direct || !is_ip(direct.server)) {
		push(warnings, `direct DNS '${opts.dns?.direct}' must be an IP address, using 77.88.8.8`);
		direct = { type: 'udp', server: '77.88.8.8' };
	}
	if (!is_ip(remote.server))
		remote.domain_resolver = 'dns-direct';

	let dns = {
		servers: [
			{ tag: 'dns-remote', ...remote, detour: 'proxy' },
			{ tag: 'dns-direct', ...direct }
		],
		rules: dns_rules,
		final: final == 'proxy' ? 'dns-remote' : 'dns-direct',
		strategy: opts.dns?.strategy ?? 'ipv4_only'
	};

	let route = {
		rules: route_rules,
		final,
		auto_detect_interface: true,
		default_domain_resolver: 'dns-direct'
	};
	if (length(rule_set))
		route.rule_set = rule_set;

	let config = {
		log: { level: opts.log_level ?? 'warn', timestamp: false },
		dns,
		inbounds,
		outbounds,
		route,
		experimental: {
			clash_api: {
				external_controller: `127.0.0.1:${+(opts.clash?.port ?? 29090)}`,
				secret: opts.clash?.secret ?? ''
			},
			cache_file: { enabled: true, path: 'cache.db' }
		}
	};

	return { config, warnings };
}

// nftables script for the tproxy inbound, applied with `nft -f`; replaces
// the table atomically. Only expressions kernels without conntrack marks
// have: meta, payload, set lookups, ct direction, fib in the ip family,
// socket, tproxy, counter.
// opts:
//   port      tproxy inbound port
//   lan       [ ifnames ] whose traffic is proxied
//   exclude   [ addresses ] kept out like the tun's exclude (IPv4 used)
function tproxy_nft(opts) {
	let lan = uniq(filter(opts.lan ?? [], d => match(`${d}`, IFNAME_RE)));
	if (!length(lan))
		die('tproxy needs a LAN interface');
	let exclude = [ ...TPROXY_V4, ...PRIVATE_V4,
		...filter(extra_excludes(opts.exclude), a => index(a, ':') < 0) ];
	let mark = sprintf('0x%08x', TPROXY.mark);
	return join('\n', [
		`table ip ${TPROXY.table}`,
		`delete table ip ${TPROXY.table}`,
		'',
		`table ip ${TPROXY.table} {`,
		'\tset exclude {',
		'\t\ttype ipv4_addr',
		'\t\tflags interval',
		'\t\tauto-merge',
		`\t\telements = { ${join(', ', exclude)} }`,
		'\t}',
		'',
		'\tchain prerouting {',
		'\t\ttype filter hook prerouting priority mangle; policy accept;',
		`\t\tiifname != { ${join(', ', map(lan, d => `"${d}"`))} } return`,
		'\t\tct direction reply return',
		'\t\tip daddr @exclude return',
		'\t\tfib daddr type local return',
		`\t\tmeta l4proto tcp socket transparent 1 meta mark set meta mark | ${mark} accept`,
		`\t\tmeta l4proto { tcp, udp } tproxy to 127.0.0.1:${+opts.port} meta mark set meta mark | ${mark} counter accept`,
		'\t}',
		'}',
		''
	]);
}

// The LAN device whose traffic tproxy takes. Not every router has a netifd
// `lan` interface; some create br-lan themselves.
// opts:
//   configured   UCI lan_device; used as-is when set ('' = auto)
//   netifd       l3_device of netifd's lan interface, if any
//   devices      [ names of existing devices ]
//   address      the LAN IPv4 address
//   ip_addr      output of `ip -4 addr show` (iproute2 or busybox)
// Returns the configured device, else netifd's, else br-lan, else the
// device holding the LAN address; null when nothing fits.
function lan_device(opts) {
	let configured = `${opts.configured ?? ''}`;
	if (configured != '')
		return match(configured, IFNAME_RE) ? configured : null;
	let exists = d => d != null && match(`${d}`, IFNAME_RE) && (d in (opts.devices ?? []));
	if (exists(opts.netifd))
		return opts.netifd;
	if (exists('br-lan'))
		return 'br-lan';
	if (!opts.address)
		return null;
	let dev = null, m;
	for (let line in split(opts.ip_addr ?? '', '\n')) {
		if ((m = match(line, /^\d+: ([^:@ ]+)[@:]/)))
			dev = m[1];
		else if (dev && (m = match(line, /^\s+inet ([0-9.]+)\//)) && m[1] == opts.address)
			return dev;
	}
	return null;
}

// sing-tun 0.8 (sing-box 1.13) gives auto_redirect a local route to 127.0.0.1
// and ::1 per interface in a table of its own, picked with int(rand.Uint32()).
// On 32-bit systems that id is negative half the time, the routes land in the
// main table, nothing removes them, and the next such start fails with "file
// exists". Returns those routes from `ip route show table all` (iproute2 or
// busybox; main-table routes are the ones without a table name):
// [ { dst, dev } ].
function redirect_leftovers(text) {
	let out = [], m;
	for (let line in split(text ?? '', '\n'))
		if ((m = match(line, /^local (127\.0\.0\.1|::1) dev ([^ ]+)( |$)/)) && !match(line, / table /) &&
		    m[2] != 'lo' && match(m[2], IFNAME_RE))
			push(out, { dst: m[1], dev: m[2] });
	return out;
}

return {
	BASE_VERSION, TPROXY, KNOWN_FINGERPRINTS, PROTOCOLS, parse_version, version_ge, extract, parse_dns,
	build, tproxy_nft, lan_device, redirect_leftovers
};
