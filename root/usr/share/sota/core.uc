// SPDX-License-Identifier: MIT
//
// Sota runtime: API client, session and config generation, rule sets and
// status. Shared by the rpcd plugin and /usr/libexec/sota/sota-ctl.
// Load with: const core = loadfile('/usr/share/sota/core.uc')();

'use strict';

const fs = require('fs');
const uci = require('uci');
const adapt = loadfile('/usr/share/sota/adapt.uc')();

// build-ipk.sh writes the full version (with the git sha) next to this file.
const VERSION = trim(fs.readfile('/usr/share/sota/version') ?? '') || '0.1.0';
// The API answers on several names; sotacdn.com is SNI-blocked by some ISPs.
// Tried in order (the last host that worked goes first); lteswag.com, the
// Linux client's own host, also has the IP the client bakes in.
const API_HOSTS = [ 'lteswag.com', 'sotacdn.net', 'sotacdn.com' ];
const PINNED = { 'lteswag.com': '178.248.232.181' };
// The API address found by the actualizer (or the last one that worked).
const API_URL_FILE = '/etc/sota/api-url';
const ACTUALIZE = '/usr/libexec/sota/actualize';
const ACTUALIZE_STAMP = '/var/run/sota/actualized';
// Every host the actualizer found, working one first.
const API_HOSTS_FILE = '/etc/sota/api-hosts.json';

// The actualizer can take up to ~90 s. rpcd must not block that long, so
// there it runs in the background; sota-ctl (init, timers) waits for it.
let sync_actualize = false;

function set_sync(on) {
	sync_actualize = !!on;
}
// Set by sota-run when this kernel can't do sing-box's auto_redirect.
const NO_REDIRECT = '/etc/sota/no-auto-redirect';
const API_PREFIX = '/api/v2/public';

const SINGBOX = '/usr/bin/sing-box';
const BOX = '/usr/libexec/sota/sota-box';
const SIGN = '/usr/libexec/sota/sign';
const OPEN = '/usr/libexec/sota/open';
const NL = '/usr/bin/sota-nl';
const BRAND = '/etc/sota/brand.json';
const INIT = '/etc/init.d/sota';

const RUN = '/var/run/sota';
const CONF_DIR = '/var/etc/sota';
const CONF = `${CONF_DIR}/config.json`;
// nftables rules for the tproxy inbound; present only while gen() chose it.
const TPROXY_NFT = `${CONF_DIR}/tproxy.nft`;
const WORK = '/var/lib/sota';
const PERSIST = '/etc/sota';
const SESSION = `${PERSIST}/session.json`;
const LOCATIONS = `${WORK}/locations.json`;
const PIDFILE = '/var/run/sota.pid';
const RULES_JOB = `${RUN}/rules.json`;
const LAST_ERROR = `${RUN}/last_error.json`;

const LOCATIONS_TTL = 3600;
const SESSION_REUSE = 86400;

const DEFAULTS = {
	enabled: '0', access_key: '', hwid: '', mode: 'tun', mixed_port: '2080',
	listen_lan: '1', gate_id: '', selected: 'auto', stop_podkop: '0', log_level: 'warn',
	dns_remote: 'udp://1.1.1.1', dns_direct: 'udp://77.88.8.8',
	clash_port: '29090', tun_stack: 'gvisor', tun_mtu: '1500', api_base: '',
	split: '1', split_mode: 'bypass', bypass_sota: '1', rules_storage: 'tmpfs', rules_interval: '24',
	lan_tproxy: '1', tproxy_port: '29091', lan_device: '', protocol: 'auto', fingerprint: ''
};

// UCI lists: favourite locations, Sota lists switched off, the user's domains.
const LISTS = [ 'favorite', 'split_off', 'split_domain' ];

function q(s) {
	return `'${replace(`${s ?? ''}`, "'", "'\\''")}'`;
}

function log(msg, prio) {
	system([ 'logger', '-t', 'sota', '-p', `daemon.${prio ?? 'info'}`, `${msg}` ]);
}

// Runs a shell command, returns { code, out } with stderr merged.
function run(cmd) {
	let p = fs.popen(`${cmd} 2>&1`, 'r');
	if (!p)
		return { code: -1, out: '' };
	let out = p.read('all') ?? '';
	let code = p.close();
	return { code, out: rtrim(out) };
}

function read_json(path) {
	let s = fs.readfile(path);
	if (s == null)
		return null;
	try { return json(s); }
	catch (e) { return null; }
}

function random_hex(bytes) {
	let f = fs.open('/dev/urandom', 'r');
	let raw = f.read(bytes);
	f.close();
	return hexenc(raw);
}

// Atomic write with a restrictive mode. Paths are ours, never user input.
function write_file(path, data, mode) {
	let tmp = `${path}.${random_hex(4)}.tmp`;
	if (fs.writefile(tmp, data) == null)
		return false;
	fs.chmod(tmp, mode ?? 0o600);
	return !!fs.rename(tmp, path);
}

function write_json(path, obj, mode) {
	return write_file(path, sprintf('%J', obj), mode);
}

// Creates every missing level; /var/lib doesn't exist on a fresh boot.
function mkdir_p(path, mode) {
	let cur = '';
	for (let part in split(path, '/')) {
		if (part == '')
			continue;
		cur += `/${part}`;
		if (!fs.stat(cur))
			fs.mkdir(cur, cur == path ? (mode ?? 0o755) : 0o755);
	}
	return fs.stat(path)?.type == 'directory';
}

function ensure_dirs() {
	for (let d in [ RUN, CONF_DIR, PERSIST ]) {
		mkdir_p(d, 0o700);
		fs.chmod(d, 0o700);
	}
	mkdir_p(WORK, 0o755);
}

function new_hwid() {
	let h = random_hex(16);
	return sprintf('%s-%s-4%s-%s-%s', substr(h, 0, 8), substr(h, 8, 4), substr(h, 13, 3),
		substr(h, 16, 4), substr(h, 20, 12));
}

function mask(s) {
	s = `${s ?? ''}`;
	if (length(s) <= 8)
		return length(s) ? '••••' : '';
	return `${substr(s, 0, 4)}••••${substr(s, -4)}`;
}

function iso_to_epoch(s) {
	if (type(s) == 'int' || type(s) == 'double')
		return s > 1e11 ? int(s / 1000) : int(s);
	let m = match(`${s ?? ''}`, /^(\d{4})-(\d{2})-(\d{2})([T ](\d{2}):(\d{2})(:(\d{2}))?(\.\d+)?)?(Z|([+-])(\d{2}):?(\d{2}))?$/);
	if (!m)
		return null;
	let t = timegm({ year: +m[1], mon: +m[2], mday: +m[3], hour: +(m[5] ?? 0), min: +(m[6] ?? 0), sec: +(m[8] ?? 0) });
	if (m[11])
		t -= (m[11] == '+' ? 1 : -1) * (+m[12] * 3600 + +m[13] * 60);
	return t;
}

// Key names and value types only, never values. Used to report response
// shapes we don't understand without leaking anything.
function shape(v, depth) {
	depth ??= 0;
	switch (type(v)) {
	case 'object':
		if (depth > 3) return '{…}';
		let o = {};
		for (let k, x in v) o[k] = shape(x, depth + 1);
		return o;
	case 'array':
		return length(v) ? [ shape(v[0], depth + 1) ] : [];
	default:
		return type(v) ?? 'null';
	}
}

function log_shape(what, data) {
	log(`unrecognised ${what} response shape: ${sprintf('%J', shape(data))}`, 'warn');
}

function conf() {
	let main = uci.cursor().get_all('sota', 'main') ?? {};
	let out = { ...DEFAULTS };
	for (let k, v in main)
		if (substr(k, 0, 1) != '.')
			out[k] = v;
	for (let k in LISTS)
		out[k] = type(out[k]) == 'array' ? out[k] : (out[k] ? [ out[k] ] : []);
	return out;
}

function uci_set(values) {
	let c = uci.cursor();
	if (!c.get('sota', 'main'))
		c.set('sota', 'main', 'sota');
	for (let k, v in values) {
		if (v == null || (type(v) == 'array' && !length(v)))
			c.delete('sota', 'main', k);
		else
			c.set('sota', 'main', k, type(v) == 'array' ? v : `${v}`);
	}
	c.commit('sota');
	fs.chmod('/etc/config/sota', 0o600);
}

// X-HwID: a UCI override wins; otherwise the Linux client's id from
// `sota-nl hwid` (sha256 of /etc/sota/machine-id, created once).
function hwid() {
	let c = conf();
	if (c.hwid)
		return c.hwid;
	let cached = trim(fs.readfile(`${RUN}/hwid`) ?? '');
	if (cached != '')
		return cached;
	let r = fs.access(NL, 'x') ? run(`${NL} hwid`) : { code: 1 };
	if (r.code == 0 && match(r.out, /^[0-9a-f]{64}$/)) {
		ensure_dirs();
		write_file(`${RUN}/hwid`, r.out);
		return r.out;
	}
	let id = new_hwid();
	uci_set({ hwid: id });
	log('sota-nl is missing; generated a fallback device id', 'warn');
	return id;
}

function brand_info() {
	let b = read_json(BRAND);
	if (type(b) != 'object' || !b.autograph)
		return { present: false };
	return { present: true, release_id: b.release_id ?? null, mtime: fs.stat(BRAND)?.mtime };
}

function singbox_version() {
	let st = fs.stat(SINGBOX);
	if (!st)
		return null;
	let cache = read_json(`${RUN}/version.json`);
	if (cache?.mtime == st.mtime)
		return cache.version;
	let r = run(`${SINGBOX} version`);
	let v = match(r.out, /version ([0-9][0-9A-Za-z.+-]*)/)?.[1];
	if (v) {
		ensure_dirs();
		write_json(`${RUN}/version.json`, { mtime: st.mtime, version: v }, 0o644);
	}
	return v;
}

function set_last_error(err) {
	if (err)
		write_json(LAST_ERROR, { ...err, at: time() }, 0o600);
	else
		fs.unlink(LAST_ERROR);
}

const CURL_ERRORS = {
	'6': 'Could not resolve the API host. Check the router\'s DNS',
	'7': 'Could not connect to the API host',
	'28': 'The API did not answer in time',
	'35': 'TLS handshake with the API failed',
	'60': 'The API certificate could not be verified. Check the router clock and ca-bundle'
};

function api_error(code, message, status) {
	return { ok: false, error: { code, message, status } };
}

function error_text(data, raw) {
	if (type(data) == 'object') {
		let e = data.error ?? data.response?.error ?? data.message ?? data.detail ?? data.code;
		if (type(e) == 'object')
			e = e.message ?? e.code ?? sprintf('%J', e);
		if (e != null)
			return `${e}`;
	}
	return substr(trim(raw ?? ''), 0, 200);
}

// Maps an HTTP status plus error text to a stable error code for the UI.
function classify(status, data, raw) {
	let msg = error_text(data, raw);
	let m = lc(msg);

	if (match(m, /signature_invalid|signature|x-nl|attest|seal/))
		return brand_info().present ?
			api_error('client_outdated', 'Client release outdated: re-extract brand.json from the latest Linux client', status) :
			api_error('brand_missing', 'Client release file missing: /etc/sota/brand.json', status);
	if (match(m, /device_limit|too many devices|device limit/))
		return api_error('device_limit', 'Device limit reached for this account. Remove a device in the Sota app', status);
	if (match(m, /clock_skew|clock|timestamp/))
		return api_error('clock_skew', 'The router clock is off. Check NTP', status);
	if (status == 402 || match(m, /subscription_expired|expired|inactive/))
		return api_error('subscription_expired', 'The subscription is not active', status);
	if (status == 429 || match(m, /rate_limited|too many requests/))
		return api_error('rate_limited', 'Too many requests. Try again in a minute', status);
	if (status == 401 || match(m, /invalid.*key|key.*invalid|unauthori/))
		return api_error('key_invalid', 'The access key was rejected', status);
	if (status == 400 && match(m, /required|missing/))
		return api_error('headers_missing', `The request was incomplete: ${msg}`, status);
	if (status == 403)
		return api_error('forbidden', msg || 'Access denied', status);
	if (status == 404)
		return api_error('not_found', msg || 'Not found', status);
	if (status >= 500)
		return api_error('server', `Sota API error ${status}`, status);
	return api_error('http', msg || `HTTP ${status}`, status);
}

function executable(path) {
	return fs.access(path, 'x');
}

// Lets an external helper add request headers and optionally replace the
// body. Contract (README "Request signing hook"):
//   stdin  {"method", "path", "body", "hwid", "request_id"}
//   stdout {"headers": {...}, "body"?: "...", "body_base64"?: "..."}
function sign_request(req) {
	if (!executable(SIGN))
		return { headers: {} };
	let input = `${RUN}/sign.${req.request_id}.in`;
	write_json(input, req);
	let r = run(`${q(SIGN)} < ${q(input)}`);
	fs.unlink(input);
	if (r.code != 0)
		return { error: `signing helper failed (${r.code}): ${substr(r.out, 0, 200)}` };
	try {
		let out = json(r.out);
		return { headers: type(out?.headers) == 'object' ? out.headers : {}, body: out?.body,
		         body_base64: out?.body_base64 };
	}
	catch (e) {
		return { error: 'signing helper returned invalid JSON' };
	}
}

// Signed routes answer with an AES-256-GCM body, flagged by
// x-content-encryption (see docs/identity.md).
function is_sealed(headers) {
	return !!match(lc(headers ?? ''), /(^|\n)(x-content-encryption:|nl-seal[^:\n]*:|content-type:[^\n]*seal)/);
}

function url_host(u) {
	return lc(match(`${u ?? ''}`, /^[a-z]+:\/\/([^\/:?#]+)/)?.[1] ?? '');
}

function valid_base(u) {
	return !!match(`${u ?? ''}`, /^https?:\/\/[A-Za-z0-9.-]+(:\d+)?(\/[A-Za-z0-9._~\/-]*)?$/);
}

// The API bases to try, best first: a pinned api_base alone (from a
// sota://…?api= key or set by hand), else the discovered address followed by
// the built-in hosts.
function api_hosts(c) {
	if (c.api_base != '')
		return [ { base: rtrim(c.api_base, '/'), host: url_host(c.api_base) } ];
	let found = rtrim(trim(fs.readfile(API_URL_FILE) ?? ''), '/');
	let out = valid_base(found) ? [ { base: found, host: url_host(found) } ] : [];
	for (let b in read_json(API_HOSTS_FILE) ?? []) {
		b = rtrim(`${b}`, '/');
		if (valid_base(b) && !length(filter(out, x => x.base == b)))
			push(out, { base: b, host: url_host(b) });
	}
	for (let h in API_HOSTS)
		if (!length(filter(out, x => x.host == h)))
			push(out, { base: `https://${h}`, host: h });
	return out;
}

function remember_base(base) {
	let old = rtrim(trim(fs.readfile(API_URL_FILE) ?? ''), '/');
	if (conf().api_base == '' && valid_base(base) && old != base) {
		ensure_dirs();
		write_file(API_URL_FILE, base, 0o644);
		log(old != '' ? `The SOTA API moved from ${old} to ${base}` : `using the SOTA API at ${base}`);
	}
}

// Asks the actualizer (sota-nl actualize) for the current API address; at
// most every 5 minutes unless forced. Returns the new base or null.
function actualize(force) {
	let c = conf();
	if (c.api_base != '' || !fs.access(ACTUALIZE, 'x'))
		return null;
	let last = +trim(fs.readfile(ACTUALIZE_STAMP) ?? '0');
	if (!force && time() - last < 300)
		return null;
	ensure_dirs();
	write_file(ACTUALIZE_STAMP, `${time()}`, 0o644);
	let cur = api_hosts(c)[0]?.base ?? '';
	let ef = `${RUN}/actualize.err`;
	// stdout: one JSON line {"api", "hosts", "from", "checked"}; stderr: the reason on failure.
	let r = run(`(${q(ACTUALIZE)} ${q(cur)} 2>${q(ef)})`);
	let err = trim(fs.readfile(ef) ?? '');
	fs.unlink(ef);
	let res = null;
	for (let line in split(r.out, '\n'))
		if (substr(line, 0, 1) == '{') {
			try { res = json(line); } catch (e) { }
			break;
		}
	let base = rtrim(`${res?.api ?? ''}`, '/');
	if (r.code != 0 || !valid_base(base)) {
		log(`actualizer found no API address: ${substr(err || r.out, 0, 200)}`, 'warn');
		return null;
	}
	let hosts = filter(map(type(res.hosts) == 'array' ? res.hosts : [], h => rtrim(`${h}`, '/')), valid_base);
	if (sprintf('%J', hosts) != sprintf('%J', read_json(API_HOSTS_FILE)))
		write_json(API_HOSTS_FILE, hosts, 0o644);
	remember_base(base);
	return base;
}

// curl exit codes that mean "this host is unreachable from here".
const UNREACHABLE = { '6': true, '7': true, '28': true, '35': true, '52': true, '56': true };

// Runs `curl <args> <url>` against each host until one answers; for pinned
// hosts a failed lookup or connect is retried with the baked-in address.
// make_url(base) builds the URL. Returns { r, host }.
function curl_hosts(hosts, make_url, args) {
	let last;
	for (let h in hosts) {
		for (let pin in [ null, PINNED[h.host] ]) {
			let resolve = pin ? `--resolve ${q(h.host + ':443:' + pin)}` : '';
			let r = run(`curl ${args} ${resolve} ${q(make_url(h.base))}`);
			let ce = match(r.out, /curl: \((\d+)\)/)?.[1];
			last = { r, host: h.host, base: h.base, ce };
			if (!ce || !UNREACHABLE[ce])
				return last;
			if (!PINNED[h.host])
				break;
		}
	}
	return last;
}

// Every API call goes through here: X-Access-Key + X-HwID, the optional
// signing helper, short timeouts, and the error mapping above.
function api(method, path, opts) {
	opts ??= {};
	let c = conf();
	let key = trim(opts.key ?? c.access_key ?? '');
	if (key == '')
		return api_error('key_missing', 'No access key set', 0);

	ensure_dirs();
	let id = random_hex(6);
	let full = `${API_PREFIX}${path}`;
	let body = opts.body != null ? sprintf('%J', opts.body) : null;

	let signed = sign_request({ method, path: full, body, hwid: hwid(), request_id: id });
	if (signed.error) {
		log(signed.error, 'err');
		return brand_info().present ?
			api_error('sign_failed', `The signing helper failed: ${signed.error}`, 0) :
			api_error('brand_missing', 'Client release file missing: /etc/sota/brand.json', 0);
	}

	let hdr = [
		`X-Access-Key: ${key}`,
		`X-HwID: ${hwid()}`,
		'Accept: application/json',
		`User-Agent: luci-app-sota/${VERSION} (OpenWrt)`
	];
	for (let k, v in signed.headers)
		if (match(k, /^[A-Za-z0-9-]+$/) && index(`${v}`, '\n') < 0)
			push(hdr, `${k}: ${v}`);

	let hf = `${RUN}/req.${id}.h`, bf = `${RUN}/req.${id}.b`;
	let of = `${RUN}/req.${id}.o`, rf = `${RUN}/req.${id}.r`;
	let data_arg = '';
	if (signed.body_base64 != null || signed.body != null || body != null) {
		let payload = signed.body_base64 != null ? b64dec(signed.body_base64) : (signed.body ?? body);
		write_file(bf, payload);
		data_arg = `--data-binary @${q(bf)}`;
		if (signed.body == null && signed.body_base64 == null)
			push(hdr, 'Content-Type: application/json');
	}
	write_file(hf, join('\n', hdr) + '\n');

	let args = `-sS --connect-timeout 4 -m ${+(opts.timeout ?? 12)} -X ${method} -H @${q(hf)} ${data_arg} ` +
		`-D ${q(rf)} -o ${q(of)} -w '\\n%{http_code}'`;
	let hosts = api_hosts(c);
	let res = curl_hosts(hosts, (b) => b + full, args);
	// Nothing answered: ask the actualizer where the API went, then retry.
	let looking = false;
	if (res.ce && UNREACHABLE[res.ce] && c.api_base == '' && fs.access(ACTUALIZE, 'x')) {
		if (sync_actualize) {
			if (actualize(false))
				res = curl_hosts(api_hosts(c), (b) => b + full, args);
		}
		else if (time() - +trim(fs.readfile(ACTUALIZE_STAMP) ?? '0') >= 300) {
			system('/usr/libexec/sota/sota-ctl actualize >/dev/null 2>&1 </dev/null &');
			looking = true;
		}
	}
	let r = res.r;
	let raw = fs.readfile(of) ?? '';
	let rhead = fs.readfile(rf) ?? '';
	for (let f in [ hf, bf, of, rf ])
		fs.unlink(f);

	let status = +(match(r.out, /(\d{3})$/)?.[1] ?? 0);
	if (status > 0)
		remember_base(res.base);
	if (status == 0) {
		let ce = match(r.out, /curl: \((\d+)\)/)?.[1];
		if (looking)
			return api_error('network', 'No Sota address answered. Looking for a new one; try again in a minute', 0);
		return api_error('network', CURL_ERRORS[ce] ?? `Network error: ${substr(r.out, 0, 160)}`, 0);
	}

	if (is_sealed(rhead)) {
		if (!executable(OPEN))
			return api_error('device_not_enrolled', 'The API sent a sealed response and no opener is installed', status);
		let sealed = `${RUN}/resp.${id}`;
		write_file(sealed, raw);
		write_file(`${sealed}.h`, rhead);
		let o = run(`SOTA_REQUEST_ID=${q(id)} SOTA_STATUS=${status} SOTA_HEADERS_FILE=${q(sealed + '.h')} ${q(OPEN)} < ${q(sealed)}`);
		fs.unlink(sealed);
		fs.unlink(`${sealed}.h`);
		if (o.code != 0)
			return api_error('device_not_enrolled', `Could not open the sealed response (${o.code})`, status);
		raw = o.out;
	}

	let data = null;
	try { data = json(raw); }
	catch (e) { data = null; }

	// Envelope: {"response": {...}}, optionally with code/message.
	if (type(data) == 'object' && type(data.response) in [ 'object', 'array' ] &&
	    length(filter(keys(data), k => !(k in [ 'response', 'code', 'message', 'status' ]))) == 0)
		data = data.response;

	if (status < 200 || status >= 300)
		return classify(status, data, raw);
	if (data == null)
		return api_error('bad_response', 'The API answered with something that is not JSON', status);
	return { ok: true, status, data };
}

function pick(obj, names) {
	for (let n in names)
		if (obj[n] != null && obj[n] !== '')
			return obj[n];
	return null;
}

function normalize_profile(d) {
	if (type(d) != 'object') {
		log_shape('profile', d);
		return null;
	}
	let sub = type(d.subscription) == 'object' ? d.subscription : d;
	let exp_raw = pick(sub, [ 'expiration_at', 'expires_at', 'expire_at', 'expired_at', 'valid_until', 'paid_until' ]);
	let expires = iso_to_epoch(exp_raw);
	let limit = pick(sub, [ 'data_limit', 'traffic_limit' ]);
	let usage = pick(sub, [ 'data_usage', 'traffic_used', 'data_used' ]);

	if (expires == null && limit == null)
		log_shape('profile', d);

	let now = time();
	let p = {
		key_name: type(sub.name) == 'string' && sub.name != '' ? sub.name : null,
		expires,
		days_left: expires != null ? int((expires - now) / 86400) : null,
		data_limit: limit != null ? +limit : null,
		data_usage: usage != null ? +usage : null,
		manage_url: type(sub.profile_url) == 'string' && match(sub.profile_url, /^https:\/\//) ? sub.profile_url : null
	};
	p.expired = expires != null && expires <= now;
	p.over_limit = p.data_limit > 0 && p.data_usage >= p.data_limit;
	p.active = !p.expired && !p.over_limit;
	return p;
}

function profile(opts) {
	let r = api('GET', '/subscription/profile', { key: opts?.key });
	if (!r.ok)
		return r;
	let p = normalize_profile(r.data);
	return p ? { ok: true, profile: p } : api_error('bad_response', 'Unrecognised profile response', r.status);
}

// "🇳🇱" -> "NL". Regional indicators are U+1F1E6..U+1F1FF (F0 9F 87 A6..BF).
function emoji_cc(e) {
	e = `${e ?? ''}`;
	if (length(e) != 8 || ord(e, 0) != 0xF0 || ord(e, 4) != 0xF0)
		return null;
	let a = ord(e, 3) - 0xA6, b = ord(e, 7) - 0xA6;
	return (a >= 0 && a < 26 && b >= 0 && b < 26) ? chr(65 + a, 65 + b) : null;
}

function normalize_locations(d) {
	let list = d;
	if (type(list) == 'object')
		list = pick(list, [ 'locations', 'countries', 'items', 'data' ]);
	if (type(list) != 'array') {
		log_shape('location list', d);
		return null;
	}

	let out = [];
	for (let it in list) {
		if (type(it) != 'object')
			continue;
		let id = pick(it, [ 'id', 'gate_id', 'location_id' ]);
		if (id == null)
			continue;
		let code = `${pick(it, [ 'shortname', 'code', 'country_code', 'iso' ]) ?? ''}`;
		let name = `${pick(it, [ 'name', 'title', 'country' ]) ?? code}`;
		let gws = [];
		for (let g in (type(it.gateways) == 'array' ? it.gateways : []))
			if (type(g) == 'object' && g.address)
				push(gws, { name: `${g.name ?? ''}`, address: `${g.address}` });

		let cc = emoji_cc(it.emoji) ?? (length(code) == 2 ? uc(code) : null);
		let kind = 'country';
		if (match(lc(name), /мост|bridge/) || match(code, /^BR[A-Z]{4}/))
			kind = 'bridge';
		else if (!cc || cc == 'EU' && !length(gws))
			kind = 'special';

		push(out, {
			id: type(id) == 'int' ? id : `${id}`, name, code, cc, emoji: it.emoji ?? null,
			best: !!it.is_best, kind, hide_gateways: !!it.hide_gateways, gateways: gws
		});
	}
	if (!length(out) && length(list))
		log_shape('location list', d);
	return out;
}


function find_location(items, id) {
	for (let l in items ?? [])
		if (`${l.id}` == `${id}`)
			return l;
	return null;
}

// Which listed location do the handed-out servers belong to? The requested
// one is checked first, since locations can share gateways.
function match_servers(items, servers, requested) {
	let want = {};
	for (let s in servers)
		want[s] = true;
	let order = [ ...filter(items ?? [], l => `${l.id}` == `${requested}`), ...(items ?? []) ];
	for (let l in order)
		if (l.kind != 'special')
			for (let g in l.gateways)
				if (want[g.address])
					return { id: l.id, name: l.name, gateway: g.name };
	return null;
}

function rules_dir(c) {
	return (c ?? conf()).rules_storage == 'overlay' ? `${PERSIST}/rules` : `${WORK}/rules`;
}

function read_session() {
	return read_json(SESSION);
}

const LIST_NAMES = { ru: 'Russian services' };

// Sota's split lists: the rule sets the server config offers, grouped by the
// region in their URL (…/rule-sets/ru/geoip.srs -> list "ru").
function sota_lists(c, session) {
	let dir = rules_dir(c);
	let lists = {}, order = [], seen = {};
	for (let rs in session?.configuration?.route?.rule_set ?? []) {
		if (type(rs) != 'object' || type(rs.url) != 'string' || !match(rs.url, /^[a-z]+:\/\/[^ '"]+\.srs$/) ||
		    !(substr(rs.url, 0, 8) == 'https://' || (c.api_base != '' && substr(rs.url, 0, length(c.api_base) + 1) == `${c.api_base}/`)))
			continue;
		let m = match(rs.url, /\/rule-sets\/([A-Za-z0-9_-]+)\/([A-Za-z0-9_-]+)\.srs$/);
		let id = lc(m?.[1] ?? 'sota');
		let name = lc(m?.[2] ?? `${rs.tag ?? ''}`);
		let tag = `sota-${id}-${name}`;
		if (!match(name, /^[a-z0-9_-]+$/) || seen[tag])
			continue;
		seen[tag] = true;
		if (!lists[id]) {
			lists[id] = { id, name: LIST_NAMES[id] ?? `${uc(id)} services`, enabled: !(id in c.split_off), sets: [] };
			push(order, id);
		}
		let path = `${dir}/${tag}.srs`;
		let st = fs.stat(path);
		push(lists[id].sets, { tag, name, url: rs.url, path, kind: match(name, /ip/) ? 'ip' : 'domain',
		                       present: !!st, size: st?.size, mtime: st?.mtime });
	}
	return map(order, id => lists[id]);
}

function list_sets(lists, only_enabled) {
	let out = [];
	for (let l in lists)
		if (!only_enabled || l.enabled)
			push(out, ...l.sets);
	return out;
}

function lan_address() {
	let r = run('ubus call network.interface.lan status');
	try { return json(r.out)?.['ipv4-address']?.[0]?.address; }
	catch (e) { return null; }
}

function lan_device(c) {
	let st = null;
	try { st = json(run('ubus call network.interface.lan status').out); }
	catch (e) { }
	let address = lan_address();
	return adapt.lan_device({
		configured: c.lan_device, netifd: st?.l3_device ?? st?.device,
		devices: fs.lsdir('/sys/class/net') ?? [], address,
		ip_addr: address ? run('ip -4 addr show').out : ''
	});
}

// Full tunnel without auto_redirect: LAN TCP/UDP goes to a tproxy inbound
// instead of the much slower userspace tun stack, if nftables here has
// tproxy, socket and fib (checked with `nft -c`). Returns the rules file
// to install with the config, or a warning.
function tproxy_prepare(c, exclude) {
	let dev = lan_device(c);
	if (!dev)
		return { warning: c.lan_device != '' ?
			`lan_device '${c.lan_device}' is not a device name, LAN traffic stays on the tun stack` :
			'no LAN device found (set lan_device), LAN traffic stays on the tun stack' };
	let nft;
	try { nft = adapt.tproxy_nft({ port: +c.tproxy_port, lan: [ dev ], exclude }); }
	catch (e) { return { warning: `${e.message}, LAN traffic stays on the tun stack` }; }
	ensure_dirs();
	let next = `${TPROXY_NFT}.next`;
	write_file(next, nft);
	let chk = run(`nft -c -f ${q(next)}`);
	if (chk.code != 0) {
		fs.unlink(next);
		return { warning: `nftables can't do tproxy here, LAN traffic stays on the tun stack: ${chk.out}` };
	}
	return { next };
}

function clash_secret() {
	ensure_dirs();
	let path = `${RUN}/clash.secret`;
	let s = trim(fs.readfile(path) ?? '');
	if (s == '') {
		s = random_hex(16);
		write_file(path, s);
	}
	return s;
}

function is_ip_literal(s) {
	return !!match(`${s ?? ''}`, /^[0-9.]+$/) || !!match(`${s ?? ''}`, /^[0-9a-fA-F:]+:[0-9a-fA-F:]*$/);
}

// The /24 (IPv4) or /64 (IPv6) networks of every Sota gateway in the location
// list and every server in the current config. A node's VLESS and Hysteria2
// servers usually sit next to its listed gateway address.
function sota_networks(proxies) {
	let addrs = [];
	for (let l in read_json(LOCATIONS)?.items ?? [])
		for (let g in l.gateways)
			push(addrs, g.address);
	for (let p in proxies ?? [])
		push(addrs, p.server);
	let out = {};
	for (let a in addrs) {
		let m = match(`${a ?? ''}`, /^(\d+\.\d+\.\d+)\.\d+$/);
		if (m)
			out[`${m[1]}.0/24`] = true;
		else if ((m = match(lc(`${a ?? ''}`), /^([0-9a-f]+:[0-9a-f]+:[0-9a-f]+:[0-9a-f]+):[0-9a-f:]*$/)))
			out[`${m[1]}::/64`] = true;
	}
	return sort(keys(out));
}

// Builds the config from the saved session and settings, validates it with
// `sing-box check`, and installs it. A failing check leaves the previous
// config in place and returns the error text.
function gen() {
	let c = conf();
	let session = read_session();
	if (!session?.configuration)
		return api_error('not_connected', 'No location chosen yet', 0);

	let version = singbox_version();
	if (!version)
		return api_error('no_singbox', `${SINGBOX} is missing`, 0);

	let ex;
	try { ex = adapt.extract(session.configuration, version); }
	catch (e) { return api_error('adapt_failed', e.message, 0); }

	let warnings = [ ...ex.warnings ];
	let split_opts = null;
	if (c.split == '1') {
		split_opts = { mode: c.split_mode, domains: c.split_domain, sets: [] };
		for (let s in list_sets(sota_lists(c, session), true)) {
			if (s.present)
				push(split_opts.sets, { tag: s.tag, path: s.path, kind: s.kind });
			else
				push(warnings, `rule set ${s.tag} is not downloaded yet, skipped`);
		}
	}

	// Keep node addresses out of the tunnel: pings and the proxies' own
	// connections must leave through the WAN.
	let exclude = {};
	for (let p in ex.proxies)
		if (is_ip_literal(p.server))
			exclude[p.server] = true;
	for (let l in read_json(LOCATIONS)?.items ?? [])
		for (let g in l.gateways)
			if (is_ip_literal(g.address))
				exclude[g.address] = true;

	let bypass = c.bypass_sota == '1' ? sota_networks(ex.proxies) : [];

	let redirect = !fs.access(NO_REDIRECT);
	let tp = null;
	if (c.mode != 'proxy' && !redirect && c.lan_tproxy == '1') {
		let t = tproxy_prepare(c, keys(exclude));
		if (t.next)
			tp = t;
		else
			push(warnings, t.warning);
	}

	let listen = [ '127.0.0.1' ];
	if (c.listen_lan == '1') {
		let lan = lan_address();
		if (lan)
			push(listen, lan);
	}

	let b = adapt.build({
		proxies: ex.proxies, group: ex.group, version,
		mode: c.mode, mixed_port: +c.mixed_port, listen,
		tun: { mtu: +c.tun_mtu, stack: c.tun_stack, exclude: keys(exclude),
		       auto_redirect: redirect },
		tproxy: tp ? { port: +c.tproxy_port } : null,
		dns: { remote: c.dns_remote, direct: c.dns_direct },
		split: split_opts, bypass, selected: c.selected, log_level: c.log_level,
		protocol: c.protocol, fingerprint: c.fingerprint,
		clash: { port: +c.clash_port, secret: clash_secret() }
	});
	push(warnings, ...b.warnings);

	ensure_dirs();
	let next = `${CONF}.next`;
	write_file(next, sprintf('%.J', b.config));
	let chk = run(`${SINGBOX} check -c ${q(next)}`);
	if (chk.code != 0) {
		fs.unlink(next);
		if (tp)
			fs.unlink(tp.next);
		let msg = replace(chk.out, /\x1b\[[0-9;]*m/g, '');
		log(`generated config failed sing-box check: ${msg}`, 'err');
		return { ok: false, error: { code: 'check_failed', message: msg }, warnings };
	}
	fs.rename(next, CONF);
	if (tp)
		fs.rename(tp.next, TPROXY_NFT);
	else
		fs.unlink(TPROXY_NFT);
	for (let w in warnings)
		log(`config: ${w}`, 'notice');
	return { ok: true, warnings };
}

function box_pid() {
	let pid = +trim(fs.readfile(PIDFILE) ?? '0');
	if (pid <= 0)
		return null;
	let cmd = fs.readfile(`/proc/${pid}/cmdline`) ?? '';
	return index(cmd, 'sota-box') >= 0 ? pid : null;
}

function proc_uptime(pid) {
	let stat = fs.readfile(`/proc/${pid}/stat`);
	let up = +split(fs.readfile('/proc/uptime') ?? '0', ' ')[0];
	if (!stat)
		return null;
	let fields = split(substr(stat, index(stat, ')') + 2), ' ');
	let start = +fields[19] / 100;
	return int(up - start);
}

function service(action) {
	return system(`${INIT} ${action} >/dev/null 2>&1`);
}

// Installs the tproxy rules gen() chose, or removes them.
//   'up'      sota-run, before each sing-box start: install or remove
//   'refresh' iface hotplug: reinstall while sing-box runs (netifd drops
//             ip rules and lo routes when it restarts)
//   'down'    poststop
// Order matters: the nft table without the fwmark rule drops LAN traffic,
// so the rule goes in first and comes out last.
function tproxy(action) {
	let T = adapt.TPROXY;
	let sel = sprintf('fwmark 0x%x/0x%x table %d priority %d', T.mark, T.mark, T.route_table, T.priority);
	let want = action != 'down' && fs.access(TPROXY_NFT);
	if (action == 'refresh' && !(want && box_pid()))
		return { ok: true, active: false };

	if (want) {
		let r = run(`ip -4 route replace local default dev lo table ${T.route_table} && ` +
			`{ ip -4 rule list | grep -q '^${T.priority}:.*lookup ${T.route_table}' || ip -4 rule add ${sel}; } && ` +
			`nft -f ${q(TPROXY_NFT)}`);
		if (r.code == 0) {
			if (action == 'up')
				log(`LAN TCP/UDP goes to the tproxy inbound on port ${+conf().tproxy_port} (no auto_redirect here)`, 'notice');
			return { ok: true, active: true };
		}
		log(`could not set up tproxy, LAN traffic stays on the tun stack: ${r.out}`, 'err');
	}

	let had = system(`nft delete table ip ${T.table} 2>/dev/null`) == 0;
	for (let i = 0; i < 8 && system(`ip -4 rule del ${sel} 2>/dev/null`) == 0; i++)
		had = true;
	system(`ip -4 route del local default dev lo table ${T.route_table} 2>/dev/null`);
	if (had)
		log('tproxy rules removed');
	return want ? { ok: false, error: { code: 'tproxy_failed', message: 'could not set up tproxy' } } : { ok: true, active: false };
}

function locations(opts) {
	let cache = read_json(LOCATIONS);
	if (!opts?.refresh && cache?.items && time() - cache.fetched < LOCATIONS_TTL)
		return { ok: true, fetched: cache.fetched, items: cache.items, cached: true };

	let r = api('GET', '/connection/list');
	if (!r.ok) {
		if (cache?.items)
			return { ok: true, fetched: cache.fetched, items: cache.items, cached: true, stale: true, error: r.error };
		return r;
	}
	let items = normalize_locations(r.data);
	if (items == null)
		return api_error('bad_response', 'Unrecognised location list', r.status);
	ensure_dirs();
	let fetched = time();
	let before = join(',', sota_networks([]));
	write_json(LOCATIONS, { fetched, items }, 0o644);
	// New gateways change the bypass list; apply it to a running tunnel.
	if (conf().bypass_sota == '1' && box_pid() && join(',', sota_networks([])) != before && gen().ok)
		service('reload');
	return { ok: true, fetched, items };
}

function service_running(name) {
	let r = run(`ubus call service list '{"name":"${name}"}'`);
	try { return length(json(r.out)?.[name]?.instances ?? {}) > 0; }
	catch (e) { return false; }
}

function podkop_state() {
	let installed = !!fs.access('/etc/init.d/podkop');
	let st = {
		installed,
		enabled: installed && system('/etc/init.d/podkop enabled') == 0,
		active: installed && system('nft list table inet PodkopTable >/dev/null 2>&1') == 0,
		singbox_running: service_running('sing-box'),
		stopped_by_sota: !!fs.access(`${RUN}/podkop-stopped`)
	};
	st.conflict = st.enabled || st.active || st.singbox_running;
	return st;
}

// Talks to our sing-box over its local clash API.
function clash(method, path, body) {
	let c = conf();
	let secret = trim(fs.readfile(`${RUN}/clash.secret`) ?? '');
	let hf = `${RUN}/clash.h`;
	write_file(hf, `Authorization: Bearer ${secret}\n`);
	let data = body != null ? `-H 'Content-Type: application/json' --data-binary ${q(sprintf('%J', body))}` : '';
	let r = run(`curl -s --connect-timeout 1 -m ${method == 'GET' && index(path, '/delay') < 0 ? 2 : 6} -X ${method} -H @${q(hf)} ${data} ` +
		`-w '\\n%{http_code}' ${q(`http://127.0.0.1:${+c.clash_port}${path}`)}`);
	let nl = rindex(r.out, '\n');
	let code = +substr(r.out, nl + 1);
	if (code < 100)
		return null;
	let out = { status: code, data: null };
	try { out.data = json(substr(r.out, 0, nl > 0 ? nl : 0)); }
	catch (e) { }
	return out;
}

function last_delay(p) {
	let h = p?.history;
	return (type(h) == 'array' && length(h)) ? (h[length(h) - 1].delay || null) : null;
}

function status() {
	let c = conf();
	let pid = box_pid();
	let session = read_session();
	let items = read_json(LOCATIONS)?.items;
	let loc = find_location(items, c.gate_id);

	let st = {
		version: VERSION,
		singbox: singbox_version(),
		key_set: c.access_key != '',
		enabled: c.enabled == '1',
		running: !!pid,
		mode: c.mode,
		mixed_port: +c.mixed_port,
		lan: c.listen_lan == '1' ? lan_address() : null,
		gate_id: c.gate_id || null,
		location: loc ? { id: loc.id, name: loc.name, cc: loc.cc, emoji: loc.emoji, kind: loc.kind } : null,
		assigned: session?.assigned ?? null,
		uptime: pid ? proc_uptime(pid) : null,
		last_error: read_json(LAST_ERROR),
		podkop: podkop_state(),
		rules_job: read_json(RULES_JOB)
	};

	if (pid) {
		let px = clash('GET', '/proxies');
		let all = px?.data?.proxies ?? {};
		let group = all.auto, sel = all.proxy;
		st.selected = sel?.now ?? null;
		st.active = st.selected == 'auto' ? group?.now : st.selected;
		st.delay = last_delay(all[st.active]) ?? last_delay(group);
		st.outbounds = map(filter(sel?.all ?? [], t => t != 'auto'), t => ({
			tag: t, type: lc(all[t]?.type ?? ''), delay: last_delay(all[t])
		}));
	}
	return st;
}

function rules_job_running() {
	let job = read_json(RULES_JOB);
	return job?.running && job.pid && fs.access(`/proc/${job.pid}`) ? job : null;
}

function rules_update_bg(mode) {
	if (rules_job_running())
		return { ok: true, running: true };
	system(`/usr/libexec/sota/sota-ctl rules-update ${q(mode)} >/dev/null 2>&1 </dev/null &`);
	return { ok: true, started: true };
}

// Asks the API for a server config for the location and saves it as the
// session. Returns { ok, prev } where prev is the old session text.
function fetch_session(id) {
	let r = api('GET', `/connection/connect?gate_id=${id}`, { timeout: 20 });
	if (!r.ok)
		return r;

	let d = r.data;
	let cfg = d?.configuration ?? d?.server_config ?? (type(d?.outbounds) == 'array' ? d : null);
	if (type(cfg) == 'string') {
		try { cfg = json(cfg); }
		catch (e) { cfg = null; }
	}
	if (type(cfg) != 'object') {
		log_shape('connect', d);
		return api_error('bad_response', 'The connect response has no sing-box configuration', r.status);
	}
	if (d.platform && d.platform != 'singbox')
		log(`connect: unexpected platform '${d.platform}'`, 'warn');

	let servers = [];
	for (let ob in cfg.outbounds ?? [])
		if (ob?.server)
			push(servers, ob.server);

	ensure_dirs();
	let prev = fs.readfile(SESSION);
	write_json(SESSION, {
		gate_id: +id, fetched: time(), platform: d.platform ?? null,
		expiration_at: d.expiration_at ?? null,
		assigned: match_servers(read_json(LOCATIONS)?.items, servers, id),
		configuration: cfg
	});
	return { ok: true, prev };
}

function fail(err) {
	set_last_error(err);
	return { ok: false, error: err };
}

// Gets a server config for the location (reusing a recent one), generates,
// and (re)starts. On any failure the previous session and config stay.
function connect(gate_id, opts) {
	let c = conf();
	let id = `${gate_id ?? ''}` != '' ? `${gate_id}` : c.gate_id;
	if (!match(`${id ?? ''}`, /^\d+$/))
		return api_error('bad_request', 'Pick a location first', 0);

	if (c.mode != 'proxy' && c.stop_podkop != '1' && podkop_state().conflict)
		return fail({ code: 'podkop_conflict', message: 'podkop is running. Full tunnel mode needs it stopped' });

	let session = read_session();
	let reuse = !opts?.refresh && session?.configuration && `${session.gate_id}` == id &&
		time() - session.fetched < SESSION_REUSE;
	let prev_gate = c.gate_id, prev_session = null;

	if (!reuse) {
		let f = fetch_session(id);
		if (!f.ok)
			return fail(f.error);
		prev_session = f.prev;
	}

	uci_set({ gate_id: id });
	let g = gen();
	if (!g.ok) {
		if (prev_session != null)
			write_file(SESSION, prev_session);
		uci_set({ gate_id: prev_gate || null });
		return fail(g.error);
	}

	set_last_error(null);
	uci_set({ enabled: '1' });
	service('enable');
	service(box_pid() ? 'restart' : 'start');
	log(`connected to location ${id}`);
	if (length(filter(list_sets(sota_lists(conf(), read_session()), true), s => !s.present)))
		rules_update_bg('missing');
	return { ok: true, reused: !!reuse, warnings: g.warnings, assigned: read_session()?.assigned };
}

function disconnect() {
	uci_set({ enabled: '0' });
	service('stop');
	log('disconnected');
	return { ok: true };
}

// TCP connect time to each location's first gateways (port 443), in
// parallel. Locations without addresses are left out.
function ping(target) {
	let items = read_json(LOCATIONS)?.items ?? [];
	let jobs = [];
	for (let l in items) {
		if (target != 'all' && `${l.id}` != `${target}`)
			continue;
		let n = target == 'all' ? 1 : 3;
		for (let i = 0; i < length(l.gateways) && i < n; i++)
			if (match(l.gateways[i].address, /^[0-9A-Za-z.:-]+$/))
				push(jobs, { id: l.id, addr: l.gateways[i].address });
	}
	if (!length(jobs))
		return { ok: true, results: {} };

	let script = '';
	for (let i, j in jobs)
		script += `curl -s -o /dev/null --connect-timeout 2 -m 2 -w '${i} %{time_connect}\\n' ${q(`http://${j.addr}:443/`)} & `;
	let r = run(`(${script} wait)`);

	let best = {};
	for (let line in split(r.out, '\n')) {
		let m = match(line, /^(\d+) ([0-9.]+)$/);
		if (!m || +m[2] <= 0)
			continue;
		let j = jobs[+m[1]], ms = int(+m[2] * 1000 + 0.5);
		if (best[j.id] == null || ms < best[j.id])
			best[j.id] = ms;
	}
	let results = {};
	for (let j in jobs)
		results[j.id] = best[j.id] ?? -1;
	return { ok: true, results };
}

// Measures each node through sing-box now; the urltest group keeps the
// results, so status shows them too. -1 means the node did not answer.
function test_delay() {
	if (!box_pid())
		return api_error('not_running', 'Not connected', 0);
	let all = clash('GET', '/proxies')?.data?.proxies ?? {};
	let delays = {};
	for (let tag in all.auto?.all ?? []) {
		if (!match(tag, /^[A-Za-z0-9._-]+$/))
			continue;
		let r = clash('GET', `/proxies/${tag}/delay?url=https%3A%2F%2Fcp.cloudflare.com%2Fgenerate_204&timeout=3000`);
		delays[tag] = r?.status == 200 ? (r.data?.delay ?? -1) : -1;
	}
	return { ok: true, delays };
}

function select(tag) {
	if (!match(`${tag ?? ''}`, /^[A-Za-z0-9._-]+$/))
		return api_error('bad_request', 'Invalid outbound', 0);
	uci_set({ selected: tag });
	if (box_pid()) {
		let r = clash('PUT', '/proxies/proxy', { name: tag });
		if (!r || r.status >= 300)
			return api_error('select_failed', 'sing-box refused the selection', r?.status ?? 0);
	}
	return { ok: true };
}

function df_free_kb(dir) {
	let r = run(`df -k ${q(dir)} | tail -n 1`);
	let f = split(trim(r.out), /\s+/);
	return length(f) >= 4 ? +f[3] : null;
}

function rulesets() {
	let c = conf();
	return {
		ok: true,
		split: c.split == '1',
		mode: c.split_mode,
		domains: c.split_domain,
		lists: sota_lists(c, read_session()),
		storage: c.rules_storage,
		interval: +c.rules_interval,
		free_kb: df_free_kb(c.rules_storage == 'overlay' ? '/overlay' : '/tmp'),
		job: read_json(RULES_JOB)
	};
}

// Writes a rule set through a private temporary name; returns null or the error.
function put_rule_set(path, data) {
	let tmp = `${path}.${random_hex(4)}.tmp`;
	if (fs.writefile(tmp, data) != null && fs.rename(tmp, path))
		return null;
	let err = fs.error() ?? 'unknown error';
	fs.unlink(tmp);
	return err;
}

function srs_valid(path) {
	let f = fs.open(path, 'r');
	if (!f)
		return false;
	let head = f.read(3);
	f.close();
	return head == 'SRS';
}

// Downloads the enabled Sota lists (direct first, then through our own
// proxy). Runs in the background from the UI and hourly from the service.
//   mode: 'force' | 'stale' | 'missing'
function rules_update(mode) {
	// The UI, connect and the hourly instance can start updates at the same
	// moment; only one may write the rule sets.
	ensure_dirs();
	let lock = fs.open(`${RUN}/rules.lock`, 'w');
	if (!lock || !lock.lock('xn')) {
		lock?.close();
		return { ok: false, error: { code: 'busy', message: 'An update is already running' } };
	}

	let c = conf();
	let session = read_session();
	let pid = +split(fs.readfile('/proc/self/stat') ?? '0', ' ')[0];
	let job = { running: true, pid, started: time(), results: {} };
	write_json(RULES_JOB, job, 0o644);

	let dir = rules_dir(c);
	let dl = `/tmp/sota-rules.${pid}`;
	mkdir_p(dir, 0o755);
	fs.mkdir(dl, 0o700);
	let max_age = (+c.rules_interval || 24) * 3600;
	let present = () => join(',', map(filter(list_sets(sota_lists(c, session), true), s => s.present), s => s.tag));
	let before = present();
	let proxy = box_pid() ? `-x socks5h://127.0.0.1:${+c.mixed_port}` : null;

	for (let s in list_sets(sota_lists(c, session), true)) {
		if (s.present && (mode == 'missing' || (mode == 'stale' && time() - s.mtime < max_age)))
			continue;

		// Sota's own URLs go through the host circuit; sotacdn.com may be blocked.
		let tmp = `${dl}/${s.tag}.srs`;
		let args = `-sSfL --connect-timeout 5 -m 60 --max-filesize 20000000 -o ${q(tmp)}`;
		let host = url_host(s.url), rest = replace(s.url, /^[a-z]+:\/\/[^\/]+/, '');
		let hosts = host in API_HOSTS ? api_hosts(c) : [ { base: replace(s.url, rest, ''), host } ];
		let r = curl_hosts(hosts, (b) => b + rest, args).r;
		if (r.code != 0 && proxy)
			r = curl_hosts(hosts, (b) => b + rest, `${args} ${proxy}`).r;

		let res;
		if (r.code != 0)
			res = { ok: false, error: substr(replace(r.out, /^curl: /, ''), 0, 160) };
		else if (!srs_valid(tmp))
			res = { ok: false, error: 'not a sing-box binary rule set' };
		else {
			let size = fs.stat(tmp).size;
			let free = c.rules_storage == 'overlay' ? df_free_kb(dir) : null;
			if (free != null && free * 1024 < size + 524288)
				res = { ok: false, error: 'not enough space on the overlay' };
			else {
				let data = fs.readfile(tmp);
				let err = put_rule_set(s.path, data);
				if (err) {
					log(`rule set ${s.tag}: writing ${s.path} failed (${err}), retrying`, 'notice');
					mkdir_p(dir, 0o755);
					err = put_rule_set(s.path, data);
				}
				res = err ? { ok: false, error: `could not write ${s.path}: ${err}` } : { ok: true, size };
			}
		}
		fs.unlink(tmp);
		job.results[s.tag] = res;
		if (!res.ok)
			log(`rule set ${s.tag}: ${res.error}`, 'warn');
	}
	fs.rmdir(dl);

	let reloaded = false;
	if (present() != before && c.enabled == '1' && session) {
		let g = gen();
		if (g.ok) {
			service('reload');
			reloaded = true;
		}
	}

	job.running = false;
	job.finished = time();
	job.reloaded = reloaded;
	write_json(RULES_JOB, job, 0o644);
	lock.close();
	return { ok: true, job };
}

function logs(lines) {
	let n = +(lines ?? 200);
	n = (n > 0 && n <= 1000) ? n : 200;
	let r = run(`logread -e 'sota' | tail -n ${n}`);
	let out = replace(r.out, /\x1b\[[0-9;]*m/g, '');
	return { ok: true, lines: out != '' ? split(out, '\n') : [] };
}

const SETTINGS = [ 'mode', 'mixed_port', 'listen_lan', 'stop_podkop', 'log_level', 'dns_remote', 'dns_direct',
                   'tun_stack', 'tun_mtu', 'selected', 'gate_id', 'favorite', 'split', 'split_mode', 'split_off',
                   'split_domain', 'rules_storage', 'rules_interval', 'bypass_sota', 'protocol', 'fingerprint' ];

// Settings the UI may read. The access key never leaves the router.
function settings_get() {
	let c = conf();
	let out = {};
	for (let k in SETTINGS)
		out[k] = c[k];
	out.key_set = c.access_key != '';
	out.key_hint = mask(c.access_key);
	out.hwid_hint = mask(hwid());
	out.hwid_override = c.hwid != '';
	out.brand = brand_info();
	out.api = api_hosts(c)[0]?.base;
	out.api_pinned = c.api_base != '';
	out.lan = lan_address();
	return { ok: true, settings: out };
}

const DOMAIN_RE = /^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z0-9-]{2,63}$/;

function every(list, fn) {
	for (let x in list)
		if (!fn(x))
			return false;
	return true;
}

const SETTING_RULES = {
	mode: v => v in [ 'tun', 'proxy' ],
	mixed_port: v => match(v, /^\d+$/) && +v >= 1024 && +v <= 65535,
	listen_lan: v => v in [ '0', '1' ],
	stop_podkop: v => v in [ '0', '1' ],
	log_level: v => v in [ 'trace', 'debug', 'info', 'warn', 'error' ],
	dns_remote: v => adapt.parse_dns(v) != null,
	dns_direct: v => adapt.parse_dns(v) != null && match(adapt.parse_dns(v).server, /^[0-9a-fA-F.:]+$/),
	tun_stack: v => v in [ 'system', 'gvisor', 'mixed' ],
	tun_mtu: v => match(v, /^\d+$/) && +v >= 1280 && +v <= 9000,
	hwid: v => match(v, /^[A-Za-z0-9._:-]{8,128}$/),
	favorite: v => type(v) == 'array' && length(v) <= 100,
	split: v => v in [ '0', '1' ],
	split_mode: v => v in [ 'bypass', 'through' ],
	split_off: v => type(v) == 'array' && every(v, x => match(x, /^[a-z0-9_-]+$/)),
	split_domain: v => type(v) == 'array' && length(v) <= 500 && every(v, x => match(x, DOMAIN_RE)),
	rules_storage: v => v in [ 'tmpfs', 'overlay' ],
	bypass_sota: v => v in [ '0', '1' ],
	rules_interval: v => match(v, /^\d+$/) && +v >= 1 && +v <= 720,
	protocol: v => v in adapt.PROTOCOLS,
	fingerprint: v => v == '' || !!adapt.KNOWN_FINGERPRINTS[v]
};

// Keys that don't change the generated config.
const NO_REGEN = { favorite: true, stop_podkop: true, rules_interval: true };

function settings_set(values) {
	if (type(values) != 'object')
		return api_error('bad_request', 'Expected an object', 0);

	let set = {}, regen = false;
	for (let k, v in values) {
		let check = SETTING_RULES[k];
		if (!check)
			return api_error('bad_request', `Unknown setting ${k}`, 0);
		if (type(v) == 'array')
			v = uniq(filter(map(v, x => trim(`${x}`)), x => x != '' && length(x) <= 253));
		else
			v = trim(`${v ?? ''}`);
		if (k == 'split_domain')
			v = uniq(map(v, d => replace(lc(d), /^\*?\.|\.$/g, '')));
		if (!check(v))
			return api_error('bad_request', `Invalid value for ${k}`, 0);
		set[k] = v;
		if (!NO_REGEN[k])
			regen = true;
	}

	let c = conf();
	let mode = set.mode ?? c.mode;
	let stop = set.stop_podkop ?? c.stop_podkop;
	if (mode == 'tun' && c.mode != 'tun' && stop != '1' && podkop_state().conflict)
		return api_error('podkop_conflict', 'podkop is running. Stop or disable it before switching to full tunnel', 0);

	let prev = {};
	for (let k in keys(set))
		prev[k] = c[k];
	uci_set(set);

	let res = { ok: true };
	if (regen && read_session() && conf().enabled == '1') {
		let g = gen();
		if (!g.ok) {
			uci_set(prev);
			return g;
		}
		res.warnings = g.warnings;
		service('restart');
		res.restarted = true;
	}
	if (set.split_off != null || set.rules_storage != null || set.split == '1')
		rules_update_bg('missing');
	return res;
}

// "sota://<key>?api=https://<addr>" pins the API address (no discovery).
function parse_key(input) {
	let s = trim(`${input ?? ''}`);
	let m = match(s, /^sota:\/\/([^?#]+)(\?(.*))?$/);
	if (!m)
		return { key: s };
	let out = { key: m[1] };
	for (let kv in split(m[3] ?? '', '&')) {
		let p = split(kv, '=', 2);
		if (p[0] == 'api' && p[1]) {
			let v = replace(p[1], /%([0-9A-Fa-f]{2})/g, (_, h) => chr(hex(h)));
			if (valid_base(v))
				out.api = rtrim(v, '/');
		}
	}
	return out;
}

function set_key(input, force) {
	let parsed = parse_key(input);
	let key = parsed.key;
	if (parsed.api)
		uci_set({ api_base: parsed.api });
	if (!match(key, /^[\x21-\x7e]{8,255}$/))
		return api_error('bad_request', 'That does not look like an access key', 0);
	let p = profile({ key });
	let acceptable = p.ok || p.error?.code in [ 'subscription_expired', 'device_not_enrolled', 'brand_missing', 'client_outdated' ] ||
		(force && p.error?.code == 'network');
	if (!acceptable)
		return p;
	uci_set({ access_key: key });
	log(parsed.api ? `access key saved, API pinned to ${parsed.api}` : 'access key saved');
	return p.ok ? p : { ok: true, saved: true, warning: p.error };
}

// Stores the user's brand.json (from scripts/extract-brand.py).
function brand_set(content) {
	let b;
	try { b = json(`${content ?? ''}`); }
	catch (e) { return api_error('bad_request', 'That file is not JSON', 0); }
	if (type(b) != 'object' || type(b.autograph) != 'string' || b.autograph == '' ||
	    type(b.response_key) != 'string' || !match(b.response_key, /^[A-Za-z0-9+\/=_-]{40,64}$/))
		return api_error('bad_request', 'brand.json needs autograph and response_key from extract-brand.py', 0);
	ensure_dirs();
	if (!write_file(BRAND, sprintf('%J', b), 0o600))
		return api_error('write_failed', `Could not write ${BRAND}`, 0);
	log(`client release file installed (${b.release_id ?? 'unknown release'})`);
	return { ok: true, brand: brand_info() };
}

function forget_key() {
	disconnect();
	uci_set({ access_key: null, gate_id: null });
	fs.unlink(SESSION);
	fs.unlink(LOCATIONS);
	fs.unlink(CONF);
	set_last_error(null);
	log('access key removed');
	return { ok: true };
}

function podkop_disable() {
	if (!fs.access('/etc/init.d/podkop'))
		return api_error('not_found', 'podkop is not installed', 0);
	system('/etc/init.d/podkop stop >/dev/null 2>&1');
	system('/etc/init.d/podkop disable >/dev/null 2>&1');
	log('podkop stopped and disabled from the Sota page', 'notice');
	return { ok: true, podkop: podkop_state() };
}

// sota-run gives up after repeated fast crashes: record why, stop for good.
function giveup(reason) {
	let e = { code: 'crash_loop', message: `sing-box keeps exiting: ${substr(`${reason ?? ''}`, 0, 300)}` };
	set_last_error(e);
	uci_set({ enabled: '0' });
	log(e.message, 'err');
	system(`(sleep 1; ${INIT} stop) >/dev/null 2>&1 </dev/null &`);
	return { ok: true };
}

// Called by the init script before sing-box starts.
function prestart() {
	ensure_dirs();
	let c = conf();
	if (!read_session()) {
		if (!match(c.gate_id, /^\d+$/))
			return fail({ code: 'not_connected', message: 'No location chosen yet' });
		let r = fetch_session(c.gate_id);
		if (!r.ok)
			return fail(r.error);
	}
	let g = gen();
	if (!g.ok && !fs.access(CONF))
		return g;

	if (c.mode != 'proxy') {
		let pk = podkop_state();
		if (pk.conflict) {
			if (c.stop_podkop != '1') {
				let e = { code: 'podkop_conflict', message: 'podkop is running; full tunnel refused' };
				set_last_error(e);
				return { ok: false, error: e };
			}
			if (pk.installed && (pk.active || pk.enabled))
				system('/etc/init.d/podkop stop >/dev/null 2>&1');
			if (service_running('sing-box'))
				system('/etc/init.d/sing-box stop >/dev/null 2>&1');
			write_file(`${RUN}/podkop-stopped`, `${time()}`);
			log('stopped podkop while Sota owns routing', 'notice');
		}
	}
	return { ok: true, warnings: g.warnings };
}

// Removes the redirect routes an earlier sing-box left in the main table
// (adapt.redirect_leftovers); sota-run calls it before each start.
function redirect_cleanup() {
	let n = 0;
	for (let fam in [ 4, 6 ]) {
		let r = run(`ip -${fam} route show table all`);
		if (r.code != 0)
			continue;
		for (let rt in adapt.redirect_leftovers(r.out))
			if (system(`ip -${fam} route del local ${rt.dst} dev ${q(rt.dev)} table main 2>/dev/null`) == 0)
				n++;
	}
	if (n)
		log(`removed ${n} auto_redirect route(s) an earlier sing-box left in the main table`, 'notice');
	return { ok: true, removed: n };
}

function poststop() {
	tproxy('down');
	redirect_cleanup();
	if (fs.access(`${RUN}/podkop-stopped`)) {
		fs.unlink(`${RUN}/podkop-stopped`);
		if (system('/etc/init.d/podkop enabled') == 0) {
			system('/etc/init.d/podkop start >/dev/null 2>&1');
			log('restarted podkop', 'notice');
		}
	}
	return { ok: true };
}

return {
	VERSION, CONF, WORK, BOX, conf, api, profile, locations, connect, disconnect, gen, status, ping,
	test_delay, select, rulesets, rules_update, rules_update_bg, logs, settings_get, settings_set,
	set_key, forget_key, brand_set, podkop_disable, prestart, poststop, giveup, actualize, set_sync, tproxy,
	redirect_cleanup,
	normalize_profile, normalize_locations, classify, iso_to_epoch, emoji_cc, sota_lists
};
