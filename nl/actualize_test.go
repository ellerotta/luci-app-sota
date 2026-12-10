package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"image"
	"image/png"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"
)

// Made-up stego key; the real one lives only in the user's brand.json.
var testStegoKey = []byte("made-up-stego-key-not-the-real-1")

func pngBytes(t *testing.T, img image.Image) []byte {
	t.Helper()
	var buf bytes.Buffer
	if err := png.Encode(&buf, img); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// stegoImage hides msg the way the relay images do, over a noisy RGB picture.
func stegoImage(t *testing.T, w, h int, msg, key []byte) []byte {
	t.Helper()
	bits := make([]byte, 0, 32+len(msg)*8)
	for i := 31; i >= 0; i-- {
		bits = append(bits, byte(len(msg)>>i)&1)
	}
	for i := range len(msg) * 8 {
		j := i % (len(key) * 8)
		bits = append(bits, (msg[i/8]>>(7-i%8)^key[j/8]>>(7-j%8))&1)
	}
	img := image.NewNRGBA(image.Rect(0, 0, w, h))
	seed := uint32(12345)
	for i := range w * h * 3 {
		seed = seed*1103515245 + 12345
		v := byte(seed >> 16)
		if i < len(bits) {
			v = v&^1 | bits[i]
		}
		img.Pix[i/3*4+i%3] = v
		img.Pix[i/3*4+3] = 255
	}
	return pngBytes(t, img)
}

// Hand-built 4x4 picture: LSBs carry length 2 and "hi" XOR 0xa5, MSB first,
// over R, G, B only (alpha is not used).
func TestStegoVector(t *testing.T) {
	lsb := strings.Repeat("0", 30) + "10" + "11001101" + "11001100"
	img := image.NewNRGBA(image.Rect(0, 0, 4, 4))
	for i := range 48 {
		img.Pix[i/3*4+i%3] = 0x80 | byte(i)<<1 | (lsb[i] - '0')
		img.Pix[i/3*4+3] = 0xff
	}
	got, err := decodeStego(pngBytes(t, img), []byte{0xa5})
	if err != nil || string(got) != "hi" {
		t.Fatalf("decodeStego = %q, %v", got, err)
	}
}

func TestStegoRoundTrip(t *testing.T) {
	msg := []byte(`{"domains":[{"host":"a.example"}],"pad":"` + strings.Repeat("x", 200) + `"}`)
	got, err := decodeStego(stegoImage(t, 40, 30, msg, testStegoKey), testStegoKey)
	if err != nil || !bytes.Equal(got, msg) {
		t.Fatalf("decodeStego = %q, %v", got, err)
	}
	got, _ = decodeStego(stegoImage(t, 40, 30, msg, testStegoKey), []byte("another-key"))
	if bytes.Equal(got, msg) {
		t.Fatal("decoded with the wrong key")
	}
}

func TestStegoErrors(t *testing.T) {
	small := image.NewNRGBA(image.Rect(0, 0, 3, 3))
	if _, err := decodeStego(pngBytes(t, small), testStegoKey); err == nil || err.Error() != "image too small" {
		t.Errorf("3x3: %v", err)
	}
	full := image.NewGray(image.Rect(0, 0, 8, 8))
	for i := range full.Pix {
		full.Pix[i] = 0xff
	}
	if _, err := decodeStego(pngBytes(t, full), testStegoKey); err == nil || err.Error() != "image does not contain full message" {
		t.Errorf("oversized length: %v", err)
	}
	if _, err := decodeStego([]byte("not a png"), testStegoKey); err == nil {
		t.Error("garbage decoded")
	}
	if _, err := decodeStego(pngBytes(t, small), nil); err == nil {
		t.Error("empty key accepted")
	}
}

func TestParsePayload(t *testing.T) {
	hosts, mirrors, err := parsePayload([]byte(`{"domains":[{"host":" A.Example "},{"host":"bad/host"},{"host":"x@y"},{"host":""},{"host":"b.example:8443"}],
		"mirrors":[{"type":"image","url":"https://m.example/p.png"},{"type":"image","url":""}],"rule_sets":{}}`))
	if err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(hosts, []string{"a.example", "b.example:8443"}) || !reflect.DeepEqual(mirrors, []string{"https://m.example/p.png"}) {
		t.Fatalf("hosts %v mirrors %v", hosts, mirrors)
	}
	if _, _, err := parsePayload([]byte(`{"domains":[{"host":"a b"}]}`)); err == nil {
		t.Fatal("payload without usable domains accepted")
	}
}

func TestRelayCandidates(t *testing.T) {
	conf := &ActualizerConf{RelayPath: "/r.png", RelayDomains: []string{"r1.example", "c1.example"}, Mirrors: []string{"https://m2/x.png", "https://m1/x.png"}}
	cache := actualizerCache{Domains: []string{"c1.example", "c2.example"}, Mirrors: []string{"https://m1/x.png"}}
	got := relayCandidates(apiHost("https://cur.example/api/v2"), cache, conf)
	want := []string{
		"https://cur.example/r.png", "https://c1.example/r.png", "https://c2.example/r.png", "https://r1.example/r.png",
		"https://m1/x.png", "https://m2/x.png",
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("got %v", got)
	}
	if got := relayCandidates("", actualizerCache{}, conf); got[0] != "https://r1.example/r.png" {
		t.Fatalf("without current host: %v", got)
	}
	for in, want := range map[string]string{"https://a.example": "a.example", "http://a.example:81/x": "a.example:81", "a.example/": "a.example"} {
		if got := apiHost(in); got != want {
			t.Errorf("apiHost(%q) = %q", in, got)
		}
	}
}

func clientGetter(c *http.Client) getter {
	return func(ctx context.Context, url string, limit int64) (int, []byte, error) {
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
		if err != nil {
			return 0, nil, err
		}
		resp, err := c.Do(req)
		if err != nil {
			return 0, nil, err
		}
		defer resp.Body.Close()
		body, err := io.ReadAll(io.LimitReader(resp.Body, limit))
		return resp.StatusCode, body, err
	}
}

func TestCurlGet(t *testing.T) {
	if _, err := exec.LookPath("curl"); err != nil {
		t.Skip("no curl")
	}
	var hdr http.Header
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hdr = r.Header
		switch r.URL.Path {
		case "/ok":
			w.Write([]byte("body"))
		case "/moved":
			http.Redirect(w, r, "/ok", http.StatusFound)
		case "/big":
			w.Write(make([]byte, 4096))
		default:
			http.NotFound(w, r)
		}
	}))
	defer srv.Close()
	ctx := context.Background()
	if st, body, err := curlGet(ctx, srv.URL+"/moved", 1024); err != nil || st != 200 || string(body) != "body" {
		t.Fatalf("redirect: %d %q %v", st, body, err)
	}
	if hdr.Get("User-Agent") != "Go-http-client/1.1" || hdr.Get("Connection") != "close" {
		t.Errorf("headers %v", hdr)
	}
	if st, _, err := curlGet(ctx, srv.URL+"/missing", 1024); err != nil || st != 404 {
		t.Errorf("404: %d %v", st, err)
	}
	if _, _, err := curlGet(ctx, srv.URL+"/big", 1024); err == nil {
		t.Error("oversized body accepted")
	}
	if _, _, err := curlGet(ctx, "http://127.0.0.1:1/", 1024); err == nil || !strings.Contains(err.Error(), "curl: (7)") {
		t.Errorf("refused: %v", err)
	}
}

// End to end against a local TLS server: the relay path on the current host
// fails, a mirror serves the image, the first payload host is dead and the
// second answers /heartbeat.
func TestActualize(t *testing.T) {
	var srv *httptest.Server
	var img []byte
	srv = httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/heartbeat":
			w.WriteHeader(http.StatusOK)
		case "/mirror/k.png":
			w.Write(img)
		default:
			http.NotFound(w, r)
		}
	}))
	defer srv.Close()
	live := apiHost(srv.URL)
	img = stegoImage(t, 64, 64, []byte(`{"domains":[{"host":"127.0.0.1:1"},{"host":"`+live+`"}],"mirrors":[{"type":"image","url":"`+srv.URL+`/mirror/k.png"}]}`), testStegoKey)

	conf := &ActualizerConf{
		StegoKey:  base64.StdEncoding.EncodeToString(testStegoKey),
		RelayPath: "/api/v1/public/storage/k.png",
		Mirrors:   []string{srv.URL + "/mirror/k.png"},
	}
	cachePath := filepath.Join(t.TempDir(), "cache.json")
	res, err := actualize(context.Background(), clientGetter(srv.Client()), conf, srv.URL, cachePath, func() time.Time { return time.Unix(1796921640, 0) })
	if err != nil {
		t.Fatal(err)
	}
	want := &actualizeResult{API: srv.URL, From: srv.URL + "/mirror/k.png", Checked: 1796921640, Hosts: []string{srv.URL, "https://127.0.0.1:1"}}
	if !reflect.DeepEqual(res, want) {
		t.Fatalf("result %+v", res)
	}
	raw, _ := os.ReadFile(cachePath)
	var cache actualizerCache
	json.Unmarshal(raw, &cache)
	if !reflect.DeepEqual(cache, actualizerCache{Mirrors: []string{srv.URL + "/mirror/k.png"}, Domains: []string{live, "127.0.0.1:1"}}) {
		t.Fatalf("cache %s", raw)
	}

	img = stegoImage(t, 64, 64, []byte(`{"domains":[{"host":"127.0.0.1:1"}]}`), testStegoKey)
	if _, err := actualize(context.Background(), clientGetter(srv.Client()), conf, "", cachePath, time.Now); err == nil || !strings.Contains(err.Error(), "no payload domain is reachable") {
		t.Fatalf("dead hosts: %v", err)
	}
}
