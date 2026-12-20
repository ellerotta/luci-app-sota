'use strict';
'require view';
'require rpc';
'require ui';

// SPDX-License-Identifier: MIT
// Sota Connect for LuCI: status, subscription, locations, split tunnelling,
// logs and settings in one page. Scoped styles, no external assets.

const callStatus = rpc.declare({ object: 'sota', method: 'status' });
const callProfile = rpc.declare({ object: 'sota', method: 'profile' });
const callLocations = rpc.declare({ object: 'sota', method: 'locations', params: [ 'refresh' ] });
const callConnect = rpc.declare({ object: 'sota', method: 'connect', params: [ 'gate_id', 'refresh' ] });
const callDisconnect = rpc.declare({ object: 'sota', method: 'disconnect' });
const callPing = rpc.declare({ object: 'sota', method: 'ping', params: [ 'target' ] });
const callTestDelay = rpc.declare({ object: 'sota', method: 'test_delay' });
const callSelect = rpc.declare({ object: 'sota', method: 'select', params: [ 'outbound' ] });
const callRulesets = rpc.declare({ object: 'sota', method: 'rulesets' });
const callRulesetsUpdate = rpc.declare({ object: 'sota', method: 'rulesets_update', params: [ 'force' ] });
const callLogs = rpc.declare({ object: 'sota', method: 'logs', params: [ 'lines' ] });
const callSettingsGet = rpc.declare({ object: 'sota', method: 'settings_get' });
const callSettingsSet = rpc.declare({ object: 'sota', method: 'settings_set', params: [ 'values' ] });
const callSetKey = rpc.declare({ object: 'sota', method: 'set_key', params: [ 'key', 'force' ] });
const callForgetKey = rpc.declare({ object: 'sota', method: 'forget_key' });
const callBrandSet = rpc.declare({ object: 'sota', method: 'brand_set', params: [ 'content' ] });
const callPodkopDisable = rpc.declare({ object: 'sota', method: 'podkop_disable' });

const POLL_MS = 2000;

const ICONS = {
	power: '<path d="M12 3v9"/><path d="M18.4 6.6a9 9 0 1 1-12.8 0"/>',
	search: '<circle cx="11" cy="11" r="7"/><path d="m20 20-3.5-3.5"/>',
	star: '<path d="m12 3 2.7 5.6 6.1.9-4.4 4.3 1 6.1L12 17l-5.4 2.9 1-6.1L3.2 9.5l6.1-.9z"/>',
	refresh: '<path d="M20 11a8 8 0 0 0-14.3-4.9L4 8"/><path d="M4 3v5h5"/><path d="M4 13a8 8 0 0 0 14.3 4.9L20 16"/><path d="M20 21v-5h-5"/>',
	eye: '<path d="M2 12s3.6-7 10-7 10 7 10 7-3.6 7-10 7S2 12 2 12z"/><circle cx="12" cy="12" r="3"/>',
	eyeOff: '<path d="M3 3l18 18"/><path d="M10.6 5.1A10 10 0 0 1 12 5c6.4 0 10 7 10 7a17 17 0 0 1-3.2 4.2"/><path d="M6.6 6.6A17 17 0 0 0 2 12s3.6 7 10 7a9.8 9.8 0 0 0 5.4-1.6"/><path d="M9.9 9.9a3 3 0 0 0 4.2 4.2"/>',
	x: '<path d="M18 6 6 18"/><path d="m6 6 12 12"/>',
	bolt: '<path d="M13 2 4 14h7l-1 8 9-12h-7z"/>',
	bridge: '<path d="M3 17h18"/><path d="M5 17V9"/><path d="M19 17V9"/><path d="M5 9c3 3 11 3 14 0"/><path d="M12 12v5"/>',
	globe: '<circle cx="12" cy="12" r="9"/><path d="M3 12h18"/><path d="M12 3a14 14 0 0 1 0 18a14 14 0 0 1 0-18"/>',
	ext: '<path d="M14 4h6v6"/><path d="M20 4 11 13"/><path d="M19 14v5a1 1 0 0 1-1 1H5a1 1 0 0 1-1-1V6a1 1 0 0 1 1-1h5"/>',
	copy: '<rect x="8" y="8" width="12" height="12" rx="2"/><path d="M16 8V5a1 1 0 0 0-1-1H5a1 1 0 0 0-1 1v10a1 1 0 0 0 1 1h3"/>',
	down: '<path d="M12 5v14"/><path d="m6 13 6 6 6-6"/>',
	up: '<path d="M12 19V5"/><path d="m6 11 6-6 6 6"/>',
	plus: '<path d="M12 5v14"/><path d="M5 12h14"/>',
	alert: '<path d="M12 9v4"/><path d="M12 17h.01"/><path d="M10.3 3.9 1.8 18a2 2 0 0 0 1.7 3h17a2 2 0 0 0 1.7-3L13.7 3.9a2 2 0 0 0-3.4 0z"/>'
};

function icon(name, cls) {
	const span = E('span', { 'class': 'sota-ic' + (cls ? ' ' + cls : ''), 'aria-hidden': 'true' });
	span.innerHTML = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" ' +
		'stroke-linecap="round" stroke-linejoin="round">' + ICONS[name] + '</svg>';
	return span;
}

const ERRORS = {
	key_missing: _('No access key set'),
	key_invalid: _('The access key was rejected. Check it in the Sota app'),
	headers_missing: _('The API rejected the request as incomplete'),
	device_not_enrolled: _('Device identity not set up'),
	brand_missing: _('Client release file missing'),
	client_outdated: _('Client release outdated: re-extract from the latest Linux client'),
	sign_failed: _('The request signing helper failed. Details are in Logs'),
	device_limit: _('Device limit reached for this account. Remove a device in the Sota app'),
	clock_skew: _('The router clock is off. Check System → Time synchronisation'),
	subscription_expired: _('The subscription is not active'),
	rate_limited: _('Too many requests. Try again in a minute'),
	network: _('Could not reach the Sota API'),
	server: _('The Sota API had an error. Try again later'),
	check_failed: _('sing-box rejected the generated config. The previous config is still in place'),
	podkop_conflict: _('podkop is running. Full tunnel needs Sota to own routing'),
	not_connected: _('Pick a location first'),
	bad_response: _('The Sota API answered in an unexpected format. Details are in Logs')
};

const ERROR_HINTS = {
	brand_missing: _('Signed requests need /etc/sota/brand.json. Add it in Settings → Client release file.'),
	client_outdated: _('Run scripts/extract-brand.py on the newest Sota Connect Linux client and upload the new brand.json in Settings.'),
	device_not_enrolled: _('Sota\'s API wants a signed device identity that this router does not have yet. ' +
		'See "Request signing hook" in the README.'),
	clock_skew: _('Signed requests are time-stamped; a few minutes of drift is enough to fail.')
};

function errorText(err) {
	if (!err)
		return '';
	return ERRORS[err.code] || err.message || _('Something went wrong');
}

function fmtBytes(n) {
	if (n == null || isNaN(n))
		return '—';
	const u = [ 'B', 'KB', 'MB', 'GB', 'TB' ];
	let i = 0;
	while (n >= 1024 && i < u.length - 1) {
		n /= 1024;
		i++;
	}
	return (i == 0 ? n.toFixed(0) : n < 10 ? n.toFixed(2) : n < 100 ? n.toFixed(1) : n.toFixed(0)) + ' ' + u[i];
}

function fmtDuration(s) {
	if (s == null || s < 0)
		return '—';
	const h = Math.floor(s / 3600), m = Math.floor(s % 3600 / 60), sec = Math.floor(s % 60);
	const pad = (x) => String(x).padStart(2, '0');
	return h > 0 ? h + ':' + pad(m) + ':' + pad(sec) : pad(m) + ':' + pad(sec);
}

function fmtDate(epoch) {
	if (!epoch)
		return '—';
	return new Date(epoch * 1000).toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' });
}

function fmtAgo(epoch) {
	if (!epoch)
		return _('never');
	const s = Math.max(0, Date.now() / 1000 - epoch);
	if (s < 90)
		return _('just now');
	if (s < 5400)
		return _('%d min ago').format(Math.round(s / 60));
	if (s < 129600)
		return _('%d h ago').format(Math.round(s / 3600));
	return _('%d days ago').format(Math.round(s / 86400));
}

function latencyClass(ms) {
	if (ms == null)
		return 'unk';
	if (ms < 0)
		return 'down';
	return ms < 80 ? 'good' : ms < 200 ? 'ok' : 'slow';
}

let flagSupport = null;

// Windows has no flag glyphs; draw one and look for colour.
function flagsRender() {
	if (flagSupport != null)
		return flagSupport;
	try {
		const c = document.createElement('canvas');
		c.width = c.height = 16;
		const ctx = c.getContext('2d');
		ctx.font = '14px "Apple Color Emoji","Segoe UI Emoji","Noto Color Emoji","Twemoji Mozilla",sans-serif';
		ctx.textBaseline = 'top';
		ctx.fillText('\ud83c\uddf3\ud83c\uddf1', 0, 0);
		const d = ctx.getImageData(0, 0, 16, 16).data;
		flagSupport = false;
		for (let i = 0; i < d.length; i += 4)
			if (d[i + 3] > 0 && (Math.abs(d[i] - d[i + 1]) > 30 || Math.abs(d[i + 1] - d[i + 2]) > 30)) {
				flagSupport = true;
				break;
			}
	}
	catch (e) {
		flagSupport = false;
	}
	return flagSupport;
}

function flagEmoji(cc) {
	if (!/^[A-Z]{2}$/.test(cc || ''))
		return null;
	return String.fromCodePoint(0x1f1e6 + cc.charCodeAt(0) - 65, 0x1f1e6 + cc.charCodeAt(1) - 65);
}

function flag(loc, big) {
	const cls = 'sota-flag' + (big ? ' big' : '');
	if (!loc)
		return E('span', { 'class': cls + ' blank' }, icon('globe'));
	if (loc.kind == 'special')
		return E('span', { 'class': cls + ' glyph' }, icon('bolt'));
	if (loc.kind == 'bridge')
		return E('span', { 'class': cls + ' glyph' }, icon('bridge'));
	const em = flagEmoji(loc.cc == 'UK' ? 'GB' : loc.cc);
	if (em && flagsRender())
		return E('span', { 'class': cls + ' emoji', 'aria-hidden': 'true' }, em);
	return E('span', { 'class': cls + ' code', 'aria-hidden': 'true' }, (loc.cc || loc.code || '??').slice(0, 2));
}

const CSS = `
.sota{--s-line:color-mix(in srgb,currentColor 10%,transparent);--s-line-2:color-mix(in srgb,currentColor 18%,transparent);
--s-surf:color-mix(in srgb,currentColor 3%,transparent);--s-surf-2:color-mix(in srgb,currentColor 7%,transparent);
--s-muted:color-mix(in srgb,currentColor 64%,transparent);--s-faint:color-mix(in srgb,currentColor 46%,transparent);
--s-acc:#1f6fd1;--s-acc-ink:#fff;--s-brand:#e2bd2c;--s-brand-ink:#2b2400;--s-brand-soft:color-mix(in srgb,#e2bd2c 30%,transparent);
--s-good:#16a34a;--s-ok:#a16207;--s-bad:#dc2626;--s-ease:cubic-bezier(.22,1,.36,1);
max-width:1180px;margin:0 auto 24px;font-variant-numeric:tabular-nums;line-height:1.45}
.sota.dark{--s-brand:#d6b23a;--s-good:#4cc38a;--s-ok:#e0b43c;--s-bad:#e5484d}
.sota *{box-sizing:border-box}
.sota button{font:inherit;color:inherit}
.sota .sota-ic{display:inline-flex;width:18px;height:18px;flex:none}
.sota .sota-ic svg{width:100%;height:100%}
.sota .sota-card{border:1px solid var(--s-line);border-radius:16px;background:var(--s-surf);padding:24px}
.sota .sota-muted{color:var(--s-muted)}
.sota .sota-faint{color:var(--s-faint)}
.sota .sota-row{display:flex;align-items:center;gap:12px}
.sota .sota-grow{flex:1;min-width:0}
.sota .sota-btn{box-sizing:border-box;margin:0;font-size:inherit;line-height:1;text-decoration:none;display:inline-flex;align-items:center;justify-content:center;gap:8px;
height:36px;padding:0 16px;border-radius:10px;border:1px solid var(--s-line-2);background:transparent;color:inherit;cursor:pointer;white-space:nowrap;
transition:background-color .15s var(--s-ease),border-color .15s var(--s-ease),opacity .15s}
.sota .sota-btn:hover{background:var(--s-surf-2)}
.sota .sota-btn:active{transform:scale(.98)}
.sota .sota-btn:disabled{opacity:.5;cursor:default}
.sota .sota-btn.primary{background:var(--s-acc);border-color:var(--s-acc);color:var(--s-acc-ink);font-weight:500}
.sota .sota-btn.primary:hover{background:color-mix(in srgb,var(--s-acc) 88%,#000)}
.sota .sota-btn.danger{color:var(--s-bad);border-color:color-mix(in srgb,var(--s-bad) 40%,transparent)}
.sota .sota-btn.small{height:32px;padding:0 12px;border-radius:8px;font-size:92%}
.sota .sota-btn.icon{width:36px;padding:0}
.sota :focus-visible{outline:2px solid var(--s-acc);outline-offset:2px}
.sota .sota-input{box-sizing:border-box;margin:0;height:36px!important;min-height:0!important;line-height:normal!important;padding:0 12px;border-radius:10px;border:1px solid var(--s-line-2);background:transparent;color:inherit;font:inherit;min-width:0;width:100%;box-shadow:none}
.sota .sota-input:focus{border-color:var(--s-acc);outline:none}
.sota select.sota-input{padding-right:28px}
.sota .sota-h{font-size:110%;font-weight:500;line-height:1.3;margin:0 0 4px;padding:0;border:0}

.sota .sota-hero{display:grid;grid-template-columns:120px 1fr;gap:32px;align-items:start}
.sota .sota-orb{width:120px;height:120px;border-radius:50%;border:0;padding:0;cursor:pointer;display:grid;place-items:center;
background:var(--s-surf-2);color:var(--s-muted);box-shadow:inset 0 0 0 1px var(--s-line);
transition:background-color .3s var(--s-ease),color .3s var(--s-ease),box-shadow .3s var(--s-ease),transform .12s var(--s-ease)}
.sota .sota-orb:hover{box-shadow:inset 0 0 0 1px var(--s-line-2)}
.sota .sota-orb:active{transform:scale(.97)}
.sota .sota-orb .sota-ic{width:40px;height:40px}
.sota .sota-hero.connecting .sota-orb{background:var(--s-brand-soft);color:var(--s-brand-ink);box-shadow:none}
.sota.dark .sota-hero.connecting .sota-orb{color:inherit}
.sota .sota-hero.on .sota-orb{background:var(--s-brand);color:var(--s-brand-ink);box-shadow:none}
.sota .sota-hero.error .sota-orb{box-shadow:inset 0 0 0 1px color-mix(in srgb,var(--s-bad) 50%,transparent)}
.sota .sota-state{display:flex;align-items:center;gap:8px;font-size:92%;color:var(--s-muted)}
.sota .sota-dot{width:8px;height:8px;border-radius:50%;background:var(--s-faint);flex:none}
.sota .sota-hero.on .sota-dot{background:var(--s-good)}
.sota .sota-hero.connecting .sota-dot{background:var(--s-brand);animation:sota-blink 1.2s var(--s-ease) infinite}
.sota .sota-hero.error .sota-dot{background:var(--s-bad)}
@keyframes sota-blink{50%{opacity:.35}}
@media (prefers-reduced-motion:reduce){.sota .sota-hero.connecting .sota-dot{animation:none}.sota *{transition-duration:.01s!important}}
.sota .sota-loc{display:flex;align-items:center;gap:12px;margin:8px 0}
.sota .sota-loc-name{font-size:150%;font-weight:500;line-height:1.2;overflow-wrap:anywhere}
.sota .sota-meta{display:flex;flex-wrap:wrap;align-items:baseline;color:var(--s-muted);font-size:92%}
.sota .sota-meta>span{white-space:nowrap}
.sota .sota-meta>span+span::before{content:"·";padding:0 8px;color:var(--s-faint)}
.sota .sota-meta b{font-weight:500;color:var(--s-text,inherit)}
.sota .sota-plan{display:flex;flex-wrap:wrap;align-items:flex-start;gap:16px 32px;margin-top:20px;padding-top:20px;border-top:1px solid var(--s-line)}
.sota .sota-plan .item{display:flex;flex-direction:column;gap:4px;min-width:0}
.sota .sota-plan .k{font-size:85%;color:var(--s-muted)}
.sota .sota-plan .v{font-weight:500}
.sota .sota-plan .v.warn{color:var(--s-ok)}
.sota .sota-plan .v.bad{color:var(--s-bad)}
.sota .sota-plan .push{margin-left:auto;align-self:center}
.sota .sota-bar{width:160px;height:4px;border-radius:2px;background:var(--s-surf-2);overflow:hidden}
.sota .sota-bar i{display:block;height:100%;background:currentColor;opacity:.55;border-radius:2px;transition:width .4s var(--s-ease)}
.sota .sota-bar.bad i{background:var(--s-bad);opacity:1}
.sota .sota-notice{display:flex;gap:12px;align-items:flex-start;margin-top:16px;padding:12px 16px;border-radius:10px;
background:color-mix(in srgb,var(--s-bad) 7%,transparent);border:1px solid color-mix(in srgb,var(--s-bad) 24%,transparent)}
.sota .sota-notice.warn{background:color-mix(in srgb,var(--s-ok) 8%,transparent);border-color:color-mix(in srgb,var(--s-ok) 26%,transparent)}
.sota .sota-notice .sota-ic{margin-top:2px;color:var(--s-bad)}
.sota .sota-notice.warn .sota-ic{color:var(--s-ok)}
.sota .sota-notice pre{white-space:pre-wrap;font-size:85%;margin:8px 0 0;max-height:160px;overflow:auto}
.sota .sota-notice .acts{display:flex;flex-wrap:wrap;gap:8px;margin-top:12px}

.sota .sota-tabs{display:flex;gap:4px;margin:32px 0 16px;border-bottom:1px solid var(--s-line);overflow-x:auto}
.sota .sota-tab{border:0;background:transparent;padding:8px 12px 12px;cursor:pointer;color:var(--s-muted);border-bottom:2px solid transparent;margin:0 0 -1px;white-space:nowrap;border-radius:0;transition:color .15s var(--s-ease),border-color .15s var(--s-ease)}
.sota .sota-tab:hover{color:inherit}
.sota .sota-tab[aria-selected="true"]{color:inherit;border-bottom-color:currentColor;font-weight:500}
.sota .sota-panel[hidden]{display:none}

.sota .sota-toolbar{display:flex;gap:8px;align-items:center;margin-bottom:16px;flex-wrap:wrap}
.sota .sota-search{position:relative;flex:1;min-width:180px;max-width:360px}
.sota .sota-search .sota-ic{position:absolute;left:12px;top:9px;color:var(--s-faint);pointer-events:none}
.sota .sota-search input{padding-left:36px}
.sota .sota-section{font-size:92%;color:var(--s-muted);margin:24px 0 8px}
.sota .sota-section:first-child{margin-top:0}
.sota .sota-grid{display:grid;grid-template-columns:repeat(4,minmax(0,1fr));gap:8px}
.sota .sota-lc{position:relative;min-width:0}
.sota .sota-locard{position:relative;width:100%;display:flex;align-items:center;gap:12px;margin:0;padding:12px 44px 12px 12px;min-height:64px;text-align:left;
border:1px solid var(--s-line);border-radius:12px;background:var(--s-surf);cursor:pointer;transition:background-color .15s var(--s-ease),border-color .15s var(--s-ease)}
.sota .sota-locard:hover{background:var(--s-surf-2);border-color:var(--s-line-2)}
.sota .sota-locard.current{border-color:color-mix(in srgb,currentColor 40%,transparent);background:var(--s-surf-2)}
.sota .sota-locard.pending{border-style:dashed;border-color:var(--s-line-2)}
.sota .sota-locard .nm{font-weight:500;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.sota .sota-locard .sm{font-size:85%;color:var(--s-muted);display:flex;gap:8px;align-items:center;margin-top:2px;white-space:nowrap;overflow:hidden}
.sota .sota-fav{position:absolute;top:8px;right:8px;width:28px;height:28px;margin:0;padding:0;border:0;border-radius:8px;background:transparent;cursor:pointer;
display:grid;place-items:center;color:var(--s-faint);transition:color .15s var(--s-ease),background-color .15s var(--s-ease)}
.sota .sota-fav:hover{background:var(--s-surf-2);color:inherit}
.sota .sota-fav .sota-ic{width:16px;height:16px}
.sota .sota-fav.on{color:inherit}
.sota .sota-fav.on svg{fill:currentColor}
.sota .sota-lat{display:inline-flex;align-items:center;gap:4px;font-family:ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;font-size:92%}
.sota .sota-lat::before{content:"";width:6px;height:6px;border-radius:50%;background:var(--s-faint)}
.sota .sota-lat.good::before{background:var(--s-good)}
.sota .sota-lat.ok::before{background:var(--s-ok)}
.sota .sota-lat.slow::before,.sota .sota-lat.down::before{background:var(--s-bad)}
.sota .sota-cur{display:inline-flex;align-items:center;gap:4px}
.sota .sota-flag{width:36px;height:36px;border-radius:8px;display:grid;place-items:center;flex:none;background:var(--s-surf-2);overflow:hidden}
.sota .sota-flag.emoji{font-size:26px;line-height:1;background:transparent;font-family:"Apple Color Emoji","Segoe UI Emoji","Noto Color Emoji","Twemoji Mozilla",sans-serif}
.sota .sota-flag.code{font-size:80%;font-weight:500;color:var(--s-muted)}
.sota .sota-flag.glyph{color:var(--s-muted)}
.sota .sota-flag.big{width:44px;height:44px;border-radius:10px}
.sota .sota-flag.big.emoji{font-size:34px}
.sota .sota-empty{padding:32px 16px;text-align:center;color:var(--s-muted)}
.sota .sota-empty .sota-ic{width:24px;height:24px;margin-bottom:8px}

.sota .sota-stack{display:grid;gap:12px}
.sota .sota-set{display:flex;align-items:center;gap:16px;padding:16px 0;border-top:1px solid var(--s-line)}
.sota .sota-set:first-of-type{border-top:0}
.sota .sota-set .t{font-weight:500}
.sota .sota-set .d{font-size:92%;color:var(--s-muted)}
.sota .sota-switch{position:relative;width:44px;height:24px;margin:0;padding:0;border-radius:12px;border:0;background:var(--s-line-2);cursor:pointer;flex:none;transition:background-color .18s var(--s-ease)}
.sota .sota-switch::after{content:"";position:absolute;top:2px;left:2px;width:20px;height:20px;border-radius:50%;background:#fff;box-shadow:0 1px 2px rgba(0,0,0,.2);transition:transform .18s var(--s-ease)}
.sota .sota-switch[aria-checked="true"]{background:var(--s-acc)}
.sota .sota-switch[aria-checked="true"]::after{transform:translateX(20px)}
.sota .sota-switch:disabled{opacity:.5;cursor:default}
.sota .sota-seg{display:inline-flex;padding:4px;border-radius:10px;background:var(--s-surf-2);gap:4px;flex-wrap:wrap}
.sota .sota-seg button{margin:0;border:0;background:transparent;padding:4px 12px;height:28px;border-radius:6px;cursor:pointer;color:var(--s-muted);transition:background-color .15s var(--s-ease),color .15s var(--s-ease)}
.sota .sota-seg button[aria-checked="true"]{background:Canvas;color:CanvasText;box-shadow:0 1px 2px rgba(0,0,0,.08);font-weight:500}
.sota.dark .sota-seg button[aria-checked="true"]{background:color-mix(in srgb,currentColor 14%,transparent);color:inherit;box-shadow:none}
.sota .sota-chips{display:flex;flex-wrap:wrap;gap:8px;margin-top:12px}
.sota .sota-chip{display:inline-flex;align-items:center;gap:4px;height:28px;padding:0 4px 0 12px;border-radius:6px;background:var(--s-surf-2);font-size:92%}
.sota .sota-chip button{width:20px;height:20px;margin:0;padding:0;border:0;border-radius:4px;background:transparent;cursor:pointer;display:grid;place-items:center;color:var(--s-muted)}
.sota .sota-chip button:hover{background:var(--s-line);color:inherit}
.sota .sota-chip .sota-ic{width:14px;height:14px}
.sota .sota-code{font-family:ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;font-size:88%}
.sota .sota-log{height:420px;overflow:auto;padding:12px 16px;border-radius:12px;border:1px solid var(--s-line);background:var(--s-surf);margin:0;white-space:pre-wrap;word-break:break-word;font-size:82%;line-height:1.6}
.sota .sota-log .e{color:var(--s-bad)}
.sota .sota-log .w{color:var(--s-ok)}
.sota .sota-field{display:grid;grid-template-columns:minmax(140px,220px) 1fr;gap:8px 16px;align-items:center;padding:12px 0;border-top:1px solid var(--s-line)}
.sota .sota-h+.sota-field{border-top:0}
.sota .sota-field .d{font-size:88%;color:var(--s-muted);grid-column:2}
.sota .sota-keybox{display:flex;align-items:center;gap:8px;max-width:560px}
.sota .sota-keybox .sota-input{flex:1}
.sota .sota-onb .sota-keybox .sota-input,.sota .sota-onb .sota-keybox .sota-btn{height:40px!important}
.sota .sota-onb .sota-keybox .sota-btn.icon{width:40px}
.sota .sota-onb .sota-keybox .sota-btn.primary{min-width:112px}
.sota .sota-btn.primary[aria-busy="true"]{opacity:1;cursor:progress}
.sota .sota-spin{width:14px;height:14px;border-radius:50%;border:2px solid currentColor;border-right-color:transparent;animation:sota-rot .8s linear infinite}
@keyframes sota-rot{to{transform:rotate(360deg)}}
.sota .sota-hint{margin-top:8px;font-size:92%;color:var(--s-muted);min-height:20px}
.sota .sota-hint.bad{color:var(--s-bad)}
.sota .sota-steps{display:flex;gap:16px;margin-bottom:20px;font-size:92%;color:var(--s-muted);flex-wrap:wrap}
.sota .sota-steps span{display:flex;align-items:center;gap:8px}
.sota .sota-steps i{width:20px;height:20px;border-radius:50%;display:grid;place-items:center;font-style:normal;border:1px solid var(--s-line-2);font-size:85%}
.sota .sota-steps .on{color:inherit}
.sota .sota-steps .on i{background:var(--s-acc);border-color:var(--s-acc);color:var(--s-acc-ink)}
.sota .sota-steps .on i b{font-weight:500}
.sota .sota-foot{margin-top:24px;font-size:85%;color:var(--s-faint);text-align:center}
.sota-toast{position:fixed;left:50%;bottom:24px;transform:translateX(-50%) translateY(8px);opacity:0;padding:8px 16px;border-radius:10px;
background:#1f1f1f;color:#f2f2f2;box-shadow:0 8px 24px rgba(0,0,0,.18);transition:opacity .2s cubic-bezier(.22,1,.36,1),transform .2s cubic-bezier(.22,1,.36,1);z-index:1000;max-width:90vw;pointer-events:none}
.sota-toast.show{opacity:1;transform:translateX(-50%) translateY(0)}
.sota .sota-sr{position:absolute;width:1px;height:1px;overflow:hidden;clip:rect(0 0 0 0);opacity:0}
@media (max-width:900px){.sota .sota-grid{grid-template-columns:repeat(3,minmax(0,1fr))}}
@media (max-width:720px){.sota .sota-grid{grid-template-columns:repeat(2,minmax(0,1fr))}}
@media (max-width:640px){
.sota .sota-hero{grid-template-columns:1fr;justify-items:center;text-align:center;gap:16px}
.sota .sota-hero>.sota-grow{width:100%}
.sota .sota-loc,.sota .sota-meta,.sota .sota-state{justify-content:center}
.sota .sota-plan{text-align:left;gap:16px 24px}
.sota .sota-plan .push{margin-left:0}
.sota .sota-field{grid-template-columns:1fr}
.sota .sota-field .d{grid-column:1}
.sota .sota-card{padding:16px}
.sota .sota-tabs{margin-top:24px}
}
@media (max-width:400px){.sota .sota-grid{grid-template-columns:minmax(0,1fr)}}
`;

return view.extend({
	load: function() {
		return Promise.all([
			callStatus().catch(() => ({})),
			callSettingsGet().catch(() => ({})),
			callLocations(false).catch(() => ({}))
		]);
	},

	render: function(data) {
		this.st = {
			status: data[0] || {},
			settings: (data[1] && data[1].settings) || {},
			locations: (data[2] && data[2].items) || [],
			locError: data[2] && !data[2].ok ? data[2].error : null,
			profile: null,
			pings: {},
			rules: null,
			filter: '',
			tab: 'locations',
			pending: null,
			error: null,
			logAuto: true
		};

		const root = E('div', { 'class': 'sota' });
		const style = E('style', {}, CSS);
		this.root = root;
		this.toastEl = E('div', { 'class': 'sota-toast', 'role': 'status', 'aria-live': 'polite' });

		root.appendChild(style);
		this.heroSlot = E('div');
		root.appendChild(this.heroSlot);
		root.appendChild(this.renderTabs());
		root.appendChild(E('div', { 'class': 'sota-foot' }));
		document.body.appendChild(this.toastEl);

		this.applyTheme();
		window.matchMedia('(prefers-color-scheme: dark)').addEventListener('change', () => this.applyTheme());

		this.renderTop();
		this.renderFooter();
		this.refreshProfile();
		this.refreshPings();
		this.startPolling();
		return root;
	},

	applyTheme: function() {
		// Pick light/dark from what the theme actually painted.
		let el = this.root.parentNode || document.body, bg = 'rgba(0, 0, 0, 0)';
		while (el && el.nodeType == 1) {
			bg = getComputedStyle(el).backgroundColor;
			if (bg && !/rgba\(.*,\s*0\)$/.test(bg) && bg != 'transparent')
				break;
			el = el.parentNode;
		}
		const m = (bg || '').match(/\d+(\.\d+)?/g);
		let dark = false;
		if (m && m.length >= 3)
			dark = (0.2126 * m[0] + 0.7152 * m[1] + 0.0722 * m[2]) < 128;
		this.root.classList.toggle('dark', dark);

		// Controls follow the theme's own accent (its link colour); Sota's
		// yellow is kept for the connection disc.
		const a = E('a', { 'href': '#', 'style': 'position:absolute;visibility:hidden' }, 'x');
		this.root.appendChild(a);
		const acc = getComputedStyle(a).color, txt = getComputedStyle(this.root).color;
		a.remove();
		if (acc && acc != txt)
			this.root.style.setProperty('--s-acc', acc);
	},

	toast: function(msg) {
		this.toastEl.textContent = msg;
		this.toastEl.classList.add('show');
		clearTimeout(this.toastTimer);
		this.toastTimer = setTimeout(() => this.toastEl.classList.remove('show'), 3200);
	},

	startPolling: function() {
		const tick = () => {
			this.pollTimer = null;
			if (document.hidden || !document.body.contains(this.root))
				return;
			callStatus().then((s) => this.onStatus(s)).catch(() => {}).finally(() => {
				if (!this.pollTimer && !document.hidden && document.body.contains(this.root))
					this.pollTimer = setTimeout(tick, POLL_MS);
			});
		};
		document.addEventListener('visibilitychange', () => {
			if (!document.hidden && !this.pollTimer) {
				tick();
			}
		});
		this.pollTimer = setTimeout(tick, POLL_MS);
	},

	onStatus: function(s) {
		const st = this.st, old = st.status;
		st.status = s || {};

		if (st.pending != null && s.running && String(s.gate_id) == String(st.pending))
			st.pending = null;

		const changed = old.running != s.running || old.gate_id != s.gate_id || old.key_set != s.key_set ||
			old.mode != s.mode || JSON.stringify(old.podkop) != JSON.stringify(s.podkop) ||
			JSON.stringify(old.last_error) != JSON.stringify(s.last_error);
		if (changed)
			this.renderTop();
		else
			this.updateHero();
		if (old.gate_id != s.gate_id || old.running != s.running)
			this.renderLocations();
	},

	refreshProfile: function() {
		if (!this.st.status.key_set)
			return Promise.resolve();
		return callProfile().then((p) => {
			this.st.profile = p;
			this.renderPlan();
		}).catch(() => {});
	},

	refreshPings: function() {
		if (!this.st.locations.length)
			return Promise.resolve();
		return callPing('all').then((r) => {
			if (r && r.results) {
				this.st.pings = r.results;
				this.renderLocations();
			}
		}).catch(() => {});
	},

	refreshLocations: function(force) {
		return callLocations(!!force).then((r) => {
			if (r && r.items) {
				this.st.locations = r.items;
				this.st.locError = r.stale ? r.error : null;
			}
			else {
				this.st.locError = r && r.error;
			}
			this.renderLocations();
			return this.refreshPings();
		});
	},

	/* Hero card: connection state, location and the subscription. */

	renderTop: function() {
		const s = this.st.status;
		this.heroSlot.replaceChildren(s.key_set ? this.renderHero() : this.renderOnboarding());
		this.updateHero();
		this.renderPlan();
	},

	locationById: function(id) {
		return this.st.locations.find((l) => String(l.id) == String(id)) || null;
	},

	heroState: function() {
		const s = this.st.status;
		if (this.st.pending != null || (s.enabled && !s.running && !s.last_error))
			return 'connecting';
		if (s.running)
			return 'on';
		if (this.st.error || s.last_error)
			return 'error';
		return 'off';
	},

	renderHero: function() {
		const h = {};
		h.orb = E('button', { 'class': 'sota-orb', 'type': 'button', 'click': () => this.toggle() }, icon('power'));
		h.state = E('span');
		h.flagSlot = E('span');
		h.name = E('div', { 'class': 'sota-loc-name' });
		h.meta = E('div', { 'class': 'sota-meta' });
		h.plan = E('div', { 'class': 'sota-plan', 'aria-label': _('Subscription') });
		h.notice = E('div');
		h.card = E('section', { 'class': 'sota-card sota-hero', 'aria-label': _('Connection') }, [
			h.orb,
			E('div', { 'class': 'sota-grow' }, [
				E('div', { 'class': 'sota-state', 'aria-live': 'polite' }, [ E('span', { 'class': 'sota-dot' }), h.state ]),
				E('div', { 'class': 'sota-loc' }, [ h.flagSlot, h.name ]),
				h.meta,
				h.notice,
				h.plan
			])
		]);
		this.hero = h;
		return h.card;
	},

	updateHero: function() {
		const h = this.hero, s = this.st.status;
		if (!h || !s.key_set)
			return;
		const state = this.heroState();
		h.card.classList.remove('on', 'off', 'connecting', 'error');
		h.card.classList.add(state);

		const gate = this.st.pending != null ? this.st.pending : s.gate_id;
		const loc = this.locationById(gate) || s.location;
		h.state.textContent = { on: _('Connected'), connecting: _('Connecting'), off: _('Not connected'), error: _('Not connected') }[state];
		h.orb.setAttribute('aria-label', state == 'on' ? _('Disconnect') : _('Connect'));
		h.orb.setAttribute('aria-pressed', state == 'on' ? 'true' : 'false');

		const key = loc ? loc.id : '';
		if (h.flagKey !== key) {
			h.flagSlot.replaceChildren(flag(loc, true));
			h.flagKey = key;
		}
		h.name.textContent = loc ? loc.name : _('No location yet');

		const meta = [];
		const item = (label, value) => E('span', {}, value != null ? [ label + ' ', E('b', {}, value) ] : label);
		if (s.running) {
			meta.push(item(_('Session'), fmtDuration(s.uptime)));
			if (s.delay)
				meta.push(item(_('Ping'), s.delay + ' ms'));
			const ob = (s.outbounds || []).find((o) => o.tag == s.active);
			if (ob)
				meta.push(E('span', {}, { vless: 'VLESS', hysteria2: 'Hysteria2' }[ob.type] || ob.type || ob.tag));
		}
		meta.push(E('span', {}, s.mode == 'proxy' ? _('Proxy server, port %d').format(s.mixed_port) : _('Full tunnel')));
		if (s.assigned && s.gate_id && String(s.assigned.id) != String(s.gate_id))
			meta.push(E('span', {}, _('Sota assigned %s').format(s.assigned.name)));
		h.meta.replaceChildren.apply(h.meta, meta);

		const err = this.st.error || (state != 'on' ? s.last_error : null);
		const podkop = s.podkop && s.podkop.conflict && s.mode != 'proxy' && !s.running;
		const nkey = JSON.stringify(err) + podkop;
		if (h.noticeKey != nkey) {
			h.noticeKey = nkey;
			h.notice.replaceChildren();
			if (err)
				h.notice.appendChild(this.renderError(err));
			else if (podkop)
				h.notice.appendChild(this.renderPodkop());
		}
	},

	renderError: function(err) {
		const acts = [];
		if (err.code == 'podkop_conflict')
			return this.renderPodkop();
		if (err.code == 'not_connected')
			acts.push(E('button', { 'class': 'sota-btn small', 'click': () => this.showTab('locations') }, _('Choose a location')));
		else if (this.st.status.gate_id)
			acts.push(E('button', { 'class': 'sota-btn small', 'click': () => this.connect(this.st.status.gate_id, true) }, _('Try again')));
		return E('div', { 'class': 'sota-notice', 'role': 'alert' }, [
			icon('alert'),
			E('div', { 'class': 'sota-grow' }, [
				E('div', {}, errorText(err)),
				ERROR_HINTS[err.code] ? E('div', { 'class': 'sota-muted' }, ERROR_HINTS[err.code]) : '',
				err.code == 'check_failed' && err.message ? E('pre', { 'class': 'sota-code' }, err.message) : '',
				acts.length ? E('div', { 'class': 'acts' }, acts) : ''
			])
		]);
	},

	renderPodkop: function() {
		const s = this.st.status;
		return E('div', { 'class': 'sota-notice warn' }, [
			icon('alert'),
			E('div', { 'class': 'sota-grow' }, [
				E('div', {}, _('podkop is running on this router')),
				E('div', { 'class': 'sota-muted' }, _('Full tunnel routes all LAN traffic through Sota, so it cannot share the ' +
					'router with podkop\'s own sing-box. Disable podkop, let Sota stop it while connected, or use proxy server mode.')),
				E('div', { 'class': 'acts' }, [
					E('button', { 'class': 'sota-btn small primary', 'click': ui.createHandlerFn(this, () =>
						callPodkopDisable().then(() => { this.toast(_('podkop stopped and disabled')); return this.pollNow(); })) },
						_('Stop and disable podkop')),
					E('button', { 'class': 'sota-btn small', 'click': ui.createHandlerFn(this, () =>
						this.saveSettings({ stop_podkop: '1' }, _('Sota will stop podkop while it is connected'))) },
						_('Stop it only while Sota is on')),
					E('button', { 'class': 'sota-btn small', 'click': ui.createHandlerFn(this, () =>
						this.saveSettings({ mode: 'proxy' }, _('Switched to proxy server mode'))) },
						_('Use proxy server mode'))
				])
			])
		]);
	},

	renderOnboarding: function() {
		const input = E('input', {
			'class': 'sota-input', 'type': 'password', 'autocomplete': 'off', 'spellcheck': 'false',
			'placeholder': _('Access key or sota:// link'), 'aria-label': _('Access key')
		});
		const reveal = this.revealButton(input);
		const status = E('div', { 'class': 'sota-hint', 'aria-live': 'polite' });
		const submit = E('button', { 'class': 'sota-btn primary', 'type': 'submit' }, _('Continue'));
		const form = E('form', { 'class': 'sota-keybox' }, [ input, reveal, submit ]);
		const busy = (on) => {
			submit.disabled = on;
			submit.setAttribute('aria-busy', on ? 'true' : 'false');
			submit.replaceChildren.apply(submit, on ? [ E('span', { 'class': 'sota-spin', 'aria-hidden': 'true' }), _('Checking') ] : [ _('Continue') ]);
		};
		const fail = (msg) => {
			status.classList.add('bad');
			status.textContent = msg;
		};

		form.addEventListener('submit', (ev) => {
			ev.preventDefault();
			const key = input.value.trim();
			if (!key) {
				input.focus();
				return;
			}
			busy(true);
			status.classList.remove('bad');
			status.textContent = '';
			// The router tries each Sota API host in turn; don't wait forever.
			let timer;
			const timeout = new Promise((res) => { timer = setTimeout(() => res({ timeout: true }), 45000); });
			Promise.race([ callSetKey(key, false), timeout ]).then((r) => {
				clearTimeout(timer);
				busy(false);
				if (r && r.timeout)
					return fail(_('The Sota API did not answer. Check the router\'s internet connection and try again'));
				if (r && r.ok) {
					this.st.profile = r.profile ? r : null;
					status.textContent = '';
					if (r.warning)
						this.toast(_('Key saved. %s').format(errorText(r.warning)));
					return this.pollNow().then(() => this.refreshLocations(true)).then(() => {
						this.refreshProfile();
						this.showTab('locations');
					});
				}
				fail(errorText(r && r.error));
			}).catch((e) => {
				clearTimeout(timer);
				busy(false);
				fail(e.message);
			});
		});

		return E('section', { 'class': 'sota-card sota-onb' }, [
			E('div', { 'class': 'sota-steps' }, [
				E('span', { 'class': 'on' }, [ E('i', {}, E('b', {}, '1')), _('Access key') ]),
				E('span', {}, [ E('i', {}, '2'), _('Subscription') ]),
				E('span', {}, [ E('i', {}, '3'), _('Location') ])
			]),
			E('h3', { 'class': 'sota-h' }, _('Connect this router to your Sota subscription')),
			E('p', { 'class': 'sota-muted' }, _('Paste the access key from the Sota app (Profile → Access key). ' +
				'It stays on the router and is sent only to the Sota API.')),
			form,
			status
		]);
	},

	revealButton: function(input) {
		const btn = E('button', { 'class': 'sota-btn icon', 'type': 'button', 'aria-label': _('Show key'), 'aria-pressed': 'false' }, icon('eye'));
		btn.addEventListener('click', () => {
			const show = input.type == 'password';
			input.type = show ? 'text' : 'password';
			btn.setAttribute('aria-pressed', show ? 'true' : 'false');
			btn.setAttribute('aria-label', show ? _('Hide key') : _('Show key'));
			btn.replaceChildren(icon(show ? 'eyeOff' : 'eye'));
		});
		return btn;
	},

	renderPlan: function() {
		const slot = this.hero && this.hero.plan, p = this.st.profile;
		if (!slot || !this.st.status.key_set)
			return;
		const item = (k, v, cls, extra) => E('div', { 'class': 'item' }, [
			E('span', { 'class': 'k' }, k), E('span', { 'class': 'v' + (cls ? ' ' + cls : '') }, v), extra || ''
		]);
		if (!p) {
			slot.replaceChildren(item(_('Subscription'), _('Loading…')));
			return;
		}
		if (!p.ok) {
			slot.replaceChildren(
				item(_('Subscription'), errorText(p.error), 'bad'),
				E('button', { 'class': 'sota-btn small push', 'click': ui.createHandlerFn(this, 'refreshProfile') }, [ icon('refresh'), _('Retry') ]));
			return;
		}

		const pr = p.profile, days = pr.days_left;
		const items = [];
		if (pr.expires) {
			const left = pr.expired ? _('ended') : days == 0 ? _('ends today') : _('%d days left').format(days);
			items.push(item(_('Paid until'), fmtDate(pr.expires) + ' · ' + left, pr.expired ? 'bad' : days <= 7 ? 'warn' : ''));
		}
		if (pr.data_limit > 0) {
			const pct = Math.min(100, (pr.data_usage / pr.data_limit) * 100);
			items.push(item(_('Traffic'), _('%s of %s').format(fmtBytes(pr.data_usage), fmtBytes(pr.data_limit)), pr.over_limit ? 'bad' : '',
				E('div', { 'class': 'sota-bar' + (pr.over_limit ? ' bad' : ''), 'role': 'progressbar', 'aria-valuemin': '0',
					'aria-valuemax': '100', 'aria-valuenow': pct.toFixed(0) }, E('i', { 'style': 'width:' + pct.toFixed(1) + '%' }))));
		}
		if (pr.manage_url)
			items.push(E('a', { 'class': 'sota-btn small push', 'href': pr.manage_url, 'target': '_blank', 'rel': 'noopener noreferrer' },
				[ _('Manage subscription'), icon('ext') ]));
		slot.replaceChildren.apply(slot, items);

		const warn = pr.expired ? _('The subscription has ended. Renew it to keep using Sota') :
			pr.over_limit ? _('The traffic limit is used up. Sota may slow down or stop this connection') :
			days != null && days <= 7 ? _('The subscription ends soon') : null;
		if (warn)
			slot.appendChild(E('div', { 'class': 'sota-notice warn', 'style': 'flex-basis:100%;margin-top:0' }, [ icon('alert'), E('div', {}, warn) ]));
	},

	/* Actions. */

	pollNow: function() {
		return callStatus().then((s) => this.onStatus(s));
	},

	toggle: function() {
		const s = this.st.status;
		if (this.st.pending != null)
			return;
		if (s.running || s.enabled)
			return this.disconnect();
		if (!s.gate_id) {
			this.showTab('locations');
			this.toast(_('Pick a location to connect'));
			return;
		}
		return this.connect(s.gate_id, false);
	},

	connect: function(id, refresh) {
		const st = this.st;
		st.pending = id;
		st.error = null;
		this.updateHero();
		this.renderLocations();
		return callConnect(+id, !!refresh).then((r) => {
			if (!r || !r.ok) {
				st.pending = null;
				st.error = (r && r.error) || { code: 'internal' };
				this.updateHero();
				this.renderLocations();
				return;
			}
			if (r.assigned && String(r.assigned.id) != String(id))
				this.toast(_('Sota assigned %s instead').format(r.assigned.name));
			// Wait for sing-box to come up; the poll clears pending.
			let tries = 0;
			const wait = () => this.pollNow().then(() => {
				if (st.pending != null && ++tries < 10)
					return new Promise((res) => setTimeout(res, 800)).then(wait);
				if (st.pending != null) {
					st.pending = null;
					st.error = st.status.last_error || { code: 'internal', message: _('sing-box did not start. See Logs') };
					this.updateHero();
				}
			});
			return wait().then(() => this.refreshRules());
		}).catch((e) => {
			st.pending = null;
			st.error = { code: 'internal', message: e.message };
			this.updateHero();
		});
	},

	disconnect: function() {
		this.st.error = null;
		return callDisconnect().then(() => this.pollNow());
	},

	saveSettings: function(values, msg) {
		return callSettingsSet(values).then((r) => {
			if (!r || !r.ok) {
				this.toast(errorText(r && r.error));
				return false;
			}
			Object.assign(this.st.settings, values);
			if (msg)
				this.toast(msg);
			return this.pollNow().then(() => true);
		});
	},

	/* Tabs. */

	renderTabs: function() {
		const tabs = [
			[ 'locations', _('Locations') ],
			[ 'routing', _('Routing') ],
			[ 'logs', _('Logs') ],
			[ 'settings', _('Settings') ]
		];
		this.tabButtons = {};
		this.panels = {};
		const bar = E('div', { 'class': 'sota-tabs', 'role': 'tablist' });
		const wrap = E('div');

		tabs.forEach(([ id, label ], i) => {
			const b = E('button', {
				'class': 'sota-tab', 'role': 'tab', 'id': 'sota-tab-' + id, 'aria-controls': 'sota-panel-' + id,
				'aria-selected': i == 0 ? 'true' : 'false', 'tabindex': i == 0 ? '0' : '-1',
				'click': () => this.showTab(id)
			}, label);
			b.addEventListener('keydown', (ev) => {
				const ids = tabs.map((t) => t[0]);
				let j = ids.indexOf(id);
				if (ev.key == 'ArrowRight') j = (j + 1) % ids.length;
				else if (ev.key == 'ArrowLeft') j = (j - 1 + ids.length) % ids.length;
				else if (ev.key == 'Home') j = 0;
				else if (ev.key == 'End') j = ids.length - 1;
				else return;
				ev.preventDefault();
				this.showTab(ids[j]);
				this.tabButtons[ids[j]].focus();
			});
			this.tabButtons[id] = b;
			bar.appendChild(b);
			this.panels[id] = E('div', { 'class': 'sota-panel', 'role': 'tabpanel', 'id': 'sota-panel-' + id,
				'aria-labelledby': 'sota-tab-' + id, 'hidden': i == 0 ? null : '' });
			wrap.appendChild(this.panels[id]);
		});

		this.buildLocationsPanel();
		this.buildRoutingPanel();
		this.buildLogsPanel();
		this.buildSettingsPanel();
		return E('div', {}, [ bar, wrap ]);
	},

	showTab: function(id) {
		this.st.tab = id;
		for (const k in this.tabButtons) {
			const on = k == id;
			this.tabButtons[k].setAttribute('aria-selected', on ? 'true' : 'false');
			this.tabButtons[k].setAttribute('tabindex', on ? '0' : '-1');
			if (on)
				this.panels[k].removeAttribute('hidden');
			else
				this.panels[k].setAttribute('hidden', '');
		}
		if (id == 'logs')
			this.refreshLogs();
		if (id == 'routing')
			this.refreshRules();
		if (id == 'settings')
			this.renderSettings();
	},

	/* Locations. */

	buildLocationsPanel: function() {
		const p = this.panels.locations;
		const search = E('input', { 'class': 'sota-input', 'type': 'search', 'placeholder': _('Search'), 'aria-label': _('Search locations') });
		search.addEventListener('input', () => {
			this.st.filter = search.value;
			this.renderLocations();
		});
		this.locGrid = E('div');
		p.appendChild(E('div', { 'class': 'sota-toolbar' }, [
			E('div', { 'class': 'sota-search' }, [ icon('search'), search ]),
			E('button', { 'class': 'sota-btn', 'click': ui.createHandlerFn(this, () => this.refreshLocations(true)) },
				[ icon('refresh'), _('Refresh') ])
		]));
		p.appendChild(this.locGrid);
		this.renderLocations();
	},

	renderLocations: function() {
		const st = this.st, s = st.status, grid = this.locGrid;
		if (!grid)
			return;
		if (!s.key_set) {
			grid.replaceChildren(E('div', { 'class': 'sota-empty' }, [ icon('globe'), E('div', {}, _('Add your access key to see Sota locations')) ]));
			return;
		}
		if (!st.locations.length) {
			grid.replaceChildren(E('div', { 'class': 'sota-empty' }, [
				icon('globe'),
				E('div', {}, st.locError ? errorText(st.locError) : _('No locations loaded yet')),
				st.locError && ERROR_HINTS[st.locError.code] ? E('div', { 'class': 'sota-faint' }, ERROR_HINTS[st.locError.code]) : '',
				E('div', { 'style': 'margin-top:12px' }, E('button', { 'class': 'sota-btn', 'click': ui.createHandlerFn(this, () => this.refreshLocations(true)) }, _('Load locations')))
			]));
			return;
		}

		const q = st.filter.trim().toLowerCase();
		const favs = st.settings.favorite || [];
		const match = (l) => !q || l.name.toLowerCase().includes(q) || (l.code || '').toLowerCase().includes(q) ||
			(l.gateways || []).some((g) => g.name.toLowerCase().includes(q));
		const list = st.locations.filter(match);
		const isFav = (l) => favs.includes(String(l.id));
		const groups = [
			[ _('Favourites'), list.filter(isFav) ],
			[ _('Recommended'), list.filter((l) => !isFav(l) && (l.kind == 'special' || l.best)) ],
			[ _('Countries'), list.filter((l) => !isFav(l) && l.kind == 'country' && !l.best) ],
			[ _('Bridges'), list.filter((l) => !isFav(l) && l.kind == 'bridge') ]
		];

		const out = [];
		if (st.locError)
			out.push(E('div', { 'class': 'sota-notice warn', 'style': 'margin:0 0 16px' }, [ icon('alert'),
				E('div', {}, _('Showing the saved list. %s').format(errorText(st.locError))) ]));
		for (const [ title, items ] of groups) {
			if (!items.length)
				continue;
			out.push(E('div', { 'class': 'sota-section' }, title));
			out.push(E('div', { 'class': 'sota-grid' }, items.map((l) => this.locationCard(l))));
		}
		if (!list.length)
			out.push(E('div', { 'class': 'sota-empty' }, [ icon('search'), E('div', {}, _('Nothing matches "%s"').format(st.filter)) ]));
		grid.replaceChildren.apply(grid, out);
	},

	locationCard: function(l) {
		const st = this.st, s = st.status;
		const current = String(s.gate_id) == String(l.id) && (s.running || s.enabled);
		const pending = st.pending != null && String(st.pending) == String(l.id);
		const fav = (st.settings.favorite || []).includes(String(l.id));
		const ms = st.pings[l.id];

		const sub = [];
		if (ms != null)
			sub.push(E('span', { 'class': 'sota-lat ' + latencyClass(ms) }, ms < 0 ? _('no reply') : ms < 1 ? '<1 ms' : ms + ' ms'));
		if (current)
			sub.push(E('span', {}, s.running ? _('Connected') : _('Connecting')));
		else if (pending)
			sub.push(E('span', {}, _('Connecting')));
		else if (l.kind == 'country' && l.gateways.length && !l.hide_gateways)
			sub.push(E('span', {}, l.gateways.length == 1 ? l.gateways[0].name : _('%d servers').format(l.gateways.length)));
		else
			sub.push(E('span', {}, l.code));

		const card = E('button', {
			'class': 'sota-locard' + (current ? ' current' : '') + (pending ? ' pending' : ''), 'type': 'button',
			'aria-current': current ? 'true' : null,
			'aria-label': l.name + (current ? ', ' + _('current location') : ''),
			'click': () => {
				if (st.pending != null || (current && s.running))
					return;
				this.connect(l.id, true);
			}
		}, [ flag(l), E('div', { 'class': 'sota-grow' }, [ E('div', { 'class': 'nm' }, l.name), E('div', { 'class': 'sm' }, sub) ]) ]);

		const star = E('button', {
			'class': 'sota-fav' + (fav ? ' on' : ''), 'type': 'button',
			'aria-label': fav ? _('Remove %s from favourites').format(l.name) : _('Add %s to favourites').format(l.name),
			'aria-pressed': fav ? 'true' : 'false',
			'click': (ev) => {
				ev.stopPropagation();
				const set = new Set(st.settings.favorite || []);
				if (fav) set.delete(String(l.id)); else set.add(String(l.id));
				this.saveSettings({ favorite: Array.from(set) }).then(() => this.renderLocations());
			}
		}, icon('star'));
		return E('div', { 'class': 'sota-lc' }, [ card, star ]);
	},

	/* Routing: connection mode, split tunnelling, list updates. */

	buildRoutingPanel: function() {
		this.routingBody = E('div', { 'class': 'sota-stack' });
		this.panels.routing.appendChild(this.routingBody);
	},

	refreshRules: function() {
		return callRulesets().then((r) => {
			this.st.rules = r;
			this.renderRouting();
		}).catch(() => {});
	},

	segmented: function(label, options, value, onChange) {
		const seg = E('div', { 'class': 'sota-seg', 'role': 'radiogroup', 'aria-label': label });
		options.forEach(([ v, text ]) => {
			const b = E('button', { 'type': 'button', 'role': 'radio', 'aria-checked': v == value ? 'true' : 'false',
				'tabindex': v == value ? '0' : '-1', 'click': () => { if (v != value) onChange(v); } }, text);
			b.addEventListener('keydown', (ev) => {
				if (ev.key != 'ArrowRight' && ev.key != 'ArrowLeft')
					return;
				ev.preventDefault();
				const i = options.findIndex((o) => o[0] == v);
				const n = options[(i + (ev.key == 'ArrowRight' ? 1 : options.length - 1)) % options.length][0];
				onChange(n);
			});
			seg.appendChild(b);
		});
		return seg;
	},

	switchEl: function(label, on, onChange, disabled) {
		return E('button', { 'class': 'sota-switch', 'type': 'button', 'role': 'switch', 'aria-label': label,
			'aria-checked': on ? 'true' : 'false', 'disabled': disabled ? '' : null, 'click': () => onChange(!on) });
	},

	renderRouting: function() {
		const st = this.st, s = st.status, set = st.settings, r = st.rules;
		const body = this.routingBody;
		if (!body)
			return;

		const mode = s.mode || set.mode || 'tun';
		const modeCard = E('section', { 'class': 'sota-card' }, [
			E('div', { 'class': 'sota-row', 'style': 'flex-wrap:wrap' }, [
				E('div', { 'class': 'sota-grow' }, [
					E('h3', { 'class': 'sota-h' }, _('Connection mode')),
					E('div', { 'class': 'sota-muted' }, mode == 'tun' ?
						_('Every device on the LAN goes through Sota, following the split tunnelling below.') :
						_('Nothing is rerouted. Devices or apps that should use Sota point at the proxy below.'))
				]),
				this.segmented(_('Connection mode'), [ [ 'tun', _('Full tunnel') ], [ 'proxy', _('Proxy server') ] ], mode,
					(v) => this.saveSettings({ mode: v }, v == 'tun' ? _('Full tunnel on') : _('Proxy server mode on')).then(() => this.renderRouting()))
			]),
			mode == 'proxy' ? E('div', { 'class': 'sota-set', 'style': 'border-top:1px solid var(--s-line);margin-top:16px' }, [
				E('div', { 'class': 'sota-grow' }, [
					E('div', { 'class': 't' }, _('HTTP and SOCKS5 proxy')),
					E('div', { 'class': 'd sota-code' }, [ '127.0.0.1:' + (set.mixed_port || 2080),
						set.listen_lan == '1' && set.lan ? ' · ' + set.lan + ':' + (set.mixed_port || 2080) : '' ])
				])
			]) : '',
			s.podkop && s.podkop.conflict && mode == 'tun' ? this.renderPodkop() : ''
		]);

		const splitOn = (r ? r.split : set.split == '1');
		const splitMode = (r && r.mode) || set.split_mode || 'bypass';
		const lists = (r && r.lists) || [];
		const domains = (r && r.domains) || set.split_domain || [];

		const listRows = lists.length ? lists.map((l) => {
			const present = l.sets.filter((x) => x.present);
			const newest = Math.max(0, ...present.map((x) => x.mtime || 0));
			return E('div', { 'class': 'sota-set' }, [
				E('div', { 'class': 'sota-grow' }, [
					E('div', { 'class': 't' }, l.id == 'ru' ? _('Russian services') : l.name),
					E('div', { 'class': 'd' }, present.length == l.sets.length ?
						_('%d lists from Sota, updated %s').format(l.sets.length, fmtAgo(newest)) :
						_('Downloading %d of %d lists').format(l.sets.length - present.length, l.sets.length))
				]),
				this.switchEl(l.name, l.enabled, (on) => {
					const off = new Set(set.split_off || []);
					if (on) off.delete(l.id); else off.add(l.id);
					this.saveSettings({ split_off: Array.from(off) }).then(() => this.refreshRules());
				}, !splitOn)
			]);
		}) : [ E('div', { 'class': 'sota-set' }, E('div', { 'class': 'd sota-muted' },
			_('Sota\'s lists arrive with the first connection. "Russian services" is on by default.'))) ];

		const domInput = E('input', { 'class': 'sota-input', 'type': 'text', 'placeholder': 'example.com',
			'aria-label': _('Add a domain'), 'autocapitalize': 'off', 'spellcheck': 'false', 'disabled': splitOn ? null : '' });
		const domErr = E('div', { 'class': 'd', 'style': 'color:var(--s-bad)' });
		const addDomain = () => {
			const d = domInput.value.trim().toLowerCase().replace(/^\*?\./, '').replace(/\.$/, '');
			if (!/^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z0-9-]{2,63}$/.test(d)) {
				domErr.textContent = _('Enter a domain like example.com');
				return;
			}
			if (domains.includes(d)) {
				domErr.textContent = _('%s is already in the list').format(d);
				return;
			}
			this.saveSettings({ split_domain: domains.concat([ d ]) }).then((ok) => { if (ok) this.refreshRules(); });
		};
		domInput.addEventListener('keydown', (ev) => { if (ev.key == 'Enter') { ev.preventDefault(); addDomain(); } });

		const chips = E('div', { 'class': 'sota-chips' }, domains.map((d) => E('span', { 'class': 'sota-chip' }, [
			d,
			E('button', { 'type': 'button', 'aria-label': _('Remove %s').format(d), 'click': () =>
				this.saveSettings({ split_domain: domains.filter((x) => x != d) }).then(() => this.refreshRules()) }, icon('x'))
		])));

		const splitCard = E('section', { 'class': 'sota-card', 'style': splitOn ? '' : '' }, [
			E('div', { 'class': 'sota-row' }, [
				E('div', { 'class': 'sota-grow' }, [
					E('h3', { 'class': 'sota-h' }, _('Split tunneling')),
					E('div', { 'class': 'sota-muted' }, !splitOn ? _('Off: all traffic goes through Sota.') :
						splitMode == 'bypass' ? _('Selected in list: bypassing tunnel. Everything else goes through Sota.') :
						_('Selected in list: through tunnel. Everything else goes direct.'))
				]),
				this.switchEl(_('Split tunneling'), splitOn, (on) =>
					this.saveSettings({ split: on ? '1' : '0' }).then(() => this.refreshRules()))
			]),
			E('div', { 'style': 'margin:16px 0 4px' + (splitOn ? '' : ';opacity:.5;pointer-events:none') }, [
				E('div', { 'class': 'sota-muted', 'style': 'font-size:90%;margin-bottom:6px' }, _('Selected in list')),
				this.segmented(_('Selected in list'), [ [ 'bypass', _('Bypassing tunnel') ], [ 'through', _('Through tunnel') ] ], splitMode,
					(v) => this.saveSettings({ split_mode: v }).then(() => this.refreshRules()))
			]),
			E('div', { 'style': 'margin-top:12px' + (splitOn ? '' : ';opacity:.5') }, listRows),
			E('div', { 'class': 'sota-set', 'style': 'display:block;border-top:1px solid var(--s-line)' + (splitOn ? '' : ';opacity:.5') }, [
				E('div', { 'class': 't' }, _('Your domains')),
				E('div', { 'class': 'd', 'style': 'margin-bottom:8px' }, _('A domain also covers its subdomains, and follows the mode above.')),
				E('div', { 'class': 'sota-row', 'style': 'max-width:440px' }, [
					domInput,
					E('button', { 'class': 'sota-btn', 'type': 'button', 'disabled': splitOn ? null : '', 'click': addDomain }, [ icon('plus'), _('Add') ])
				]),
				domErr,
				chips
			])
		]);

		const job = r && r.job;
		const updCard = E('section', { 'class': 'sota-card' }, [
			E('div', { 'class': 'sota-row', 'style': 'flex-wrap:wrap' }, [
				E('div', { 'class': 'sota-grow' }, [
					E('h3', { 'class': 'sota-h' }, _('List updates')),
					E('div', { 'class': 'sota-muted' }, job && job.running ? _('Updating now…') :
						job && job.finished ? _('Last checked %s').format(fmtAgo(job.finished)) +
							(Object.values(job.results || {}).some((x) => !x.ok) ? ' · ' + _('some downloads failed, see Logs') : '') :
						_('Lists are checked every %d hours').format((r && r.interval) || 24))
				]),
				E('button', { 'class': 'sota-btn', 'click': ui.createHandlerFn(this, () =>
					callRulesetsUpdate(true).then(() => { this.toast(_('Updating lists')); setTimeout(() => this.refreshRules(), 2500); })) },
					[ icon('refresh'), _('Update now') ])
			])
		]);

		body.replaceChildren(modeCard, splitCard, updCard);
	},

	/* Logs. */

	buildLogsPanel: function() {
		const filter = E('input', { 'class': 'sota-input', 'type': 'search', 'placeholder': _('Filter'), 'aria-label': _('Filter log lines') });
		this.logPre = E('pre', { 'class': 'sota-log sota-code', 'tabindex': '0', 'aria-label': _('Log') });
		this.logFilter = filter;
		filter.addEventListener('input', () => this.paintLogs());
		const auto = this.switchEl(_('Follow'), true, () => {});
		auto.addEventListener('click', () => {
			this.st.logAuto = !this.st.logAuto;
			auto.setAttribute('aria-checked', this.st.logAuto ? 'true' : 'false');
			if (this.st.logAuto)
				this.refreshLogs();
		});
		this.panels.logs.appendChild(E('div', { 'class': 'sota-toolbar' }, [
			E('div', { 'class': 'sota-search' }, [ icon('search'), filter ]),
			E('label', { 'class': 'sota-row sota-muted' }, [ auto, _('Follow') ]),
			E('button', { 'class': 'sota-btn', 'click': () => {
				navigator.clipboard && navigator.clipboard.writeText(this.logPre.textContent).then(() => this.toast(_('Copied')));
			} }, [ icon('copy'), _('Copy') ])
		]));
		this.panels.logs.appendChild(this.logPre);
	},

	refreshLogs: function() {
		clearTimeout(this.logTimer);
		return callLogs(400).then((r) => {
			this.st.logLines = (r && r.lines) || [];
			this.paintLogs();
		}).catch(() => {}).finally(() => {
			if (this.st.tab == 'logs' && this.st.logAuto && !document.hidden)
				this.logTimer = setTimeout(() => this.refreshLogs(), 4000);
		});
	},

	paintLogs: function() {
		const pre = this.logPre, q = this.logFilter.value.trim().toLowerCase();
		const atBottom = pre.scrollHeight - pre.scrollTop - pre.clientHeight < 24;
		const lines = (this.st.logLines || []).filter((l) => !q || l.toLowerCase().includes(q));
		if (!lines.length) {
			pre.replaceChildren(E('span', { 'class': 'sota-faint' }, q ? _('No lines match') : _('Nothing logged yet')));
			return;
		}
		// procd logs all of sing-box's stderr as daemon.err, so its own level
		// decides; our lines use the syslog priority.
		pre.replaceChildren.apply(pre, lines.map((l) => {
			const box = /sota-(box|run)\[/.test(l);
			const lvl = box ? (/\b(ERROR|FATAL|PANIC)\b/.test(l) ? 'e' : /\bWARN\b/.test(l) ? 'w' : null) :
				(/\.(err|crit|alert|emerg) /.test(l) ? 'e' : /\.warn /.test(l) ? 'w' : null);
			const short = l.replace(/^\w{3} \w{3} +\d+ (\d\d:\d\d:\d\d) \d{4} \S+ /, '$1 ');
			return E('div', { 'class': lvl }, short);
		}));
		if (atBottom || !this.logPainted)
			pre.scrollTop = pre.scrollHeight;
		this.logPainted = true;
	},

	/* Settings. */

	buildSettingsPanel: function() {
		this.settingsBody = E('div', { 'class': 'sota-stack' });
		this.panels.settings.appendChild(this.settingsBody);
	},

	renderSettings: function() {
		return callSettingsGet().then((r) => {
			if (r && r.settings)
				this.st.settings = r.settings;
			this.paintSettings();
		});
	},

	paintSettings: function() {
		const set = this.st.settings, s = this.st.status;
		const field = (label, control, desc) => E('div', { 'class': 'sota-field' }, [
			E('label', { 'class': 't' }, label), control, desc ? E('div', { 'class': 'd' }, desc) : ''
		]);
		const text = (k, ph) => E('input', { 'class': 'sota-input', 'type': 'text', 'value': set[k] || '', 'placeholder': ph || '', 'data-k': k });
		const select = (k, opts) => E('select', { 'class': 'sota-input', 'data-k': k }, opts.map(([ v, t ]) =>
			E('option', { 'value': v, 'selected': String(set[k]) == v ? '' : null }, t)));

		const keyInput = E('input', { 'class': 'sota-input', 'type': 'password', 'autocomplete': 'off', 'spellcheck': 'false',
			'placeholder': set.key_set ? _('Saved: %s').format(set.key_hint) : _('Access key'), 'aria-label': _('New access key') });
		const keyMsg = E('div', { 'class': 'd' });
		const keyName = this.st.profile && this.st.profile.ok && this.st.profile.profile.key_name;
		const brand = set.brand || { present: false };
		const brandMsg = E('div', { 'class': 'd' });
		const brandFile = E('input', { 'type': 'file', 'accept': '.json,application/json', 'class': 'sota-sr', 'aria-label': _('Upload brand.json') });
		brandFile.addEventListener('change', () => {
			const f = brandFile.files && brandFile.files[0];
			if (!f)
				return;
			if (f.size > 16384) {
				brandMsg.textContent = _('That file is too large for a brand.json');
				return;
			}
			f.text().then((t) => callBrandSet(t)).then((r) => {
				brandMsg.textContent = r && r.ok ? _('Saved') : errorText(r && r.error);
				if (r && r.ok) {
					this.refreshProfile();
					return this.renderSettings();
				}
			});
		});
		const brandBox = E('div', { 'class': 'sota-row', 'style': 'flex-wrap:wrap' }, [
			E('span', { 'class': brand.present ? 'sota-code' : 'sota-muted' }, brand.present ?
				_('Release %s').format(brand.release_id || _('unknown')) : _('Not installed')),
			E('label', { 'class': 'sota-btn small', 'tabindex': '0', 'role': 'button',
				'keydown': (ev) => { if (ev.key == 'Enter' || ev.key == ' ') { ev.preventDefault(); brandFile.click(); } } },
				[ brandFile, brand.present ? _('Replace…') : _('Upload brand.json…') ])
		]);
		const keyCard = E('section', { 'class': 'sota-card' }, [
			E('h3', { 'class': 'sota-h' }, _('Account')),
			field(_('Access key'), E('div', { 'class': 'sota-keybox' }, [
				keyInput, this.revealButton(keyInput),
				E('button', { 'class': 'sota-btn', 'click': ui.createHandlerFn(this, () => {
					const v = keyInput.value.trim();
					if (!v)
						return;
					keyMsg.textContent = _('Checking the key…');
					return callSetKey(v, false).then((r) => {
						keyMsg.textContent = r && r.ok ? (r.warning ? _('Saved. %s').format(errorText(r.warning)) : _('Saved')) : errorText(r && r.error);
						if (r && r.ok) {
							keyInput.value = '';
							this.refreshProfile();
							return this.renderSettings();
						}
					});
				}) }, set.key_set ? _('Replace') : _('Save'))
			]), (keyName ? _('Key name: %s').format(keyName) + ' · ' : '') + _('Stored in /etc/config/sota (mode 600) and never shown again in full.')),
			keyMsg,
			field(_('Device ID'), E('div', { 'class': 'sota-code sota-muted' }, set.hwid_hint || '—'),
				set.hwid_override ? _('Set by the hwid option in /etc/config/sota. Sent as X-HwID.') :
					_('Derived like the Linux client does, from /etc/sota/machine-id. Sent as X-HwID; each new ID may count as a device.')),
			field(_('API address'), E('div', { 'class': 'sota-code sota-muted' }, set.api || '—'),
				set.api_pinned ? _('Pinned (from a sota:// key or the api_base option); address discovery is off.') :
					_('Found automatically; the router switches to another Sota address when this one stops answering.')),
			field(_('Client release file'), brandBox,
				brand.present ? _('/etc/sota/brand.json, used to sign requests. Replace it when Sota ships a new Linux client.') :
					_('Signed requests need /etc/sota/brand.json. Create it with scripts/extract-brand.py from your own copy of the ' +
						'Sota Connect Linux client (.deb), then upload it here. It is stored with mode 600.')),
			brandMsg,
			set.key_set ? field('', E('div', {}, E('button', { 'class': 'sota-btn danger', 'click': ui.createHandlerFn(this, () => {
				if (!confirm(_('Disconnect and remove the access key from this router?')))
					return;
				return callForgetKey().then(() => { this.st.profile = null; this.st.locations = []; return this.pollNow(); })
					.then(() => this.renderSettings());
			}) }, _('Remove key and disconnect')))) : ''
		]);

		const netCard = E('section', { 'class': 'sota-card' }, [
			E('h3', { 'class': 'sota-h' }, _('Network')),
			field(_('Protocol'), select('protocol', [ [ 'auto', _('Auto') ], [ 'vless', 'VLESS (REALITY)' ], [ 'hysteria2', 'Hysteria2' ] ]),
				_('Auto tests every node of the location and keeps the first one that answers until another is a lot faster. ' +
					'Falls back to all nodes when the location has none of the chosen protocol')),
			field(_('TLS fingerprint'), select('fingerprint', [ [ '', _('As Sota sends it') ], [ 'chrome', 'Chrome' ], [ 'firefox', 'Firefox' ],
				[ 'safari', 'Safari' ], [ 'edge', 'Edge' ], [ 'ios', 'iOS' ], [ 'android', 'Android' ], [ 'random', _('Random') ] ]),
				_('The browser a VLESS (REALITY) connection looks like. Hysteria2 does not use it')),
			field(_('Remote DNS'), text('dns_remote', 'udp://1.1.1.1'), _('Resolves everything that goes through Sota. udp://, tcp://, tls:// or https://')),
			field(_('Direct DNS'), text('dns_direct', 'udp://77.88.8.8'), _('Resolves what bypasses the tunnel. Must be an IP address')),
			field(_('Proxy port'), text('mixed_port', '2080'), _('HTTP and SOCKS5 on 127.0.0.1, also used for list downloads')),
			field(_('Proxy on LAN'), select('listen_lan', [ [ '1', _('Also listen on %s').format(set.lan || 'LAN') ], [ '0', _('Router only') ] ])),
			field(_('Sota on other devices'), select('bypass_sota', [ [ '1', _('Let them bypass the router tunnel') ], [ '0', _('Route them through the tunnel too') ] ]),
				_('Let devices with their own Sota connection bypass the router tunnel, so their traffic is not tunnelled twice')),
			field(_('TUN stack'), select('tun_stack', [ [ 'gvisor', 'gvisor' ], [ 'mixed', 'mixed' ], [ 'system', 'system' ] ]),
				_('gvisor works with any firewall. mixed and system are lighter but need the firewall to accept input from sota-tun')),
			field(_('TUN MTU'), text('tun_mtu', '1500')),
			field(_('List storage'), select('rules_storage', [ [ 'tmpfs', _('RAM (lost on reboot, re-downloaded)') ], [ 'overlay', _('Flash (survives reboot)') ] ]),
				_('Flash writes are checked against free space first')),
			field(_('List updates'), select('rules_interval', [ [ '6', _('Every 6 hours') ], [ '12', _('Every 12 hours') ], [ '24', _('Daily') ], [ '168', _('Weekly') ] ])),
			field(_('Log level'), select('log_level', [ [ 'error', 'error' ], [ 'warn', 'warn' ], [ 'info', 'info' ], [ 'debug', 'debug' ] ])),
			s.podkop && s.podkop.installed ? field(_('podkop'), select('stop_podkop', [ [ '0', _('Leave it alone') ], [ '1', _('Stop it while Sota is on') ] ]),
				_('Only matters in full tunnel mode')) : ''
		]);
		const msg = E('span', { 'class': 'sota-muted' });
		netCard.appendChild(E('div', { 'class': 'sota-row', 'style': 'margin-top:16px' }, [
			E('button', { 'class': 'sota-btn primary', 'click': ui.createHandlerFn(this, () => {
				const values = {};
				netCard.querySelectorAll('[data-k]').forEach((el) => {
					if (String(set[el.dataset.k] || '') != el.value)
						values[el.dataset.k] = el.value;
				});
				if (!Object.keys(values).length) {
					msg.textContent = _('Nothing changed');
					return;
				}
				return callSettingsSet(values).then((r) => {
					msg.textContent = r && r.ok ? (r.restarted ? _('Saved, Sota restarted') : _('Saved')) : errorText(r && r.error);
					if (r && r.ok)
						return this.renderSettings().then(() => this.pollNow());
				});
			}) }, _('Save')),
			msg
		]));

		this.settingsBody.replaceChildren(keyCard, netCard);
	},

	renderFooter: function() {
		const s = this.st.status;
		this.root.querySelector('.sota-foot').textContent =
			'luci-app-sota ' + (s.version || '') + (s.singbox ? ' · sing-box ' + s.singbox : '');
	},

	handleSave: null,
	handleSaveApply: null,
	handleReset: null
});
