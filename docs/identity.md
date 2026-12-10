# Sota v2 request signing (Linux client)

This describes how the official Sota Connect Linux client (`libninelives.so` 0.1.14,
release `sota-1.9.8-4274`) authenticates calls to `/api/v2/public/*`, and how
luci-app-sota does the same. It was worked out by running the client library
against a local mock server. No secrets appear here.

## Summary

The Linux release does **not** enrol a device identity: its baked configuration has
`install_identity: false`, `request_signing: true` and `seal_offer: false`. The
`/identity/register`, `challenge` and `attest` routes, the `X-NL-*` headers and
`NL-SEAL-1` are only used by releases with `install_identity: true` (mobile and
desktop builds with hardware attestation). A Linux install is therefore just:

1. a device id (`X-HwID`),
2. an HMAC request signature (`X-Timestamp`, `X-Signature`),
3. AES-256-GCM decryption of responses that carry `x-content-encryption`.

The server counts the router as a device by its `X-HwID`, like any Linux install.
There is no registration call and no device label is sent.

## Headers on every signed request

| Header | Value |
|---|---|
| `X-Access-Key` | the user's access key |
| `X-HwID` | device id, see below |
| `X-Timestamp` | Unix time in seconds |
| `X-Signature` | `base64(HMAC-SHA256(secret, canonical))`, standard base64 with padding |

`canonical` is

```
METHOD ":" PATH ":" BODY ":" TIMESTAMP
```

- `METHOD` is upper case (`GET`, `POST`).
- `PATH` is the request target as sent, including `?query` when present
  (`/api/v2/public/connection/connect?gate_id=13`). Query values are
  percent-encoded (`%20` for a space).
- `BODY` is the exact request body bytes, empty for GET.
- `TIMESTAMP` is the same string as `X-Timestamp`.

Example: `GET:/api/v2/public/connection/list::1796918874`.

`secret` is the release's request-signing secret (the `autograph` field of the
client's baked configuration). It is the same for every install of a release; it is
not derived from the device or the account. The access key and device id are not
part of the signature.

The client signs only these routes (any `/api/vN` prefix):

- `/public/subscription/profile`
- `/public/connection/list`
- `/public/connection/connect`
- `/public/connection/disconnect`

Without a valid signature the API answers `400 {"code":"SIGNATURE_INVALID"}`.
The key is checked before the signature, so a wrong key still gives `401`.

## Device id

`X-HwID` is `hex(sha256(machine_id))`, where `machine_id` is the trimmed content of
`/etc/machine-id`, else `/var/lib/dbus/machine-id`. OpenWrt has neither, so
`sota-nl hwid` creates a random 32-hex-digit `/etc/sota/machine-id` once and hashes
that. The result is a 64-character lower-case hex string, the same shape the Linux
client sends.

## Encrypted responses

Signed routes answer `Content-Type: application/octet-stream` with
`x-content-encryption: aes-256-gcm`. The body is

```
nonce (12 bytes) || ciphertext || tag (16 bytes)
```

encrypted with AES-256-GCM, no associated data, under the release's response key
(`response_key`, 32 bytes, base64 in the configuration). The plaintext is the usual
JSON envelope, e.g. `{"response":{"data_limit":...,"name":...}}`.

## Where the secrets come from

Both values are part of an encrypted configuration inside `libninelives.so`.
`scripts/extract-brand.py` reads the user's own `.deb` (or the bare `.so`) and
writes `brand.json`:

```
{"release_id": "...", "autograph": "...", "response_key": "...", ...}
```

Install it on the router as `/etc/sota/brand.json`, mode 600. The repository and
packages never contain these values. Passing `--actualizer sota-actualizer` (or its
`.ipk`) also adds the API discovery settings, see [actualizer.md](actualizer.md).
Values are merged into an existing output file.

The configuration is decrypted as follows, which is what the script does:

- key: XOR of ten 32-byte arrays in `.rodata` (five functions each XOR two of
  them into a zeroed key);
- cipher: XChaCha20-Poly1305 with a 24-byte nonce stored in `.rodata`;
- ciphertext: six `.rodata` fragments concatenated, last 16 bytes are the tag;
- associated data: `"nl-brand-v1|" || 32 bytes stored just before the key arrays
  || "|" || library version` (`0.1.14`).

Releases ship a new configuration, so `brand.json` must be extracted again when the
client's `release_id` changes and the API starts answering `SIGNATURE_INVALID`.

## Hook implementation

`nl/` builds `sota-nl`, a static binary installed as `/usr/libexec/sota/sign`,
`/usr/libexec/sota/open` and `/usr/libexec/sota/actualize` (it dispatches on its
name):

- `sign`: stdin `{"method","path","body",...}`, stdout
  `{"headers":{"X-Timestamp":...,"X-Signature":...}}`, or `{"headers":{}}` for
  routes the client leaves unsigned. `SOTA_TIME_OFFSET` (seconds) corrects a
  skewed clock.
- `open`: stdin raw body, `SOTA_HEADERS_FILE` raw response headers; decrypts
  `x-content-encryption: aes-256-gcm` bodies and passes others through.
- `hwid`: prints the device id described above.
- `actualize`: finds the current API base, see [actualizer.md](actualizer.md).

`SOTA_BRAND` overrides the brand file path. Build with `make -C nl` (linux arm v7,
arm64, amd64, mipsle); `make -C nl test` runs the tests, whose canonical strings were
recorded from the library and whose signatures use a made-up secret.

## Not used by the Linux release

For completeness, releases with `install_identity: true` first `POST
/api/v1/public/identity/challenge` with `{"v":1,"brand":"sota"}` and the access key,
then register and attest a P-256 or Ed25519 key, and sign with `X-NL-Install`,
`X-NL-Time`, `X-NL-Nonce`, `X-NL-Sig`, `X-NL-PoP`, `X-NL-Release-Sig` and
`X-NL-Flags`. Doing that from a router would mean presenting attestation the router
cannot produce, so luci-app-sota does not implement it.
