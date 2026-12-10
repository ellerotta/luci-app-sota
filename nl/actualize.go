package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"image"
	"image/draw"
	"image/png"
	"io"
	"os"
	"os/exec"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
)

const defaultActualizerCache = "/etc/sota/actualizer.json"

// Timeouts and size limits of the official sota-actualizer.
const (
	actualizeBudget  = 90 * time.Second
	relayTimeout     = 8 * time.Second
	heartbeatTimeout = 3 * time.Second
	relayLimit       = 8 << 20
	heartbeatLimit   = 1 << 10
)

// ActualizerConf is the "actualizer" section of brand.json, extracted from
// the user's own sota-actualizer binary.
type ActualizerConf struct {
	StegoKey     string   `json:"stego_key"`
	RelayPath    string   `json:"relay_path"`
	RelayDomains []string `json:"relay_domains"`
	Mirrors      []string `json:"mirrors"`
}

func (a *ActualizerConf) key() ([]byte, error) {
	k, err := base64.StdEncoding.DecodeString(a.StegoKey)
	if err != nil || len(k) == 0 {
		return nil, errors.New("brand file has no valid actualizer.stego_key")
	}
	return k, nil
}

// actualizerCache keeps the last relay list between runs, like the official
// tool's --cache file.
type actualizerCache struct {
	Mirrors []string `json:"mirrors"`
	Domains []string `json:"domains"`
}

type relayPayload struct {
	Domains []struct {
		Host string `json:"host"`
	} `json:"domains"`
	Mirrors []struct {
		Type string `json:"type"`
		URL  string `json:"url"`
	} `json:"mirrors"`
}

type actualizeResult struct {
	API     string   `json:"api"`
	From    string   `json:"from"`
	Checked int64    `json:"checked"`
	Hosts   []string `json:"hosts"`
}

// decodeStego extracts the message hidden in the least significant bits of
// the R, G and B channels: a 32-bit big-endian byte count, then the message
// bits MSB first, each XORed with the key's bit stream (key repeated).
func decodeStego(img, key []byte) ([]byte, error) {
	if len(key) == 0 {
		return nil, errors.New("empty key")
	}
	src, err := png.Decode(bytes.NewReader(img))
	if err != nil {
		return nil, err
	}
	b := src.Bounds()
	px := image.NewNRGBA(image.Rect(0, 0, b.Dx(), b.Dy()))
	draw.Draw(px, px.Rect, src, b.Min, draw.Src)
	channels := b.Dx() * b.Dy() * 3
	bit := func(i int) byte { return px.Pix[i/3*4+i%3] & 1 }
	if channels < 32 {
		return nil, errors.New("image too small")
	}
	var n uint32
	for i := range 32 {
		n = n<<1 | uint32(bit(i))
	}
	if uint64(n)*8 > uint64(channels-32) {
		return nil, errors.New("image does not contain full message")
	}
	out := make([]byte, n)
	kbits := len(key) * 8
	for i := range int(n) * 8 {
		j := i % kbits
		k := key[j/8] >> (7 - j%8) & 1
		out[i/8] |= (bit(32+i) ^ k) << (7 - i%8)
	}
	return out, nil
}

// parsePayload returns the payload's API hosts (trimmed, lower case, bare
// host[:port]) and mirror URLs.
func parsePayload(raw []byte) (hosts, mirrors []string, err error) {
	var p relayPayload
	if err := json.Unmarshal(raw, &p); err != nil {
		return nil, nil, err
	}
	for _, d := range p.Domains {
		h := strings.ToLower(strings.TrimSpace(d.Host))
		if h != "" && !strings.ContainsAny(h, "/ ?#@") {
			hosts = append(hosts, h)
		}
	}
	if len(hosts) == 0 {
		return nil, nil, errors.New("payload has no domains")
	}
	for _, m := range p.Mirrors {
		if m.URL != "" {
			mirrors = append(mirrors, m.URL)
		}
	}
	return hosts, mirrors, nil
}

// apiHost is the host[:port] of an API base URL.
func apiHost(u string) string {
	u = strings.TrimPrefix(strings.TrimPrefix(u, "https://"), "http://")
	h, _, _ := strings.Cut(u, "/")
	return h
}

// relayCandidates lists where to fetch the relay image, in order: the current
// API host, cached hosts and the built-in relay hosts (each with the relay
// path), then cached and built-in mirror URLs.
func relayCandidates(current string, cache actualizerCache, conf *ActualizerConf) []string {
	seen := map[string]bool{}
	var out []string
	add := func(u string) {
		if !seen[u] {
			seen[u] = true
			out = append(out, u)
		}
	}
	for _, h := range slices.Concat([]string{current}, cache.Domains, conf.RelayDomains) {
		if h != "" {
			add("https://" + h + conf.RelayPath)
		}
	}
	for _, m := range slices.Concat(cache.Mirrors, conf.Mirrors) {
		if m != "" {
			add(m)
		}
	}
	return out
}

// getter fetches url and returns the HTTP status and at most limit bytes of
// body.
type getter func(ctx context.Context, url string, limit int64) (int, []byte, error)

// curlGet fetches with curl, which the package already depends on, instead
// of linking a TLS stack into this binary. Headers match the official tool's
// Go client.
func curlGet(ctx context.Context, url string, limit int64) (int, []byte, error) {
	cmd := exec.CommandContext(ctx, "curl", "-sS", "-L", "--max-redirs", "10",
		"-A", "Go-http-client/1.1", "-H", "Connection: close",
		"--max-filesize", strconv.FormatInt(limit, 10), "-w", "%{stderr}%{http_code}", "--", url)
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return 0, nil, err
	}
	if err := cmd.Start(); err != nil {
		return 0, nil, err
	}
	body, rerr := io.ReadAll(io.LimitReader(stdout, limit+1))
	if int64(len(body)) > limit {
		cmd.Process.Kill()
		cmd.Wait()
		return 0, nil, errors.New("response too large")
	}
	err = cmd.Wait()
	msg := strings.TrimSpace(stderr.String())
	code := msg[max(0, len(msg)-3):]
	switch {
	case ctx.Err() != nil:
		return 0, nil, ctx.Err()
	case err != nil:
		if e := strings.TrimSpace(strings.TrimSuffix(msg, code)); e != "" {
			return 0, nil, errors.New(e)
		}
		return 0, nil, fmt.Errorf("curl: %w", err)
	case rerr != nil:
		return 0, nil, rerr
	}
	status, err := strconv.Atoi(code)
	if err != nil {
		return 0, nil, fmt.Errorf("curl: unexpected output %q", msg)
	}
	return status, body, nil
}

// fetchPayload tries each relay in turn and returns the first payload that
// decodes, with the URL it came from.
func fetchPayload(ctx context.Context, get getter, relays []string, key []byte) (hosts, mirrors []string, from string, err error) {
	if len(relays) == 0 {
		return nil, nil, "", errors.New("no relays")
	}
	var errs []string
	for _, u := range relays {
		rctx, cancel := context.WithTimeout(ctx, relayTimeout)
		status, body, gerr := get(rctx, u, relayLimit)
		cancel()
		if gerr == nil && status != 200 {
			gerr = fmt.Errorf("status %d", status)
		}
		if gerr == nil {
			var msg []byte
			if msg, gerr = decodeStego(body, key); gerr == nil {
				if hosts, mirrors, gerr = parsePayload(msg); gerr == nil {
					return hosts, mirrors, u, nil
				}
			}
		}
		errs = append(errs, fmt.Sprintf("%s: %v", u, gerr))
		if ctx.Err() != nil {
			break
		}
	}
	return nil, nil, "", errors.New(strings.Join(errs, "; "))
}

func heartbeat(ctx context.Context, get getter, host string) bool {
	ctx, cancel := context.WithTimeout(ctx, heartbeatTimeout)
	defer cancel()
	status, _, err := get(ctx, "https://"+host+"/heartbeat", heartbeatLimit)
	return err == nil && status == 200
}

// actualize finds the API base the way sota-actualizer does: fetch the relay
// list, probe every host's /heartbeat, and pick the first host (in payload
// order) that answers 200. The cache gets the mirrors and the hosts with the
// chosen one first.
func actualize(ctx context.Context, get getter, conf *ActualizerConf, current, cachePath string, now func() time.Time) (*actualizeResult, error) {
	key, err := conf.key()
	if err != nil {
		return nil, err
	}
	if conf.RelayPath == "" {
		return nil, errors.New("brand file has no actualizer.relay_path")
	}
	var cache actualizerCache
	oldCache, _ := os.ReadFile(cachePath)
	json.Unmarshal(oldCache, &cache)

	hosts, mirrors, from, err := fetchPayload(ctx, get, relayCandidates(apiHost(current), cache, conf), key)
	if err != nil {
		return nil, err
	}
	alive := make([]bool, len(hosts))
	var wg sync.WaitGroup
	for i, h := range hosts {
		wg.Add(1)
		go func() {
			defer wg.Done()
			alive[i] = heartbeat(ctx, get, h)
		}()
	}
	wg.Wait()
	pick := -1
	for i, ok := range alive {
		if ok {
			pick = i
			break
		}
	}
	if pick < 0 {
		return nil, fmt.Errorf("no payload domain is reachable (%s)", strings.Join(hosts, ", "))
	}
	ordered := append([]string{hosts[pick]}, hosts[:pick]...)
	ordered = append(ordered, hosts[pick+1:]...)

	if newCache, err := json.Marshal(actualizerCache{Mirrors: mirrors, Domains: ordered}); err == nil && !bytes.Equal(newCache, oldCache) {
		if err := os.WriteFile(cachePath, newCache, 0o600); err != nil {
			fmt.Fprintln(os.Stderr, "sota-nl: cache:", err)
		}
	}
	res := &actualizeResult{From: from, Checked: now().Unix()}
	for _, h := range ordered {
		res.Hosts = append(res.Hosts, "https://"+h)
	}
	res.API = res.Hosts[0]
	return res, nil
}

func runActualize(args []string, out io.Writer) error {
	if len(args) > 1 {
		return errors.New("usage: actualize [CURRENT_API_URL]")
	}
	current := ""
	if len(args) == 1 {
		current = args[0]
	}
	b, err := loadBrand()
	if err != nil {
		return err
	}
	if b.Actualizer == nil {
		return errors.New("brand file has no actualizer section (run extract-brand.py with --actualizer)")
	}
	cachePath := os.Getenv("SOTA_ACTUALIZER_CACHE")
	if cachePath == "" {
		cachePath = defaultActualizerCache
	}
	ctx, cancel := context.WithTimeout(context.Background(), actualizeBudget)
	defer cancel()
	res, err := actualize(ctx, curlGet, b.Actualizer, current, cachePath, time.Now)
	if err != nil {
		return err
	}
	return json.NewEncoder(out).Encode(res)
}
