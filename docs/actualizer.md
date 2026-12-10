# API discovery (sota-actualizer)

ISPs block Sota's API hosts from time to time. The official router package ships
`sota-actualizer`, which finds a host that still works. This describes what it does
(version 0.7.20, aarch64 Go binary, worked out by disassembling its `main` package and
running it under qemu) and how `sota-nl actualize` does the same. No secrets appear here.

## Summary

1. Fetch a PNG ("relay image") from a list of relays.
2. Pull a JSON message out of the image's pixel LSBs, XORed with a 32-byte key.
3. The message lists API hosts. Probe `https://<host>/heartbeat` on each.
4. The first host in message order that answers `200` is the API base.

There is no DNS TXT lookup, no DoH and no signature check. The `LookupTXT` and
`chacha20poly1305` strings in the binary come from Go's `net` and `crypto/tls` packages,
which `main` never calls for discovery. Name resolution is the system resolver.

## Relays

Relays are tried one at a time in this order, skipping duplicates:

1. `https://<current API host><relay_path>`, where the current host comes from
   `--current-api-url` (the `https://` or `http://` prefix and anything after the first
   `/` are removed);
2. `https://<host><relay_path>` for each host in the cache file;
3. `https://<host><relay_path>` for each built-in relay host;
4. each mirror URL in the cache file;
5. each built-in mirror URL (public object storage: GitHub raw, Google Cloud Storage,
   Yandex Object Storage, VK Cloud).

`relay_path` is a fixed `/api/v1/public/storage/<name>.png` path. The API hosts serve
the relay image there as well. Every request is a plain `GET` with
`Connection: close` and Go's default `User-Agent: Go-http-client/1.1`. Redirects are
followed and TLS 1.2 is the minimum. A relay gets 8 s, its body is read up to 8 MiB,
and anything but `200` counts as a failure. The first relay whose image decodes into a
valid message wins. The whole run is limited to 90 s.

## Image format

The PNG is decoded and drawn onto a non-premultiplied RGBA canvas. Then the R, G and B
bytes of each pixel, row by row, form a channel sequence `c[0..]`. Alpha is skipped.

- `n` = big-endian 32-bit integer from the LSBs of `c[0..31]`, MSB first;
- the message is `n` bytes and needs `8n <= len(c) - 32`, otherwise "image does not
  contain full message";
- message bit `i` (MSB first within each byte) = `(c[32 + i] & 1) XOR keybit(i mod 8·len(key))`,
  where `keybit(j)` is bit `7 - j mod 8` of `key[j / 8]` (the key repeats).

The message is JSON:

```
{"domains":[{"host":"…"},…],
 "mirrors":[{"type":"image","url":"https://…"},…],
 "rule_sets":{…}, …}
```

Hosts are trimmed and lower-cased. Hosts that are empty or contain any of `/ ?#@` are
dropped. A message with no usable host is rejected ("payload has no domains").

## Choosing the host

Every host gets a `GET https://<host>/heartbeat` with a 3 s timeout and a 1 KiB body
limit. `200` means alive. The first alive host in message order becomes the API base.
If none answers, the run fails with "no payload domain is reachable".

## Output and cache

The official tool prints `{"api_url":"https://<host>","domains":[…],"fetched_at":<unix>}`
and, with `--cache FILE`, writes `{"mirrors":[urls…],"domains":[hosts…]}` (mode 600).
In both, `domains` lists the chosen host first and the rest in message order. The
cache feeds steps 2 and 4 of the next run, so discovery keeps working after the
built-in relays die.

## Built-in values and their extraction

The built-in relay hosts, mirrors, relay path and stego key sit in the binary's
`.data` section as five consecutive package variables: a 32-byte mask `A`, the
obfuscated key `B`, the path, the host list and the mirror list. Each string and `B`
is XORed with `K[i] = A[i] XOR (i + 0x5a)`, repeated. The stego key is `B XOR K`.

`scripts/extract-brand.py --actualizer sota-actualizer` (or the `.ipk`) finds these
variables by shape, derives the constant from the path's leading `/`, and adds them to
`brand.json`:

```
"actualizer": {"stego_key": "<base64>", "relay_path": "…", "relay_domains": […], "mirrors": […]}
```

These values come from the user's own copy of the tool and are never committed.

## sota-nl actualize

`/usr/libexec/sota/actualize [CURRENT_API_URL]` (a link to `sota-nl`) runs the steps
above with the values from `/etc/sota/brand.json` and prints one JSON line:

```
{"api":"https://<host>","from":"<relay URL that supplied the list>","checked":<unix>,
 "hosts":["https://<host>",…]}
```

`hosts` has the same order as the official tool's `domains`. On failure it exits 1
and prints `sota-nl: <reason>` on stderr. The cache lives in
`/etc/sota/actualizer.json` (`SOTA_ACTUALIZER_CACHE` overrides it) and is rewritten
only when it changes. HTTP goes through `curl`, which the package already needs, so
`sota-nl` carries no TLS stack. Heartbeats run in parallel, which picks the same host
as the official tool's one-at-a-time probing.

luci-app-sota calls it when the API is unreachable (at most every 5 minutes, then
retries the request) and every 6 hours. It stores `api` in `/etc/sota/api-url` and
logs `The SOTA API moved from X to Y`. A key written as `sota://<key>?api=https://<addr>`
pins the address and turns discovery off.

## Not used: the Linux client's variant

The desktop library's brand configuration has an `actualization` section for a
different scheme. It uses its own relay image and mask, TXT record domains with DoH
and UDP resolvers, and P-256 verification keys, and its image carries a base64 blob
rather than plain JSON. luci-app-sota implements the router tool's scheme above.
