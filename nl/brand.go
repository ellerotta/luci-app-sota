package main

import (
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"os"
)

const defaultBrandPath = "/etc/sota/brand.json"

// Brand holds the per-release values extracted from the user's own copy of
// the Linux client (and sota-actualizer) by scripts/extract-brand.py.
type Brand struct {
	ReleaseID   string          `json:"release_id"`
	Autograph   string          `json:"autograph"`
	ResponseKey string          `json:"response_key"`
	Actualizer  *ActualizerConf `json:"actualizer"`
}

func brandPath() string {
	if p := os.Getenv("SOTA_BRAND"); p != "" {
		return p
	}
	return defaultBrandPath
}

func loadBrand() (*Brand, error) {
	raw, err := os.ReadFile(brandPath())
	if err != nil {
		return nil, fmt.Errorf("brand file: %w (run extract-brand.py on your Sota Connect .deb)", err)
	}
	var b Brand
	if err := json.Unmarshal(raw, &b); err != nil {
		return nil, fmt.Errorf("brand file: %w", err)
	}
	return &b, nil
}

func (b *Brand) autograph() ([]byte, error) {
	if b.Autograph == "" {
		return nil, errors.New("brand file has no autograph")
	}
	return []byte(b.Autograph), nil
}

func (b *Brand) responseKey() ([]byte, error) {
	k, err := base64.StdEncoding.DecodeString(b.ResponseKey)
	if err != nil {
		k, err = base64.RawStdEncoding.DecodeString(b.ResponseKey)
	}
	if err != nil || len(k) != 32 {
		return nil, errors.New("brand file has no valid response_key")
	}
	return k, nil
}
