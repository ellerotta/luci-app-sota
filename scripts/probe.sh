#!/bin/sh
# SPDX-License-Identifier: MIT
#
# Prints the shapes of the Sota v2 API responses (keys and value types only,
# no values) so the parsers can be adapted. Needs curl and python3.
#
# Usage: scripts/probe.sh KEY HWID [BASE]
#   KEY   your access key; HWID the device id to reuse (each new id may count
#   as a device on the account). BASE defaults to https://sotacdn.com.
# A request-signing helper, if you have one, is used the same way the router
# uses it: SOTA_SIGN=/path/to/sign scripts/probe.sh ...

set -eu
[ $# -ge 2 ] || { echo "usage: $0 KEY HWID [BASE]" >&2; exit 2; }
KEY=$1 HWID=$2 BASE=${3:-https://sotacdn.com}
P=/api/v2/public

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT INT TERM
umask 077

probe() {
	path=$1
	{ printf 'X-Access-Key: %s\nX-HwID: %s\nAccept: application/json\n' "$KEY" "$HWID"
	  if [ -n "${SOTA_SIGN:-}" ]; then
		printf '{"method":"GET","path":"%s","body":null,"hwid":"%s","request_id":"probe"}' "$path" "$HWID" |
			"$SOTA_SIGN" | python3 -c 'import json,sys; [print(f"{k}: {v}") for k,v in json.load(sys.stdin).get("headers",{}).items()]'
	  fi; } > "$tmp/h"
	code=$(curl -sS -m 20 -H @"$tmp/h" -o "$tmp/b" -w '%{http_code}' "$BASE$path" || echo 000)
	echo "== GET $path -> HTTP $code"
	python3 - "$tmp/b" <<'EOF'
import json, sys
def shape(v, d=0):
    if isinstance(v, dict):
        return {k: shape(x, d + 1) for k, x in v.items()} if d < 4 else "{...}"
    if isinstance(v, list):
        return [shape(v[0], d + 1), f"... {len(v)} items"] if v else []
    return type(v).__name__
raw = open(sys.argv[1], "rb").read()
try:
    data = json.loads(raw)
except ValueError:
    print(f"(not JSON, {len(raw)} bytes)")
    sys.exit(0)
# Error messages carry no secrets and are the useful part of a failure.
if isinstance(data, dict) and "error" in data and len(data) <= 3:
    print(json.dumps(data, ensure_ascii=False))
else:
    print(json.dumps(shape(data), indent=2, ensure_ascii=False))
EOF
}

probe "$P/subscription/profile"
probe "$P/connection/list"
gate=$(python3 -c 'import json,sys
try:
  d=json.load(open(sys.argv[1])); print(next(x["id"] for x in d if not x.get("is_best") and x.get("gateways")))
except Exception: print("")' "$tmp/b")
[ -n "$gate" ] && probe "$P/connection/connect?gate_id=$gate"
