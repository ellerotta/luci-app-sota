package main

import (
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"os"
	"path/filepath"
	"strings"
)

var machineIDPaths = []string{"/etc/machine-id", "/var/lib/dbus/machine-id", "/etc/sota/machine-id"}

// hwidFrom is the Linux client's device id: hex(sha256(trimmed machine-id)).
func hwidFrom(machineID string) string {
	s := sha256.Sum256([]byte(strings.TrimSpace(machineID)))
	return hex.EncodeToString(s[:])
}

// machineID reads the first non-empty machine-id. OpenWrt has none, so one
// is created once under /etc/sota.
func machineID() (string, error) {
	for _, p := range machineIDPaths {
		if b, err := os.ReadFile(p); err == nil && strings.TrimSpace(string(b)) != "" {
			return string(b), nil
		}
	}
	buf := make([]byte, 16)
	if _, err := rand.Read(buf); err != nil {
		return "", err
	}
	id := hex.EncodeToString(buf)
	p := machineIDPaths[len(machineIDPaths)-1]
	if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
		return "", err
	}
	return id, os.WriteFile(p, []byte(id+"\n"), 0o644)
}
