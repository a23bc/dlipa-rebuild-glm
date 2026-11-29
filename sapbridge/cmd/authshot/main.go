//go:build linux

// Command authshot sends exactly one codeless authenticate request through the
// new bridge. It is a scratch probe: one request, no retry, and it prints only
// status, headers and body size -- never the body, which carries the password.
package main

import (
	"bytes"
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"net/http"
	"os"
	"strings"
	"time"

	"github.com/a23bc/dlipa-rebuild/sapbridge"
)

const (
	endpoint  = "https://buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/authenticate/"
	userAgent = "Configurator/2.21 (Macintosh; OS X 27.0.1; 26A434) AppleWebKit/0625.2.5.11.6"
	assetsDir = "/mnt/e/Projects/dlipa/dlipa-rebuild-glm/VendorAssets"
	authFile  = "/root/.dlipa_control/auth"
)

func main() {
	flag.Parse()

	email, password, err := readAuth()
	if err != nil {
		fail("auth: %v", err)
	}

	identity := make([]byte, 6)
	if _, err := rand.Read(identity); err != nil {
		fail("identity: %v", err)
	}

	guid := strings.ToUpper(hex.EncodeToString(identity))

	bag, err := fetchBag(guid)
	if err != nil {
		fail("bag: %v", err)
	}

	setup := scanValue(bag, "sign-sap-setup")
	cert := scanValue(bag, "sign-sap-setup-cert")
	version := scanNumber(scanValue(bag, "sign-sap-version"))

	fmt.Printf("guid=%s bag version=%d setup=%v cert=%v\n", guid, version, setup != "", cert != "")

	sapbridge.SetBundleDir(assetsDir)

	signer, err := sapbridge.New(setup, cert, int32(version), identity)
	if err != nil {
		fail("signer: %v", err)
	}
	defer func() { _ = signer.Close() }()

	payload, err := json.Marshal(map[string]any{
		"endpoint":  endpoint,
		"appleId":   email,
		"password":  password,
		"guid":      guid,
		"cookie":    "",
		"userAgent": userAgent,
		"timeoutMs": 60000,
	})
	if err != nil {
		fail("input: %v", err)
	}

	fmt.Printf("sending one request at %s\n", time.Now().UTC().Format(time.RFC3339))

	raw, err := signer.AuthenticateOnce(string(payload))
	if err != nil {
		fail("authenticate: %v", err)
	}

	var result struct {
		Status     int                 `json:"status"`
		Headers    map[string][]string `json:"headers"`
		BodyBase64 string              `json:"bodyBase64"`
		URL        string              `json:"url"`
	}

	if err := json.Unmarshal([]byte(raw), &result); err != nil {
		fail("result: %v", err)
	}

	body := decodeBody(result.BodyBase64)

	fmt.Printf("status=%d bytes=%d url=%s\n", result.Status, len(body), result.URL)
	fmt.Printf("content-type=%s\n", header(result.Headers, "Content-Type"))
	fmt.Printf("set-cookie-names=%s\n", cookieNames(result.Headers))
	fmt.Printf("verdict=%s\n", verdict(result.Status, body))
}

func verdict(status int, body []byte) string {
	if bytes.Contains(body, []byte("<plist")) {
		if bytes.Contains(body, []byte("BadLogin.Configurator_message")) &&
			bytes.Contains(body, []byte("<key>failureType</key><string></string>")) {
			return "APPLICATION: 2FA CHALLENGE"
		}

		if bytes.Contains(body, []byte("<key>passwordToken</key>")) {
			return "APPLICATION: TOKEN"
		}

		return "APPLICATION: plist"
	}

	if status/100 == 3 || status == http.StatusNoContent || status == http.StatusForbidden ||
		status == http.StatusNotFound || status/100 == 5 {
		return "EDGE REFUSAL"
	}

	return "OTHER"
}

func readAuth() (string, string, error) {
	data, err := os.ReadFile(authFile)
	if err != nil {
		return "", "", err
	}

	lines := strings.Split(strings.TrimRight(string(data), "\n"), "\n")
	if len(lines) < 2 {
		return "", "", fmt.Errorf("malformed auth file")
	}

	return lines[0], lines[1], nil
}

func fetchBag(guid string) ([]byte, error) {
	request, err := http.NewRequest(http.MethodGet, "https://init.itunes.apple.com/bag.xml?guid="+guid, nil)
	if err != nil {
		return nil, err
	}

	request.Header.Set("User-Agent", userAgent)

	client := &http.Client{Timeout: 30 * time.Second}

	response, err := client.Do(request)
	if err != nil {
		return nil, err
	}
	defer func() { _ = response.Body.Close() }()

	if response.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("HTTP %d", response.StatusCode)
	}

	return io.ReadAll(io.LimitReader(response.Body, 1<<20))
}

func scanValue(document []byte, key string) string {
	at := bytes.Index(document, []byte("<key>"+key+"</key>"))
	if at < 0 {
		return ""
	}

	from := bytes.Index(document[at:], []byte("<string>"))
	if from < 0 {
		return ""
	}

	rest := document[at+from+len("<string>"):]

	to := bytes.Index(rest, []byte("</string>"))
	if to < 0 {
		return ""
	}

	return string(rest[:to])
}

func scanNumber(value string) int {
	numeric := 0

	for _, digit := range value {
		if digit < '0' || digit > '9' {
			break
		}

		numeric = numeric*10 + int(digit-'0')
	}

	return numeric
}

func decodeBody(encoded string) []byte {
	decoded, err := base64.StdEncoding.DecodeString(encoded)
	if err != nil {
		return nil
	}

	return decoded
}

func header(headers map[string][]string, name string) string {
	for key, values := range headers {
		if strings.EqualFold(key, name) && len(values) > 0 {
			return values[0]
		}
	}

	return ""
}

func cookieNames(headers map[string][]string) string {
	names := make([]string, 0, 4)

	for key, values := range headers {
		if !strings.EqualFold(key, "Set-Cookie") {
			continue
		}

		for _, value := range values {
			if pair := strings.SplitN(value, "=", 2); len(pair) == 2 {
				names = append(names, pair[0])
			}
		}
	}

	return strings.Join(names, ",")
}

func fail(format string, args ...any) {
	fmt.Fprintf(os.Stderr, "[shot] "+format+"\n", args...)
	os.Exit(1)
}
