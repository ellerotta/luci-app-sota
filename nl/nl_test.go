package main

import (
	"bytes"
	"encoding/hex"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// Made-up secret; the real one lives only in the user's /etc/sota/brand.json.
const testAutograph = "test-autograph-not-a-real-secret-0123456789"

// Canonical strings recorded from libninelives 0.1.14 (key-independent).
func TestCanonicalMatchesLibrary(t *testing.T) {
	cases := []struct {
		method, path, body string
		ts                 int64
		want               string
	}{
		{"POST", "/api/v2/public/subscription/profile?a=1&b=x%20y", `{"k":2}`, 1796918412,
			`POST:/api/v2/public/subscription/profile?a=1&b=x%20y:{"k":2}:1796918412`},
		{"GET", "/api/v2/public/connection/list", "", 1796918874,
			"GET:/api/v2/public/connection/list::1796918874"},
	}
	for _, c := range cases {
		if got := canonical(c.method, c.path, c.body, c.ts); got != c.want {
			t.Errorf("canonical = %q, want %q", got, c.want)
		}
	}
}

func TestSignatureVectors(t *testing.T) {
	h := signHeaders([]byte(testAutograph), "POST", "/api/v2/public/subscription/profile?a=1&b=x%20y", `{"k":2}`, 1796918412)
	if h["X-Timestamp"] != "1796918412" || h["X-Signature"] != "gfURdSdch2cc1TGPulpLGTSkz1NifLi3pJtWUdk7opQ=" {
		t.Fatalf("headers = %v", h)
	}
	h = signHeaders([]byte(testAutograph), "GET", "/api/v2/public/connection/list", "", 1796918874)
	if h["X-Signature"] != "EbPcqCzHLFmDzErSPkhSlZradoBxG1Fbzz/W47V84u8=" {
		t.Fatalf("headers = %v", h)
	}
}

// Which routes the library signs, as observed against a mock server.
func TestSignedRoutes(t *testing.T) {
	signed := []string{
		"/api/v2/public/connection/list", "/api/v2/public/connection/connect?gate_id=13",
		"/api/v2/public/connection/disconnect", "/api/v2/public/subscription/profile",
		"/api/v1/public/connection/list",
	}
	unsigned := []string{
		"/api/v2/public/subscription/profile/", "/api/v2/public/foo",
		"/api/v2/private/x", "/api/v2/public/identity/devices",
	}
	for _, p := range signed {
		if !shouldSign(p) {
			t.Errorf("%s should be signed", p)
		}
	}
	for _, p := range unsigned {
		if shouldSign(p) {
			t.Errorf("%s should not be signed", p)
		}
	}
}

// hwid of machine-id "0123456789abcdef0123456789abcdef" as computed by the library.
func TestHwid(t *testing.T) {
	if got := hwidFrom("0123456789abcdef0123456789abcdef\n"); got != "3eb1bd439947eb762998e566ccc2e099c791118b2f40579cc4f7da2b5061b7f9" {
		t.Fatalf("hwid = %s", got)
	}
}

func writeBrand(t *testing.T) {
	t.Helper()
	p := filepath.Join(t.TempDir(), "brand.json")
	b, _ := json.Marshal(Brand{ReleaseID: "test", Autograph: testAutograph, ResponseKey: "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8="})
	if err := os.WriteFile(p, b, 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("SOTA_BRAND", p)
}

func TestOpenSealedResponse(t *testing.T) {
	writeBrand(t)
	hf := filepath.Join(t.TempDir(), "h")
	os.WriteFile(hf, []byte("HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nX-Content-Encryption: aes-256-gcm\r\n\r\n"), 0o600)
	t.Setenv("SOTA_HEADERS_FILE", hf)
	body, _ := hex.DecodeString("000102030405060708090a0b3c20a47eb695ad75fe24b5b1cacb160ceeb3a50ed20f3a0f4c4598f816ba529f3eaef5e5e42e55dcd0ba1d14")
	var out bytes.Buffer
	if err := runOpen(bytes.NewReader(body), &out); err != nil {
		t.Fatal(err)
	}
	if out.String() != `{"response":{"name":"test"}}` {
		t.Fatalf("plaintext = %q", out.String())
	}
	body[len(body)-1] ^= 1
	if err := runOpen(bytes.NewReader(body), &out); err == nil {
		t.Fatal("tampered body opened")
	}
}

func TestSignHookContract(t *testing.T) {
	writeBrand(t)
	t.Setenv("SOTA_TIME_OFFSET", "")
	var out bytes.Buffer
	in := `{"method":"GET","path":"/api/v2/public/subscription/profile","body":null,"hwid":"x","request_id":"1"}`
	if err := runSign(strings.NewReader(in), &out); err != nil {
		t.Fatal(err)
	}
	var r struct{ Headers map[string]string }
	json.Unmarshal(out.Bytes(), &r)
	if r.Headers["X-Signature"] == "" || r.Headers["X-Timestamp"] == "" {
		t.Fatalf("output = %s", out.String())
	}
	out.Reset()
	runSign(strings.NewReader(`{"method":"GET","path":"/api/v2/public/other"}`), &out)
	if strings.TrimSpace(out.String()) != `{"headers":{}}` {
		t.Fatalf("unsigned route output = %s", out.String())
	}
}
