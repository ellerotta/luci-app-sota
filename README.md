# luci-app-sota

A LuCI app that connects an OpenWrt router to your own [Sota Connect](https://sotacdn.com) subscription.
Enter your access key, see your subscription, pick a location and connect. Underneath it is a separate
sing-box instance with split tunnelling driven by Sota's own lists.

It is an interoperability client for your own paid account. It authenticates the way the official
Linux client does (access key, device id, request signature; see [docs/identity.md](docs/identity.md)),
using secrets you extract from your own copy of that client. It does not emulate the hardware
attestation of the mobile and desktop apps.

![Desktop, light](docs/screenshots/desktop-light.png)

| Dark | Routing | Settings | Phone |
| --- | --- | --- | --- |
| ![](docs/screenshots/desktop-dark.png) | ![](docs/screenshots/routing-light.png) | ![](docs/screenshots/settings-light.png) | ![](docs/screenshots/phone-light.png) |

More in [docs/screenshots](docs/screenshots). The screenshots were taken in an OpenWrt 24.10 VM
against the mock API in `scripts/mock-api.py`, so the data in them is made up.

## Step-by-step setup

You need a router running OpenWrt 24.10 or newer, a computer on the same network, your Sota
access key, and your own copies of the official Sota Connect Linux client (`.deb`) and the
Sota router tool (`sota-actualizer`). Commands below go into a terminal: Terminal on macOS,
any terminal on Linux, PowerShell on Windows 10/11 (it has `ssh` and `scp` built in).
`192.168.1.1` stands for your router's address.

1. **Check the router.** Log in and look at the version and architecture:

   ```sh
   ssh root@192.168.1.1
   cat /etc/openwrt_release | grep DISTRIB_RELEASE
   opkg print-architecture
   ```

   The first command asks for the router's password (the one you use in LuCI); the first time it
   also asks you to confirm the host key, answer `yes`. You should see something like
   `DISTRIB_RELEASE='24.10.2'` and a list such as `arch all 1`, `arch noarch 1`,
   `arch arm_cortex-a15_neon-vfpv4 10`. The last, most specific name is your architecture.
   Type `exit` to leave the router.

2. **Download the packages** from the [latest release](https://github.com/ellerotta/luci-app-sota/releases):
   `luci-app-sota_<version>_all.ipk`, the `sota-nl_<version>_<your architecture>.ipk` from step 1,
   and `SHA256SUMS`. On OpenWrt 25.12 and newer take the `.apk` files instead:
   `luci-app-sota-<version>.apk` and `sota-nl-<version>_<your architecture>.apk`. In the download
   folder, check them:

   ```sh
   sha256sum -c SHA256SUMS --ignore-missing
   ```

   Each downloaded file should print `OK` (on macOS use `shasum -a 256 -c SHA256SUMS`). With the
   [GitHub CLI](https://cli.github.com) you can also check that GitHub built them:
   `gh attestation verify luci-app-sota_<version>_all.ipk -R ellerotta/luci-app-sota` should end
   with "Verification succeeded".

3. **Copy them to the router:**

   ```sh
   scp -O luci-app-sota_*_all.ipk sota-nl_*.ipk root@192.168.1.1:/tmp/
   ```

   `-O` matters: many OpenWrt builds have no SFTP server, and without it `scp` fails with
   "subsystem request failed". Instead of `scp` you can upload each file in LuCI under
   System → Software → Upload Package.

4. **Install.** Log in again (`ssh root@192.168.1.1`) and run:

   ```sh
   opkg update
   opkg install /tmp/sota-nl_*.ipk /tmp/luci-app-sota_*.ipk
   ```

   `opkg update` fetches the package lists so opkg can pull in the dependencies (sing-box, curl,
   kmod-tun and a few ucode modules); you can skip it if they are already installed. You should
   see "Configuring sota-nl." and "Configuring luci-app-sota." at the end.

   On OpenWrt 25.12 and newer (apk instead of opkg; the packages are unsigned):

   ```sh
   apk update
   apk add --allow-untrusted /tmp/sota-nl-*.apk /tmp/luci-app-sota-*.apk
   ```

5. **Stop podkop or any other sing-box setup** if the router runs one. Full tunnel mode needs to
   own the router's routing. The Sota page offers to do this for you; by hand:

   ```sh
   /etc/init.d/podkop stop; /etc/init.d/podkop disable
   /etc/init.d/sing-box stop; /etc/init.d/sing-box disable
   ```

6. **Make `brand.json` on your computer.** It holds the values the router needs to talk to Sota's
   API like the official client does, taken from your copy of that client. You need Python 3
   (macOS and Linux usually have it; on Windows install it from
   [python.org](https://www.python.org/downloads/) and tick "Add python.exe to PATH"). Download
   [`scripts/extract-brand.py`](scripts/extract-brand.py), put it next to the client `.deb` and the
   `sota-actualizer` file (or its `.ipk`), and run:

   ```sh
   python3 extract-brand.py sota-connect-linux-x64.deb --actualizer sota-actualizer -o brand.json
   ```

   On Windows type `python` instead of `python3`. Use your own file names. It prints the release
   it found and writes `brand.json`. Keep that file private: it is specific to the client release,
   not to you, but it isn't meant to be shared.

7. **Upload `brand.json`.** Open LuCI, go to Services → Sota → Settings and use
   "Upload brand.json…" under Client release file. It should then show "Release …" with the
   client's release name.

8. **Enter your access key.** In the Sota app it is under Profile → Access key. Paste it on the
   Sota page and press Continue. You should see your subscription (paid until, traffic) appear.
   A `sota://<key>?api=https://<address>` link works too and pins the API address.

9. **Pick a location and connect.** Open the Locations tab and click a location. The big button
   turns yellow and the status reads "Connected". Check your address on
   [ip.accessly.app](https://ip.accessly.app) or any what's-my-IP site: it should no longer be
   your home address.

10. **If something goes wrong**
    - *Device identity not set up* or *Client release file missing*: `brand.json` isn't installed;
      repeat steps 6 and 7.
    - *Client release outdated*: Sota released a new client. Download the newest Linux client,
      repeat steps 6 and 7.
    - *No Sota address answered*: the router couldn't reach any Sota API address. It looks for a
      new one by itself; try again after a minute. Check that the router itself has internet.
    - *The tunnel stops after a few seconds*: Sota gives up after three crashes in a row and
      restores normal routing. The reason is on the Logs tab, or run `logread | grep sota` on the
      router.
    - **Uninstall or go back:** run `opkg remove luci-app-sota sota-nl` (on 25.12
      `apk del luci-app-sota sota-nl`) on the router. If you used
      podkop, turn it back on with `/etc/init.d/podkop enable; /etc/init.d/podkop start`.

## Features

- **Connection card:** one button to connect or disconnect, the current location, session time, ping,
  the active node (VLESS or Hysteria2), plus the paid-until date, traffic used and a link to
  manage the subscription. Warnings show up when the subscription is about to end, has ended or the traffic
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
Where the kernel can't do `auto_redirect`, LAN TCP and UDP (IPv4) go to a tproxy inbound instead,
through Sota's own nftables table `ip sota` and a fwmark rule (`kmod-nft-tproxy`, `kmod-nft-socket`
and `kmod-nft-fib` needed, checked before use; fw4 is not); router traffic, IPv6 and anything
else stay on the TUN.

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

Requires OpenWrt 24.10 or newer with sing-box 1.12 or 1.13.

```sh
opkg update
opkg install sing-box curl kmod-tun rpcd-mod-ucode ucode-mod-fs ucode-mod-uci
opkg install /tmp/sota-nl_*_<your arch>.ipk /tmp/luci-app-sota_*_all.ipk
```

On 25.12 and newer:

```sh
apk update
apk add sing-box curl kmod-tun rpcd-mod-ucode ucode-mod-fs ucode-mod-uci
apk add --allow-untrusted /tmp/sota-nl-*_<your arch>.apk /tmp/luci-app-sota-*.apk
```

`opkg print-architecture` (on 25.12 `cat /etc/apk/arch`) shows the router's architecture (an
armv7 router may report `arm_cortex-a15_neon-vfpv4`). Then open **Services → Sota**, upload `brand.json` under
Settings → Client release file and enter the access key. The package's postinst reloads rpcd and clears the LuCI cache.
For full tunnel with LAN clients, reload the firewall once after installing (`/etc/init.d/firewall reload`)
so the fw4 drop-in is loaded.

## Builds

GitHub Actions builds every push to `main`, every pull request and every `v*` tag
([workflow](.github/workflows/build.yml)): Go and adapter tests (with ucode as shipped in
OpenWrt 24.10 and sing-box 1.12 and 1.13 for schema checks), then the LuCI package and the five
sota-nl packages as .ipk (24.10) and .apk (25.12), and `SHA256SUMS`.

- Every run keeps the packages as the `packages` artifact on its
  [Actions](https://github.com/ellerotta/luci-app-sota/actions) page; `v*` tags also become a
  [release](https://github.com/ellerotta/luci-app-sota/releases).
- Builds from `main` and tags carry a signed build-provenance attestation. Check a download with

  ```sh
  gh attestation verify luci-app-sota_<version>_all.ipk -R ellerotta/luci-app-sota
  sha256sum -c SHA256SUMS --ignore-missing
  ```

## Build

- **Without the SDK:** `./build-ipk.sh` writes `dist/luci-app-sota_<version>-r<release>-<count>.<sha>_all.ipk`
  and `dist/sota-nl_<same version>_<arch>.ipk` for arm_cortex-a15_neon-vfpv4, arm_cortex-a7_neon-vfpv4,
  aarch64_generic, x86_64 and mipsel_24kc (Go is needed; `SOTA_NL_ARCHES` picks a subset).
  The version comes from `PKG_VERSION`/`PKG_RELEASE` in the Makefile plus the commit count and short git sha (so opkg sees upgrades as newer)
  (`-dirty` with uncommitted changes). It uses GNU ar when available, otherwise a gzipped tar like
  OpenWrt's own `ipkg-build`; opkg installs both.
- **For 25.12 without the SDK:** `APK=<apk-tools 3> ./build-apk.sh` writes
  `dist/luci-app-sota-<version>_p<count>-r<release>.apk` and
  `dist/sota-nl-<same version>_<arch>.apk` for the same architectures (Linux only; any apk-tools 3
  binary does, e.g. `staging_dir/host/bin/apk` of a 25.12 image builder). The packages are unsigned.
- **In a feed:** copy the directory to `feeds/luci/applications/luci-app-sota` and build it as any
  LuCI app (`luci.mk`). It depends on `sota-nl`, which the feed doesn't have; install the
  `sota-nl` ipk from `build-ipk.sh` alongside it.

## How it works

- `/usr/share/rpcd/ucode/sota.uc` exposes the ubus object `sota` (ACL `luci-app-sota`): `status`,
  `profile`, `locations`, `connect`, `disconnect`, `ping`, `test_delay`, `select`, `rulesets`,
  `rulesets_update`, `logs`, `settings_get`, `settings_set`, `set_key`, `forget_key`, `podkop_disable`.
- API address: a `sota://<key>?api=https://<addr>` key pins the address. Otherwise the router tries
  the address in `/etc/sota/api-url` and then lteswag.com, sotacdn.net and sotacdn.com (lteswag.com
  also by its baked-in IP), and asks `/usr/libexec/sota/actualize` (from sota-nl, needs the `actualizer` section of
  `brand.json`) for a new address when none answers (at most every 5 minutes, in the background
  from the web page) and every 6 hours. Its answer is kept in `/etc/sota/api-url` and
  `/etc/sota/api-hosts.json`. Sota's rule-set URLs are rewritten
  to the address that works.
- Full tunnel uses `auto_redirect` where the kernel supports it; `sota-run` notices when it doesn't
  (`/etc/sota/no-auto-redirect`), switches to `auto_route` and keeps going. LAN traffic then skips
  the TUN's userspace stack: if `nft -c` accepts the rules, a `tproxy` inbound on `127.0.0.1:29091`
  (`tproxy_port`) takes it, through the table `ip sota` (`/var/etc/sota/tproxy.nft`), the rule
  `fwmark 0x8000000/0x8000000 lookup 216` at priority 2080 and `local default dev lo` in table 216.
  They are set up before each sing-box start, put back by an iface hotplug script after netifd
  restarts, and removed when the service stops. The LAN device is `lan_device` if set, else
  netifd's `lan`, else `br-lan`, else the device with the LAN address.
  `uci set sota.main.lan_tproxy=0` keeps LAN traffic
  on the TUN. Before each start `sota-run` stops any sing-box still running with Sota's config,
  and on stop it gives sing-box 12 s before killing it. After three crashes in a row (a run under
  10 s, or one that failed within a minute) `sota-run` gives up, records why
  and disables Sota, so the router falls back to its normal routing. The default TUN stack is
  gvisor, which doesn't depend on the firewall accepting input from `sota-tun`.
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

## Request signing

Sota's v2 API wants each request signed with the Linux client's per-release secret and answers
with AES-256-GCM encrypted bodies. [docs/identity.md](docs/identity.md) describes the protocol.

- The `sota-nl` package (Go, built from `nl/`) installs `/usr/bin/sota-nl` and the hooks
  `/usr/libexec/sota/sign` and `/usr/libexec/sota/open`. `sota-nl hwid` gives the device id
  (sha256 of `/etc/sota/machine-id`, created once); a UCI `hwid` option overrides it.
- The secrets live in `/etc/sota/brand.json` (mode 600). Create it with
  `scripts/extract-brand.py` from your own Sota Connect Linux client `.deb` and upload it in
  Settings → Client release file. Neither the repository nor the packages contain them.
- When Sota ships a new client release the API answers `SIGNATURE_INVALID`; the page then says the
  client release is outdated, and a freshly extracted `brand.json` fixes it.

### API address discovery

Sota moves its API between domains, and some ISPs block some of them. Like Sota's own router tool
(`sota-actualizer`), the router finds the current address by itself:

- Extract `brand.json` with the actualizer section:
  `scripts/extract-brand.py <client.deb|libninelives.so> --actualizer <sota-actualizer|.ipk> -o brand.json`
  ([docs/actualizer.md](docs/actualizer.md) explains it).
- When no known address answers, `/usr/libexec/sota/actualize` (sota-nl) fetches the current list,
  at most every 5 minutes, and once every 6 hours anyway. The working address goes to
  `/etc/sota/api-url`, all of them to `/etc/sota/api-hosts.json`, and the log says
  "The SOTA API moved from X to Y". Without the actualizer section the router keeps to the
  built-in lteswag.com → sotacdn.net → sotacdn.com list.
- An access key written as `sota://<key>?api=https://<address>` (in the setup or in Settings)
  pins the API address and turns discovery off. Removing the pin: replace the key with a plain one
  and `uci delete sota.main.api_base`.

Hook contract, for other implementations:

- `sign`: stdin `{"method", "path", "body", "hwid", "request_id"}`, stdout
  `{"headers": {...}, "body"?: "...", "body_base64"?: "..."}`. Headers are added to the request; a
  returned body replaces it. A non-zero exit aborts the request.
- `open`: called for responses with `x-content-encryption` (or an `NL-Seal-*` header). stdin is the raw
  body; `SOTA_REQUEST_ID`, `SOTA_STATUS` and `SOTA_HEADERS_FILE` (raw response headers) are in the
  environment; stdout is parsed as the JSON response.

## Development

- `ucode tests/adapt_test.uc` runs the adapter tests on fixtures with placeholder credentials. With
  sing-box in `PATH` every generated config is also checked by `sing-box check`. Run it on OpenWrt
  or anywhere with ucode.
- `scripts/mock-api.py` serves made-up v2 responses in the real shapes, with the same HMAC check and
  AES-256-GCM sealing as the real API (needs python3-cryptography). `--print-brand` prints the
  matching `brand.json`. Point a router at it with `uci set sota.main.api_base='http://HOST:18080'`.
- `scripts/probe.sh KEY HWID` prints the shapes of the real v2 responses with values removed.

## Licence

MIT
