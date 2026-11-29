//go:build linux

// Command authnative is a scratch probe. It answers one question: can the
// Store runtime build an authenticate request through Apple's own credential
// task, without a SAP handshake and without touching the network?
//
// It is deliberately not part of the shipping bridge. The transport records the
// request and returns a synthetic 204, so no credential and no account leaves
// the machine.
package main

import (
	"bytes"
	"context"
	"encoding/hex"
	"flag"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"

	"github.com/a23bc/dlipa-rebuild/sapbridge/internal/sap/assets"
	"github.com/a23bc/dlipa-rebuild/sapbridge/internal/sap/machine"
	"github.com/a23bc/dlipa-rebuild/sapbridge/internal/store/emulator"
	"github.com/a23bc/dlipa-rebuild/sapbridge/internal/store/profile"
)

const userAgent = "Configurator/2.21 (Macintosh; OS X 27.0.1; 26A434) AppleWebKit/0625.2.5.11.6"

type recorder struct {
	request *http.Request
	body    []byte
}

func (r *recorder) do(request *http.Request) (*http.Response, error) {
	r.request = request

	if request.Body != nil {
		body, err := io.ReadAll(io.LimitReader(request.Body, 1<<20))
		if err != nil {
			return nil, err
		}

		r.body = body
		_ = request.Body.Close()
		request.Body = io.NopCloser(bytes.NewReader(body))
	}

	return &http.Response{
		Status:     "204 No Content",
		StatusCode: http.StatusNoContent,
		Proto:      "HTTP/1.1",
		Header:     make(http.Header),
		Body:       io.NopCloser(bytes.NewReader(nil)),
		Request:    request,
	}, nil
}

func main() {
	assetsDir := flag.String("assets", "/mnt/e/Projects/dlipa/dlipa-rebuild-glm/VendorAssets", "directory holding CoreFP, AppleMediaServices, commerce and CoreFP.icxs")
	endpoint := flag.String("endpoint", "https://buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/authenticate/", "authenticate endpoint from the bag")
	appleID := flag.String("apple-id", "probe@example.invalid", "dummy Apple ID")
	password := flag.String("password", "probe-password", "dummy password, code appended if -code is set")
	code := flag.String("code", "", "dummy verification code appended to the password")
	timeout := flag.Duration("timeout", 2*time.Minute, "wall clock budget for opening the runtime")
	flag.Parse()

	bundle, err := loadBundle(*assetsDir)
	if err != nil {
		fail("assets: %v", err)
	}

	ctx, cancel := context.WithTimeout(context.Background(), *timeout)
	defer cancel()

	fmt.Fprintln(os.Stderr, "[probe] opening SAP machine...")
	started := time.Now()

	guest, err := machine.Open(ctx, bundle)
	if err != nil {
		fail("machine: %v", err)
	}
	defer func() { _ = guest.Close() }()

	fmt.Fprintf(os.Stderr, "[probe] machine open in %s\n", time.Since(started).Round(time.Millisecond))

	prepared, err := profile.Load(ctx)
	if err != nil {
		fail("profile: %v", err)
	}

	started = time.Now()

	runtime, err := emulator.OpenWithEngineAt(ctx, guest.Engine(), bundle.AppleMediaServices, prepared, guest.HeapUsed())
	if err != nil {
		fail("runtime: %v", err)
	}
	defer func() { _ = runtime.Close() }()

	fmt.Fprintf(os.Stderr, "[probe] store runtime open in %s\n", time.Since(started).Round(time.Millisecond))

	hardware := []byte{0x01, 0x02, 0x03, 0x04, 0x05, 0x06}
	record := &recorder{}

	response, err := runtime.Execute(emulator.Request{
		URL:         *endpoint,
		Method:      http.MethodPost,
		Operation:   "authenticate",
		NoRedirects: true,
		Headers: http.Header{
			"User-Agent": []string{userAgent},
		},
		Parameters: map[string]any{
			"appleId":  *appleID,
			"attempt":  "1",
			"guid":     hex.EncodeToString(hardware),
			"password": *password + strings.ReplaceAll(*code, " ", ""),
			"rmp":      "0",
			"why":      "signIn",
		},
		Sign: func([]byte) ([]byte, error) {
			return []byte("probe-signature"), nil
		},
		HardwareID: hardware,
		Transport:  record.do,
	})
	if err != nil {
		dump(record)
		fail("execute: %v", err)
	}
	defer func() { _ = response.Body.Close() }()

	dump(record)
	fmt.Printf("status: %d\n", response.StatusCode)
	fmt.Printf("response headers: %v\n", response.Header)
}

func loadBundle(dir string) (assets.Bundle, error) {
	read := func(name string) ([]byte, error) {
		return os.ReadFile(filepath.Join(dir, name))
	}

	var bundle assets.Bundle
	var err error

	if bundle.CoreFP, err = read("CoreFP"); err != nil {
		return assets.Bundle{}, err
	}

	if bundle.AppleMediaServices, err = read("AppleMediaServices"); err != nil {
		return assets.Bundle{}, err
	}

	if bundle.Commerce, err = read("commerce"); err != nil {
		return assets.Bundle{}, err
	}

	if bundle.CoreFPICXS, err = read("CoreFP.icxs"); err != nil {
		return assets.Bundle{}, err
	}

	return bundle, nil
}

func dump(record *recorder) {
	if record.request == nil {
		fmt.Println("no request reached the transport")
		return
	}

	fmt.Println("== request")
	fmt.Printf("%s %s\n", record.request.Method, record.request.URL.String())

	keys := make([]string, 0, len(record.request.Header))
	for key := range record.request.Header {
		keys = append(keys, key)
	}

	sort.Strings(keys)

	for _, key := range keys {
		fmt.Printf("%s: %s\n", key, strings.Join(record.request.Header.Values(key), ", "))
	}

	fmt.Printf("body (%d bytes):\n%s\n", len(record.body), record.body)
}

func fail(format string, args ...any) {
	fmt.Fprintf(os.Stderr, "[probe] "+format+"\n", args...)
	os.Exit(1)
}
