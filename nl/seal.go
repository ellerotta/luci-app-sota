package main

import (
	"crypto/aes"
	"crypto/cipher"
	"errors"
	"regexp"
)

var encHeader = regexp.MustCompile(`(?im)^x-content-encryption:\s*([^\r\n]+?)\s*$`)

// contentEncryption returns the x-content-encryption value from a raw
// header block, or "".
func contentEncryption(headers string) string {
	m := encHeader.FindAllStringSubmatch(headers, -1)
	if len(m) == 0 {
		return ""
	}
	return m[len(m)-1][1]
}

// openBody decrypts an "aes-256-gcm" response: nonce(12) || ciphertext || tag(16).
func openBody(key, body []byte) ([]byte, error) {
	if len(body) < 12+16 {
		return nil, errors.New("sealed body too short")
	}
	blk, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	g, err := cipher.NewGCM(blk)
	if err != nil {
		return nil, err
	}
	return g.Open(nil, body[:12], body[12:], nil)
}
