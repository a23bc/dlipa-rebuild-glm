//go:build linux

// Command adispike asks this tree — not the feat line — for one set of anisette
// headers. It is the gate for the ModernADI port: if this prints OTP/MID
// lengths, the machine and storeauth code in this branch can provision an
// identity on its own.
package main

import (
	"encoding/base64"
	"encoding/json"
	"fmt"
	"os"
	"sort"
	"time"

	"github.com/a23bc/dlipa-rebuild/sapbridge"
)

func main() {
	started := time.Now()

	response, err := sapbridge.NewAnisette().Headers("")
	if err != nil {
		fmt.Fprintln(os.Stderr, "[adispike] anisette:", err)
		os.Exit(1)
	}

	var result struct {
		Headers map[string]string `json:"headers"`
		State   string            `json:"state"`
	}
	if err := json.Unmarshal([]byte(response), &result); err != nil {
		fmt.Fprintln(os.Stderr, "[adispike] decode:", err)
		os.Exit(1)
	}
	state, err := base64.StdEncoding.DecodeString(result.State)
	if err != nil {
		fmt.Fprintln(os.Stderr, "[adispike] state:", err)
		os.Exit(1)
	}
	headers := result.Headers

	names := make([]string, 0, len(headers))
	for name := range headers {
		names = append(names, name)
	}

	sort.Strings(names)

	fmt.Printf("state=%d bytes, %s\n", len(state), time.Since(started).Round(time.Millisecond))

	for _, name := range names {
		fmt.Printf("%s=%d\n", name, len(headers[name]))
	}

	if err := os.WriteFile("/root/.dlipa_control/ours-anisette.json", []byte(response), 0o600); err != nil {
		fmt.Fprintln(os.Stderr, "[adispike] write:", err)
		os.Exit(1)
	}

	fmt.Println("saved /root/.dlipa_control/ours-anisette.json")
}
