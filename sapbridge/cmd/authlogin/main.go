//go:build linux

// Command authlogin runs the two-step sign-in through the new bridge: one
// codeless request, wait for a fresh code, one code request. It is a scratch
// probe and prints only status, headers and body keys -- never the body.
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
	"net"
	"net/http"
	"os"
	"sort"
	"strings"
	"time"

	"github.com/a23bc/dlipa-rebuild/sapbridge"
	"howett.net/plist"
)

const (
	defaultEndpoint = "https://auth.itunes.apple.com/auth/v1/native"
	userAgent       = "Configurator/2.21 (Macintosh; OS X 27.0.1; 26A434) AppleWebKit/0625.2.5.11.6"
	assetsDir       = "/root/.cache/ipatool/sap/apple-assets-macos-27-26A434-arm64-v4"
	authFile        = "/root/.dlipa_control/auth"
)

type answer struct {
	Status     int                 `json:"status"`
	Headers    map[string][]string `json:"headers"`
	BodyBase64 string              `json:"bodyBase64"`
	URL        string              `json:"url"`
}

func main() {
	endpoint := flag.String("endpoint", defaultEndpoint, "authenticate endpoint")
	guidFlag := flag.String("guid", "", "guid: 'mac' or 12 hex; empty for random")
	amdPath := flag.String("amd", "/root/.dlipa_control/anisette.json", "anisette headers produced by the oracle; empty to skip")
	warm := flag.Bool("warm", false, "open the store runtime before reading the headers")
	waitAMD := flag.Bool("wait-amd", false, "wait for the amd file to be refreshed after the warm-up")
	flag.Parse()

	var extra map[string]string

	email, password, err := readAuth()
	if err != nil {
		fail("auth: %v", err)
	}

	identity := make([]byte, 6)

	switch {
	case *guidFlag == "mac":
		raw, err := os.ReadFile("/sys/class/net/eth0/address")
		if err != nil {
			fail("mac: %v", err)
		}

		parsed, err := net.ParseMAC(strings.TrimSpace(string(raw)))
		if err != nil {
			fail("mac: %v", err)
		}

		copy(identity, parsed)
	case len(*guidFlag) == 12:
		decoded, err := hex.DecodeString(*guidFlag)
		if err != nil {
			fail("guid: %v", err)
		}

		copy(identity, decoded)
	default:
		if _, err := rand.Read(identity); err != nil {
			fail("identity: %v", err)
		}
	}

	guid := strings.ToUpper(hex.EncodeToString(identity))

	bag, err := fetchBag(guid)
	if err != nil {
		fail("bag: %v", err)
	}

	bagValues := parseBag(bag)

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

	if *warm {
		fmt.Println("warming store runtime")
		if _, err := signer.WarmStoreRuntime(); err != nil {
			fail("warm: %v", err)
		}

		fmt.Println("store runtime warm")
	}

	if *waitAMD {
		before := modTime(*amdPath)
		fmt.Println("waiting for a fresh amd file")

		deadline := time.Now().Add(180 * time.Second)
		for time.Now().Before(deadline) && modTime(*amdPath) == before {
			time.Sleep(300 * time.Millisecond)
		}

		if modTime(*amdPath) == before {
			fail("amd file was not refreshed")
		}
	}

	if *amdPath != "" {
		var amdErr error
		extra, amdErr = readAMD(*amdPath)
		if amdErr != nil {
			fail("amd: %v", amdErr)
		}

		fmt.Printf("amd headers=%d\n", len(extra))
	}

	first, err := exchange(signer, *endpoint, email, password, guid, "", extra, bagValues)
	if err != nil {
		fail("first: %v", err)
	}

	body := decode(first.BodyBase64)
	fmt.Printf("first status=%d bytes=%d url=%s verdict=%s\n",
		first.Status, len(body), first.URL, verdict(first.Status, body))
	fmt.Printf("first headers=%s\n", headerNames(first.Headers))

	if verdict(first.Status, body) != "APPLICATION: 2FA CHALLENGE" {
		return
	}

	cookie := cookieHeader(first.Headers)
	pod := header(first.Headers, "pod")
	target := *endpoint

	if pod != "" {
		target = "https://p" + pod + "-buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/authenticate/"
	}

	fmt.Printf("challenge pod=%q cookies=%d names=%s\n", pod, len(strings.Split(cookie, "; ")), cookieNames(first.Headers))
	fmt.Println("enter 2FA code:")

	code, err := readLine()
	if err != nil {
		fail("code: %v", err)
	}

	second, err := exchange(signer, target, email, password+code, guid, cookie, extra, bagValues)
	if err != nil {
		fail("second: %v", err)
	}

	finalBody := decode(second.BodyBase64)

	fmt.Printf("second status=%d bytes=%d url=%s verdict=%s\n",
		second.Status, len(finalBody), second.URL, verdict(second.Status, finalBody))
	fmt.Printf("second headers=%s\n", headerNames(second.Headers))
	fmt.Printf("second keys=%s\n", keys(finalBody))
	fmt.Printf("second failureType=%q customerMessage=%q\n",
		plistValue(finalBody, "failureType"), plistValue(finalBody, "customerMessage"))
	parsed := parse(finalBody)
	fmt.Printf("second token=%v dsid=%v\n",
		parsed != nil && parsed["passwordToken"] != nil,
		parsed != nil && parsed["dsPersonId"] != nil)
}

func exchange(signer *sapbridge.Signer, endpoint, email, password, guid, cookie string, extra map[string]string, bag map[string]any) (answer, error) {
	payload, err := json.Marshal(map[string]any{
		"endpoint":     endpoint,
		"appleId":      email,
		"password":     password,
		"guid":         guid,
		"cookie":       cookie,
		"userAgent":    userAgent,
		"extraHeaders": extra,
		"bag":          bag,
		"timeoutMs":    90000,
	})
	if err != nil {
		return answer{}, err
	}

	raw, err := signer.AuthenticateOnce(string(payload))
	if err != nil {
		return answer{}, err
	}

	var result answer
	if err := json.Unmarshal([]byte(raw), &result); err != nil {
		return answer{}, err
	}

	return result, nil
}

func modTime(path string) int64 {
	info, err := os.Stat(path)
	if err != nil {
		return -1
	}

	return info.ModTime().UnixNano()
}

func parseBag(raw []byte) map[string]any {
	start := bytes.Index(raw, []byte("<plist"))
	end := bytes.Index(raw, []byte("</plist>"))
	if start < 0 || end < 0 || end < start {
		return nil
	}

	var values map[string]any
	if _, err := plist.Unmarshal(raw[start:end+len("</plist>")], &values); err != nil {
		return nil
	}

	return values
}

func readAMD(path string) (map[string]string, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}

	var saved struct {
		Headers map[string]string `json:"headers"`
	}

	if err := json.Unmarshal(data, &saved); err != nil {
		return nil, err
	}

	return saved.Headers, nil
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

func readLine() (string, error) {
	var value string

	if _, err := fmt.Scanln(&value); err != nil {
		return "", err
	}

	return strings.TrimSpace(value), nil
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

func decode(encoded string) []byte {
	value, err := base64.StdEncoding.DecodeString(encoded)
	if err != nil {
		return nil
	}

	return value
}

func verdict(status int, body []byte) string {
	parsed := parse(body)
	if parsed != nil {
		failure, _ := parsed["failureType"].(string)
		message, _ := parsed["customerMessage"].(string)
		token, _ := parsed["passwordToken"].(string)

		switch {
		case token != "":
			return "APPLICATION: TOKEN"
		case failure == "" && message == "MZFinance.BadLogin.Configurator_message":
			return "APPLICATION: 2FA CHALLENGE"
		case failure != "":
			return "APPLICATION: FAILURE " + failure
		default:
			return "APPLICATION: plist"
		}
	}

	if status/100 == 3 || status == http.StatusNoContent || status == http.StatusForbidden ||
		status == http.StatusNotFound || status/100 == 5 {
		return "EDGE REFUSAL"
	}

	return "OTHER"
}

func parse(body []byte) map[string]any {
	var parsed map[string]any

	if _, err := plist.Unmarshal(body, &parsed); err != nil {
		return nil
	}

	return parsed
}

func keys(body []byte) string {
	parsed := parse(body)
	if parsed == nil {
		return ""
	}

	names := make([]string, 0, len(parsed))
	for name := range parsed {
		names = append(names, name)
	}

	sort.Strings(names)

	return strings.Join(names, ",")
}

func plistValue(body []byte, key string) string {
	parsed := parse(body)
	if parsed == nil {
		return ""
	}

	value, _ := parsed[key].(string)

	return value
}

func header(headers map[string][]string, name string) string {
	for key, values := range headers {
		if strings.EqualFold(key, name) && len(values) > 0 {
			return values[0]
		}
	}

	return ""
}

func headerNames(headers map[string][]string) string {
	names := make([]string, 0, len(headers))
	for name := range headers {
		names = append(names, name)
	}

	sort.Strings(names)

	return strings.Join(names, ",")
}

func cookieHeader(headers map[string][]string) string {
	pairs := make([]string, 0, 8)

	for key, values := range headers {
		if !strings.EqualFold(key, "Set-Cookie") {
			continue
		}

		for _, value := range values {
			first := strings.SplitN(value, ";", 2)[0]
			if strings.Contains(first, "=") {
				pairs = append(pairs, first)
			}
		}
	}

	return strings.Join(pairs, "; ")
}

func cookieNames(headers map[string][]string) string {
	pairs := cookieHeader(headers)

	names := make([]string, 0, 8)

	for _, pair := range strings.Split(pairs, "; ") {
		if name := strings.SplitN(pair, "=", 2)[0]; name != "" {
			names = append(names, name)
		}
	}

	return strings.Join(names, ",")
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

func fail(format string, args ...any) {
	fmt.Fprintf(os.Stderr, "[login] "+format+"\n", args...)
	os.Exit(1)
}
