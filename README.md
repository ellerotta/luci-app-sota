# luci-app-sota

A LuCI app that connects an OpenWrt router to your own [Sota Connect](https://sotacdn.com) subscription.
Enter your access key, see your plan, pick a location and connect. Underneath it is a separate
sing-box instance with split tunnelling driven by Sota's own lists.

It is an interoperability client for your own paid account. It sends your access key and a stable
device id. It does not emulate the official app's device attestation.

![Desktop, light](docs/screenshots/desktop-light.png)

| Dark | Routing | Phone |
| --- | --- | --- |
| ![](docs/screenshots/desktop-dark.png) | ![](docs/screenshots/routing-light.png) | ![](docs/screenshots/phone-light.png) |

More in [docs/screenshots](docs/screenshots). The screenshots were taken in an OpenWrt 24.10 VM
against the mock API in `scripts/mock-api.py`, so the data in them is made up.

## Features

- **Connection card:** one button to connect or disconnect, the current location, session time, ping,
  the active node (VLESS or Hysteria2), plus the plan, paid-until date, traffic used and a link to
  manage the subscription. Warnings show up when the plan is about to end, has ended or the traffic
  limit is used up.
- **Locations:** a searchable grid with flags, latency to each location, favourites and bridges.
  One click switches.
- **Routing:** full tunnel or proxy server mode. Split tunnelling mirrors the official app: a master
  switch, "Selected in list: bypassing tunnel / through tunnel", Sota's own lists ("Russian services")
  with a switch each, and your own domains (a domain covers its subdomains). DNS follows the same split.
- **Logs:** Sota's and its sing-box's lines from logd, filterable.
- **Settings:** access key (masked, with a reveal toggle while typing), DNS servers, proxy port, TUN
  stack and MTU, list storage (RAM or flash, checked against free space) and the update interval.
- Works with the Bootstrap theme in light and dark and on phone screens. Styles are scoped to the
  page; no external assets.

## Modes

**Full tunnel** (default). A TUN interface (`sota-tun`) with `auto_route` and `auto_redirect` takes
all LAN and router traffic. Private ranges (RFC 1918, CGNAT, link-local, multicast) and Sota's node
addresses stay out of the tunnel. A fw4 drop-in
(`/usr/share/nftables.d/chain-pre/forward/30-sota.nft`) lets forwarded LAN traffic into `sota-tun`;
it matches nothing while the interface doesn't exist and takes effect on the next firewall reload.

**Proxy server.** Nothing is rerouted. sing-box listens for HTTP and SOCKS5 on `127.0.0.1:2080`
and, unless switched off, on the LAN address. Point a browser, an app or another router service at it.

In both modes the proxy on `127.0.0.1` is also used to download Sota's lists when a direct download
fails.

## podkop

Full tunnel and [podkop](https://github.com/itdoginfo/podkop) both want to own the router's routing,
so they cannot run at the same time. If podkop is installed and enabled or running, the page says so
and offers to disable it, to stop it only while Sota is connected (`stop_podkop`), or to switch to
proxy server mode. Sota never edits podkop's config or nft rules and runs its own sing-box
(`/etc/init.d/sota`), independent of `/etc/init.d/sing-box`.

## Install

Requires OpenWrt 24.10 or newer with sing-box 1.12.

```sh
opkg update
opkg install sing-box curl kmod-tun rpcd-mod-ucode ucode-mod-fs ucode-mod-uci
opkg install /tmp/luci-app-sota_*_all.ipk
```

Then open **Services → Sota**. The package's postinst reloads rpcd and clears the LuCI cache.
For full tunnel with LAN clients, reload the firewall once after installing (`/etc/init.d/firewall reload`)
so the fw4 drop-in is loaded.

## Build

- **Without the SDK:** `./build-ipk.sh` writes `dist/luci-app-sota_<version>-r<release>-<sha>_all.ipk`.
  The version comes from `PKG_VERSION`/`PKG_RELEASE` in the Makefile plus the short git sha
  (`-dirty` with uncommitted changes). It uses GNU ar when available, otherwise a gzipped tar like
  OpenWrt's own `ipkg-build`; opkg installs both.
- **In a feed:** copy the directory to `feeds/luci/applications/luci-app-sota` and build it as any
  LuCI app (`luci.mk`).

## How it works

- `/usr/share/rpcd/ucode/sota.uc` exposes the ubus object `sota` (ACL `luci-app-sota`): `status`,
  `profile`, `locations`, `connect`, `disconnect`, `ping`, `test_delay`, `select`, `rulesets`,
  `rulesets_update`, `logs`, `settings_get`, `settings_set`, `set_key`, `forget_key`, `podkop_disable`.
- `/usr/share/sota/core.uc` talks to the API with curl (`X-Access-Key` and `X-HwID`, short timeouts),
  keeps the server config in `/etc/sota/session.json` (mode 600) so the router reconnects after a
  reboot without the API, and maps errors to clear messages.
- `/usr/share/sota/adapt.uc` turns the server's sing-box config (written for Sota's 1.14 fork) into
  one the installed sing-box accepts: it keeps the VLESS/REALITY and Hysteria2 outbounds and the
  urltest group, drops fields the installed version doesn't know (such as `user_agent`), maps the
  `qq` uTLS fingerprint to `chrome`, and builds our own inbounds, DNS, routing and a clash API on
  `127.0.0.1` with a random secret. Every config passes `sing-box check` before it replaces the
  running one; on failure the old config stays and the error is shown.
- `/etc/init.d/sota` runs `sing-box run -c /var/etc/sota/config.json -D /var/lib/sota` under procd
  (through the `/usr/libexec/sota/sota-box` symlink, so logs are tagged `sota-box` and podkop's
  `pgrep sing-box` doesn't see it), with respawn and logging to logd. A second procd instance
  refreshes Sota's lists on the configured interval.
- The access key lives in `/etc/config/sota` (mode 600) and is never logged or sent to the browser.
  The device id (`X-HwID`) is generated once and kept in the same file.

## Request signing hook

Sota's v2 API expects a signed device identity on top of the access key. This package does not
implement it. If an executable `/usr/libexec/sota/sign` exists, it is called before every request:

- stdin: `{"method": "GET", "path": "/api/v2/public/…", "body": null | "…", "hwid": "…", "request_id": "…"}`
- stdout: `{"headers": {"Name": "value", …}, "body": "…"?, "body_base64": "…"?}`

The headers are added to the request; a returned `body` (or `body_base64` for binary) replaces the
request body. A non-zero exit or invalid JSON aborts the request with "Device identity not set up".

If a response carries an `NL-Seal-*` header (or a `…seal…` content type) and an executable
`/usr/libexec/sota/open` exists, the raw body is piped to it with `SOTA_REQUEST_ID`, `SOTA_STATUS` and
`SOTA_HEADERS_FILE` (the response headers) in the environment; its stdout is parsed as the JSON
response.

## Development

- `ucode tests/adapt_test.uc` runs the adapter tests on fixtures with placeholder credentials. With
  sing-box in `PATH` every generated config is also checked by `sing-box check`. Run it on OpenWrt
  or anywhere with ucode.
- `scripts/mock-api.py` serves made-up v2 responses (profile, list, connect, rule sets). Point a
  router at it with `uci set sota.main.api_base='http://HOST:18080'`.
- `scripts/probe.sh KEY HWID` prints the shapes of the real v2 responses with values removed.

## Licence

MIT
