// Package stebeassets embeds the decoupled spatial viewer web assets and Swift compiler/exporter runtime
// so `stebe` ships and runs as a single self-contained macOS binary with zero external checkout required.
package stebeassets

import (
	"crypto/sha256"
	"embed"
	"encoding/hex"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"sync"
)

//go:embed canvas swift lang/src/*.blood lang/package.blood lang/optical_redline.swift
var EmbeddedAssets embed.FS

var (
	runtimeOnce sync.Once
	runtimeRoot string
	runtimeErr  error
)

// CanvasFS returns the embedded `canvas/` static web viewer filesystem.
func CanvasFS() (fs.FS, error) {
	return fs.Sub(EmbeddedAssets, "canvas")
}

// EnsureEmbeddedRuntimeScript extracts the embedded `swift/` compiler and Catalyst render runtime
// into a content-addressed cache directory on first use and returns the path to `relTarget`.
func EnsureEmbeddedRuntimeScript(relTarget string) string {
	runtimeOnce.Do(func() {
		runtimeRoot, runtimeErr = materializeEmbeddedSwiftRuntime()
	})
	if runtimeErr != nil || runtimeRoot == "" {
		return ""
	}
	candidate := filepath.Join(runtimeRoot, filepath.FromSlash(relTarget))
	if info, err := os.Stat(candidate); err == nil && !info.IsDir() {
		return candidate
	}
	return ""
}

func materializeEmbeddedSwiftRuntime() (string, error) {
	h := sha256.New()
	err := fs.WalkDir(EmbeddedAssets, ".", func(path string, d fs.DirEntry, walkErr error) error {
		if path == "canvas" {
			return fs.SkipDir
		}
		if walkErr != nil {
			return walkErr
		}
		if d.IsDir() {
			return nil
		}
		raw, err := EmbeddedAssets.ReadFile(path)
		if err != nil {
			return err
		}
		_, _ = h.Write([]byte(path))
		_, _ = h.Write([]byte{0})
		_, _ = h.Write(raw)
		_, _ = h.Write([]byte{0})
		return nil
	})
	if err != nil {
		return "", fmt.Errorf("hash embedded swift runtime: %w", err)
	}
	digest := hex.EncodeToString(h.Sum(nil))[:16]

	cacheBase, err := os.UserCacheDir()
	if err != nil || cacheBase == "" {
		cacheBase = os.TempDir()
	}
	destRoot := filepath.Join(cacheBase, "stebe", "runtime-"+digest)
	readyMarker := filepath.Join(destRoot, ".ready")
	if _, statErr := os.Stat(readyMarker); statErr == nil {
		return destRoot, nil
	}

	tmpRoot := fmt.Sprintf("%s.tmp.%d", destRoot, os.Getpid())
	_ = os.RemoveAll(tmpRoot)
	if err := os.MkdirAll(tmpRoot, 0o755); err != nil {
		return "", fmt.Errorf("create runtime cache dir: %w", err)
	}

	err = fs.WalkDir(EmbeddedAssets, ".", func(path string, d fs.DirEntry, walkErr error) error {
		if path == "canvas" {
			return fs.SkipDir
		}
		if walkErr != nil {
			return walkErr
		}
		outPath := filepath.Join(tmpRoot, filepath.FromSlash(path))
		if d.IsDir() {
			return os.MkdirAll(outPath, 0o755)
		}
		raw, err := EmbeddedAssets.ReadFile(path)
		if err != nil {
			return err
		}
		mode := os.FileMode(0o644)
		if strings.HasSuffix(path, ".sh") || strings.HasSuffix(path, ".py") {
			mode = 0o755
		}
		return os.WriteFile(outPath, raw, mode)
	})
	if err != nil {
		_ = os.RemoveAll(tmpRoot)
		return "", fmt.Errorf("extract embedded swift runtime: %w", err)
	}

	if err := os.WriteFile(filepath.Join(tmpRoot, ".ready"), []byte(digest+"\n"), 0o644); err != nil {
		_ = os.RemoveAll(tmpRoot)
		return "", err
	}

	if err := os.Rename(tmpRoot, destRoot); err != nil {
		_ = os.RemoveAll(tmpRoot)
		if _, statErr := os.Stat(readyMarker); statErr == nil {
			return destRoot, nil
		}
		return "", err
	}
	return destRoot, nil
}
