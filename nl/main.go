// Command sota-nl implements the luci-app-sota helper hooks:
//
//	sign       stdin {"method","path","body",...} -> stdout {"headers":{...}}
//	open       stdin sealed body, SOTA_HEADERS_FILE -> stdout plaintext
//	hwid       prints the Linux-client device id for this machine
//	actualize  [CURRENT_API_URL] -> stdout {"api","from","checked","hosts"}
//
// Installed as /usr/libexec/sota/{sign,open,actualize}; the name it is
// called by picks the command, or the first argument does.
package main

import (
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"time"
)

type signInput struct {
	Method string  `json:"method"`
	Path   string  `json:"path"`
	Body   *string `json:"body"`
}

func now() int64 {
	t := time.Now().Unix()
	if off, err := strconv.ParseInt(os.Getenv("SOTA_TIME_OFFSET"), 10, 64); err == nil {
		t += off
	}
	return t
}

func runSign(in io.Reader, out io.Writer) error {
	var req signInput
	if err := json.NewDecoder(in).Decode(&req); err != nil {
		return fmt.Errorf("bad input: %w", err)
	}
	b, err := loadBrand()
	if err != nil {
		return err
	}
	secret, err := b.autograph()
	if err != nil {
		return err
	}
	body := ""
	if req.Body != nil {
		body = *req.Body
	}
	h := signHeaders(secret, req.Method, req.Path, body, now())
	if h == nil {
		h = map[string]string{}
	}
	return json.NewEncoder(out).Encode(map[string]any{"headers": h})
}

func runOpen(in io.Reader, out io.Writer) error {
	hdr, err := os.ReadFile(os.Getenv("SOTA_HEADERS_FILE"))
	if err != nil {
		return fmt.Errorf("headers: %w", err)
	}
	body, err := io.ReadAll(in)
	if err != nil {
		return err
	}
	switch enc := contentEncryption(string(hdr)); enc {
	case "":
		_, err = out.Write(body)
		return err
	case "aes-256-gcm":
		b, err := loadBrand()
		if err != nil {
			return err
		}
		k, err := b.responseKey()
		if err != nil {
			return err
		}
		pt, err := openBody(k, body)
		if err != nil {
			return fmt.Errorf("decrypt: %w", err)
		}
		_, err = out.Write(pt)
		return err
	default:
		return fmt.Errorf("unsupported content encryption %q", enc)
	}
}

func main() {
	cmd, args := filepath.Base(os.Args[0]), os.Args[1:]
	switch cmd {
	case "sign", "open", "hwid", "actualize":
	default:
		if len(args) > 0 {
			cmd, args = args[0], args[1:]
		}
	}
	var err error
	switch cmd {
	case "sign":
		err = runSign(os.Stdin, os.Stdout)
	case "open":
		err = runOpen(os.Stdin, os.Stdout)
	case "hwid":
		var id string
		if id, err = machineID(); err == nil {
			fmt.Println(hwidFrom(id))
		}
	case "actualize":
		err = runActualize(args, os.Stdout)
	default:
		err = fmt.Errorf("usage: sota-nl sign|open|hwid|actualize [CURRENT_API_URL]")
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "sota-nl:", err)
		os.Exit(1)
	}
}
