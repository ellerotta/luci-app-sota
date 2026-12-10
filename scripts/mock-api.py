#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""
A stand-in for the Sota v2 API, for development and the QEMU end-to-end run.
Serves the same response shapes as the real API with made-up data.

Point the router at it with:  uci set sota.main.api_base='http://<host>:18080'

Environment:
  MOCK_PORT          listen port (default 18080), binds 127.0.0.1 unless MOCK_BIND is set
  MOCK_KEY           the access key it accepts (default sota-demo-key-0001)
  MOCK_AUTOGRAPH     request-signing secret it checks X-Signature against (made up)
  MOCK_RESPONSE_KEY  base64 AES-256-GCM key it encrypts signed responses with (made up)
  MOCK_RULES_DIR     directory with ru/geoip.srs and ru/geosite.srs to serve
  MOCK_NODE_HOST     address the handed-out config points at (default 10.0.2.2)
  MOCK_NODE_PORT     port of a sing-box test server (default 24443)
  MOCK_UUID, MOCK_PASSWORD, MOCK_REALITY_PUBKEY, MOCK_SHORT_ID, MOCK_SNI
                     credentials of that test server (placeholders by default)

Signed routes (profile, list, connect) behave like the real v2 API described
in docs/identity.md: a valid key is checked first (401 otherwise), then
X-Timestamp/X-Signature (400 SIGNATURE_INVALID), and the answer is a
{"response": ...} envelope encrypted with AES-256-GCM (needs python3-cryptography).
`mock-api.py --print-brand` prints the matching brand.json for the router.

Special keys: sota-demo-expired (402), sota-demo-limit (device_limit),
sota-demo-skew (clock_skew); anything else that isn't MOCK_KEY gets 401.
"""

import base64
import hashlib
import hmac
import json
import os
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs

PORT = int(os.environ.get("MOCK_PORT", "18080"))
BIND = os.environ.get("MOCK_BIND", "127.0.0.1")
KEY = os.environ.get("MOCK_KEY", "sota-demo-key-0001")
RULES_DIR = os.environ.get("MOCK_RULES_DIR", "")
NODE = os.environ.get("MOCK_NODE_HOST", "10.0.2.2")
NODE_PORT = int(os.environ.get("MOCK_NODE_PORT", "24443"))
PREFIX = "/api/v2/public"
AUTOGRAPH = os.environ.get("MOCK_AUTOGRAPH", "mock-autograph-not-a-real-secret")
RESPONSE_KEY = os.environ.get("MOCK_RESPONSE_KEY", base64.b64encode(hashlib.sha256(b"mock-response-key").digest()).decode())
SIGNED = {PREFIX + "/subscription/profile", PREFIX + "/connection/list", PREFIX + "/connection/connect"}


def seal(obj):
    from cryptography.hazmat.primitives.ciphers.aead import AESGCM
    nonce = os.urandom(12)
    return nonce + AESGCM(base64.b64decode(RESPONSE_KEY)).encrypt(nonce, json.dumps(obj, ensure_ascii=False).encode(), None)

LOCATIONS = [
    (8, "BST", "Лучший сервер", "🚀", False, True, ["de-fra-01", "nl-ams-01", "se-sto-01"]),
    (10, "NL", "Нидерланды", "🇳🇱", True, False, ["nl-ams-01", "nl-ams-02"]),
    (2, "DE", "Германия", "🇩🇪", True, False, ["de-fra-01", "de-fra-02"]),
    (11, "SE", "Швеция", "🇸🇪", True, False, ["se-sto-01"]),
    (12, "FI", "Финляндия", "🇫🇮", False, False, ["fi-hel-01"]),
    (13, "LV", "Латвия", "🇱🇻", False, False, ["lv-rig-01"]),
    (91, "PL", "Польша", "🇵🇱", False, False, ["pl-war-01"]),
    (127, "AT", "Австрия", "🇦🇹", False, False, ["at-vie-01"]),
    (19, "CH", "Швейцария", "🇨🇭", False, False, ["ch-zur-01"]),
    (125, "FR", "Франция", "🇫🇷", False, False, ["fr-par-01"]),
    (130, "ES", "Испания", "🇪🇸", False, False, ["es-bcn-01"]),
    (3, "UK", "Великобритания", "🇬🇧", False, False, ["uk-lon-01"]),
    (4, "US", "США", "🇺🇸", False, False, ["us-nyc-01", "us-chi-01"]),
    (6, "JP", "Япония", "🇯🇵", False, False, ["jp-tyo-01"]),
    (177, "SG", "Сингапур", "🇸🇬", False, False, ["sg-sin-01"]),
    (22, "TR", "Турция", "🇹🇷", False, False, ["tr-ist-01"]),
    (124, "KZ", "Казахстан", "🇰🇿", False, False, ["kz-ast-01"]),
    (14, "RU", "Россия", "🇷🇺", False, False, ["ru-spb-01"]),
    (57, "BRRUFI", "Мост (Россия → Финляндия)", "🇪🇺", False, True, ["bridge-ru-fi-01"]),
]


def location_list():
    out = []
    for n, (lid, short, name, emoji, best, hide, gws) in enumerate(LOCATIONS):
        out.append({
            "id": lid, "name": name, "shortname": short,
            "icon_url": f"http://{BIND}:{PORT}/static/{short.lower()}.svg",
            "is_best": best, "emoji": emoji, "hide_gateways": hide, "meta": {},
            "gateways": [{"name": g, "address": f"198.51.100.{(n * 7 + i) % 250 + 1}"} for i, g in enumerate(gws)],
        })
    return out


def connect_config(gate_id):
    """A config in the style of Sota's sing-box fork, including the fields
    the router's sing-box 1.12 doesn't know, so the adapter is exercised."""
    sni = os.environ.get("MOCK_SNI", "www.example.com")
    return {
        "platform": "singbox",
        "expiration_at": None,
        "configuration": {
            "endpoints": [],
            "outbounds": [
                {"type": "urltest", "tag": "proxy", "outbounds": ["proxy-1", "proxy-2"],
                 "interval": "12h", "idle_timeout": "12h", "tolerance": 1000},
                {"type": "vless", "tag": "proxy-1", "server": NODE, "server_port": NODE_PORT,
                 "uuid": os.environ.get("MOCK_UUID", "00000000-0000-4000-8000-000000000010"),
                 "flow": "xtls-rprx-vision", "multiplex": {}, "transport": {},
                 "tls": {"enabled": True, "server_name": sni,
                         "utls": {"enabled": True, "fingerprint": "qq"},
                         "reality": {"enabled": True,
                                     "public_key": os.environ.get("MOCK_REALITY_PUBKEY",
                                                                  "AQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRobHB0eHyA"),
                                     "short_id": os.environ.get("MOCK_SHORT_ID", "0a1b2c3d")}}},
                {"type": "hysteria2", "tag": "proxy-2", "server": NODE, "server_port": NODE_PORT,
                 "password": os.environ.get("MOCK_PASSWORD", "placeholder-password-0010"),
                 "tls": {"enabled": True, "server_name": "hy2.test", "insecure": True, "alpn": ["h3"]},
                 "user_agent": "kittencore-quic-go"},
                {"type": "direct", "tag": "direct"},
                {"type": "block", "tag": "block"},
                {"type": "dns", "tag": "dns-out"},
            ],
            "route": {
                "rule_set": [
                    {"type": "remote", "tag": "geoip", "format": "binary", "download_detour": "direct",
                     "url": f"http://{NODE}:{PORT}{PREFIX}/storage/rule-sets/ru/geoip.srs"},
                    {"type": "remote", "tag": "geosite", "format": "binary", "download_detour": "direct",
                     "url": f"http://{NODE}:{PORT}{PREFIX}/storage/rule-sets/ru/geosite.srs"},
                ]
            },
        },
    }


class Handler(BaseHTTPRequestHandler):
    server_version = "sota-mock/1"

    def log_message(self, fmt, *args):
        print("%s %s" % (self.address_string(), fmt % args), flush=True)

    def reply(self, status, body, ctype="application/json"):
        data = body if isinstance(body, bytes) else json.dumps(body, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def auth(self):
        key = self.headers.get("X-Access-Key")
        if not key:
            return self.reply(400, {"error": "X-Access-Key header is required"})
        if not self.headers.get("X-HwID"):
            return self.reply(400, {"error": "X-HwID header is required"})
        if key == "sota-demo-expired":
            return self.reply(402, {"error": "subscription_expired"})
        if key == "sota-demo-limit":
            return self.reply(403, {"error": "device_limit"})
        if key == "sota-demo-skew":
            return self.reply(400, {"error": "clock_skew"})
        if key != KEY:
            return self.reply(401, {"error": "invalid access key"})
        if urlparse(self.path).path in SIGNED:
            ts = self.headers.get("X-Timestamp", "")
            want = base64.b64encode(hmac.new(AUTOGRAPH.encode(), f"GET:{self.path}::{ts}".encode(), hashlib.sha256).digest()).decode()
            if not ts.isdigit() or abs(int(ts) - time.time()) > 300 or not hmac.compare_digest(want, self.headers.get("X-Signature", "")):
                return self.reply(400, {"code": "SIGNATURE_INVALID"})
        return True

    def reply_signed(self, body):
        data = seal({"response": body})
        self.send_response(200)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("x-content-encryption", "aes-256-gcm")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        self.reply(405, {"error": "method not allowed"})

    def do_GET(self):
        url = urlparse(self.path)
        path = url.path

        if path == "/heartbeat":
            return self.reply(200, b"ok", "text/plain")

        if path.startswith(PREFIX + "/storage/rule-sets/"):
            rel = path[len(PREFIX + "/storage/rule-sets/"):]
            full = os.path.realpath(os.path.join(RULES_DIR, rel))
            if RULES_DIR and full.startswith(os.path.realpath(RULES_DIR) + os.sep) and os.path.isfile(full):
                with open(full, "rb") as f:
                    return self.reply(200, f.read(), "application/octet-stream")
            return self.reply(404, {"error": "not found"})

        if not path.startswith(PREFIX + "/"):
            return self.reply(404, {"error": "not found"})
        if self.auth() is not True:
            return

        if path == PREFIX + "/subscription/profile":
            return self.reply_signed({
                "data_limit": 50 * 1024 ** 3,
                "data_usage": int(12.4 * 1024 ** 3),
                "expiration_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() + 23 * 86400 + 3600)),
                "name": "Default key",
                "profile_url": "https://example.invalid/account",
            })
        if path == PREFIX + "/connection/list":
            return self.reply_signed(location_list())
        if path == PREFIX + "/connection/connect":
            gate = parse_qs(url.query).get("gate_id", [""])[0]
            if not gate.isdigit():
                return self.reply(400, {"error": "Wrong gate ID, must be integer"})
            return self.reply_signed(connect_config(int(gate)))
        return self.reply(404, {"error": "not found"})


if __name__ == "__main__":
    if sys.argv[1:] == ["--print-brand"]:
        print(json.dumps({"release_id": "mock-release-1", "autograph": AUTOGRAPH, "response_key": RESPONSE_KEY}))
        sys.exit(0)
    print(f"mock Sota API on http://{BIND}:{PORT}{PREFIX}", flush=True)
    ThreadingHTTPServer((BIND, PORT), Handler).serve_forever()
