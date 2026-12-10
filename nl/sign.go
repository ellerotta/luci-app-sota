package main

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"regexp"
	"strconv"
	"strings"
)

// Only these routes carry the request signature in the official client;
// the version segment is free (/api/v1, /api/v2, ...).
var signedPath = regexp.MustCompile(`^/api/v[0-9]+/public/(connection/(list|connect|disconnect)|subscription/profile)$`)

func shouldSign(path string) bool {
	p, _, _ := strings.Cut(path, "?")
	return signedPath.MatchString(p)
}

// canonical is METHOD ":" path-with-query ":" body ":" unix-seconds.
func canonical(method, path, body string, ts int64) string {
	return strings.ToUpper(method) + ":" + path + ":" + body + ":" + strconv.FormatInt(ts, 10)
}

func signature(secret []byte, msg string) string {
	m := hmac.New(sha256.New, secret)
	m.Write([]byte(msg))
	return base64.StdEncoding.EncodeToString(m.Sum(nil))
}

// signHeaders returns the headers the official Linux client adds, or nil for
// routes it leaves unsigned.
func signHeaders(secret []byte, method, path, body string, ts int64) map[string]string {
	if !shouldSign(path) {
		return nil
	}
	return map[string]string{
		"X-Timestamp": strconv.FormatInt(ts, 10),
		"X-Signature": signature(secret, canonical(method, path, body, ts)),
	}
}
