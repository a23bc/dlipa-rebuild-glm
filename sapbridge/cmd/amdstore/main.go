//go:build linux

// Command amdstore is a bench oracle. Given the anisette state saved by
// amdcat, it runs the Store's type-2 proof (AMS + com.apple.adid) and writes
// the resulting headers where authlogin can pick them up.
package main

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"flag"
	"fmt"
	"net"
	"os"
	"sort"
	"strings"
	"time"

	"github.com/a23bc/dlipa-rebuild/sapbridge/internal/storeauth"
)

const (
	endpoint = "https://buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/authenticate/"
	input    = "/root/.dlipa_control/ours-anisette.json"
	output   = "/root/.dlipa_control/ours-store-amd.json"
)

type saved struct {
	Headers map[string]string `json:"headers"`
	State   string            `json:"state"`
}

func main() {
	statePath := flag.String("state", input, "base64 state file, or the amdcat json")
	rawState := flag.Bool("raw", false, "the file is already base64 state")
	flag.Parse()

	data, err := os.ReadFile(*statePath)
	if err != nil {
		fail("read state: %v", err)
	}

	var state []byte

	if *rawState {
		state = []byte(strings.TrimSpace(string(data)))
	} else {
		var in saved
		if err := json.Unmarshal(data, &in); err != nil {
			fail("decode state: %v", err)
		}

		state, err = base64.StdEncoding.DecodeString(in.State)
		if err != nil {
			fail("state base64: %v", err)
		}
	}

	mac := strings.TrimSpace(os.Getenv("AMD_MAC"))
	if mac == "" {
		raw, err := os.ReadFile("/sys/class/net/eth0/address")
		if err != nil {
			fail("mac: %v", err)
		}

		mac = strings.TrimSpace(string(raw))
	}

	hardware, err := net.ParseMAC(mac)
	if err != nil {
		fail("parse mac %q: %v", mac, err)
	}

	fmt.Printf("state=%d hardware=%d\n", len(state), len(hardware))

	started := time.Now()

	headers, next, err := storeauth.StoreAMDHeaders(context.Background(), state, endpoint, hardware)
	if err != nil {
		fail("store amd: %v", err)
	}

	names := make([]string, 0, len(headers))
	for name := range headers {
		names = append(names, name)
	}

	sort.Strings(names)

	fmt.Printf("store headers=%d in %s\n", len(headers), time.Since(started).Round(time.Millisecond))

	for _, name := range names {
		fmt.Printf("%s=%d\n", name, len(headers[name]))
	}

	out, err := json.Marshal(saved{
		Headers: headers,
		State:   base64.StdEncoding.EncodeToString(next),
	})
	if err != nil {
		fail("encode: %v", err)
	}

	if err := os.WriteFile(output, out, 0o600); err != nil {
		fail("write: %v", err)
	}

	fmt.Println("saved " + output)
}

func fail(format string, args ...any) {
	fmt.Fprintf(os.Stderr, "[amdstore] "+format+"\n", args...)
	os.Exit(1)
}
