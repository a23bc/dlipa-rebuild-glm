package emulator

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/a23bc/dlipa-rebuild/sapbridge/internal/store/profile"
	"howett.net/plist"
)

// The transport is a recorder: this test never sends account credentials or a
// purchase to Apple. Supply the pinned image to exercise the actual encoder.
func TestPurchaseNativeEncodingOffline(t *testing.T) {
	dir := os.Getenv("DSH_SAP_ASSET_DIR")
	if dir == "" {
		t.Skip("set DSH_SAP_ASSET_DIR to exercise the pinned purchase encoder offline")
	}
	image, err := os.ReadFile(filepath.Join(dir, "AppleMediaServices"))
	if err != nil {
		t.Fatal(err)
	}
	prepared, err := profile.Load(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	guest, err := Open(context.Background(), image, prepared)
	if err != nil {
		t.Fatal(err)
	}
	defer guest.Close()
	input := Request{
		URL:    "https://p22-buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/buyProduct",
		Method: http.MethodPost, Operation: "purchase", Format: "xml", NoRedirects: true,
		HardwareID: []byte{2, 0, 0, 0, 0, 1},
		Headers: http.Header{"X-Dsid": {"1234567890"}, "X-Token": {"fixture-password-token"},
			"X-Apple-Store-Front": {"143480-2,34"},
			"User-Agent":          {"Configurator/2.21 (Macintosh; OS X 27.0.1; 26A434) AppleWebKit/0625.2.5.11.6"}},
		Bag: map[string]any{"buyProduct": "https://buy.itunes.apple.com/WebObjects/MZBuy.woa/wa/buyProduct"},
		Parameters: map[string]any{
			"appExtVrsId": "0", "hasAskedToFulfillPreorder": "true",
			"buyWithoutAuthorization": "true", "hasDoneAgeCheck": "true",
			"guid": "020000000001", "needDiv": "0",
			"origPage": "Software-6738967378", "origPageLocation": "Buy",
			"price": "0", "pricingParameters": "STDQ",
			"productType": "C", "salableAdamId": int64(6738967378),
		},
	}
	// A login leaves these adapters installed on the resident guest.
	guest.installStoreAMDAdapter()
	session, account, err := guest.PrepareAuthenticate()
	if err != nil {
		t.Fatal(err)
	}
	authResponse, err := guest.Execute(Request{
		URL: "https://auth.itunes.apple.com/auth/v1/native", Method: http.MethodPost,
		Operation: "authenticate", NoRedirects: true, Session: session, Account: account,
		HardwareID: input.HardwareID, Bag: input.Bag,
		Headers:    http.Header{"User-Agent": {input.Headers.Get("User-Agent")}},
		Parameters: map[string]any{"appleId": "fixture@example.invalid", "password": "fixture-password", "guid": "020000000001", "attempt": "1", "why": "signIn"},
		Sign:       func([]byte) ([]byte, error) { return []byte("offline-fixture-signature"), nil },
		Transport: func(request *http.Request) (*http.Response, error) {
			if request.URL.Hostname() != "auth.itunes.apple.com" {
				t.Fatal("unexpected authentication fixture route")
			}
			return &http.Response{StatusCode: 200, Header: http.Header{"Content-Type": {"application/x-apple-plist"}},
				Body: io.NopCloser(strings.NewReader("<plist><dict><key>dsPersonId</key><string>1234567890</string><key>passwordToken</key><string>fixture-password-token</string></dict></plist>")), Request: request}, nil
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	_ = authResponse.Body.Close()
	previousCorrelation := ""
	step, sends := 0, 0
	transportFailure := errors.New("offline purchase fixture transport failed")
	input.Transport = func(request *http.Request) (*http.Response, error) {
		sends++
		body, readErr := io.ReadAll(request.Body)
		if readErr != nil {
			t.Fatal(readErr)
		}
		var values map[string]any
		if _, decodeErr := plist.Unmarshal(body, &values); decodeErr != nil {
			t.Fatal(decodeErr)
		}
		for _, key := range []string{"price", "productType", "salableAdamId", "guid", "pricingParameters"} {
			if fmt.Sprint(values[key]) != fmt.Sprint(input.Parameters[key]) {
				t.Fatalf("native encoder changed %s", key)
			}
		}
		if fmt.Sprint(values["hasBeenAuthedForBuy"]) != "true" {
			t.Fatal("native authenticated-buy marker is missing")
		}
		correlation, _ := values["clientCorrelationKey"].(string)
		if correlation == "" || correlation == previousCorrelation {
			t.Fatal("native correlation key is missing or reused")
		}
		previousCorrelation = correlation
		for _, key := range []string{"X-Dsid", "X-Token", "Cookie", "X-Apple-Store-Front", "User-Agent"} {
			if request.Header.Get(key) != input.Headers.Get(key) {
				t.Fatalf("account credential or client header leaked across requests: %s", key)
			}
		}
		if request.Header.Get("X-Apple-Client-Application") == "" || request.URL.String() != input.URL {
			t.Fatal("native client identity or pod routing is missing")
		}
		if request.Header.Get("X-Apple-ActionSignature") != "" {
			t.Fatal("purchase unexpectedly acquired a SAP signature")
		}
		if step == 1 {
			return nil, transportFailure
		}
		bodyText := "<plist version=\"1.0\"><dict><key>jingleDocType</key><string>purchaseSuccess</string><key>status</key><integer>0</integer></dict></plist>"
		if step == 2 {
			bodyText = "<plist version=\"1.0\"><dict><key>failureType</key><string>2002</string></dict></plist>"
		}
		return &http.Response{StatusCode: http.StatusOK, Header: http.Header{"Content-Type": {"application/x-apple-plist"}}, Body: io.NopCloser(strings.NewReader(bodyText)), Request: request}, nil
	}
	for step = 0; step < 4; step++ {
		if step >= 2 {
			input.Headers.Set("X-Dsid", "9876543210")
			input.Headers.Set("X-Token", "fixture-account-b-token")
			input.Headers.Set("X-Apple-Store-Front", "143441-1,34")
		}
		if step == 0 {
			input.Headers.Set("Cookie", "fixture=account-a")
		} else {
			input.Headers.Del("Cookie")
		}
		response, executeErr := guest.Execute(input)
		if step == 1 {
			if !errors.Is(executeErr, transportFailure) {
				t.Fatalf("transport failure was hidden: %v", executeErr)
			}
			continue
		}
		if executeErr != nil {
			t.Fatal(executeErr)
		}
		body, readErr := io.ReadAll(response.Body)
		_ = response.Body.Close()
		if readErr != nil || response.StatusCode != http.StatusOK {
			t.Fatalf("response: status %d, %v", response.StatusCode, readErr)
		}
		if step == 2 && !strings.Contains(string(body), "2002") {
			t.Fatal("native session hid the credential refusal")
		}
		if step != 2 && !strings.Contains(string(body), "purchaseSuccess") {
			t.Fatal("native session did not preserve confirmation")
		}
	}
	if sends != 4 {
		t.Fatalf("unexpected native purchase retries: %d sends", sends)
	}
}

// A failed new exchange must never inherit a previous purchaseSuccess. Clearing
// the runtime's response slot must also leave caller-owned streams readable.
func TestExecuteDoesNotReuseAnEarlierResponse(t *testing.T) {
	stream := &purchaseTestStream{Reader: strings.NewReader("previous stream")}
	previous := &http.Response{StatusCode: 200, Body: stream}
	guest := &Runtime{lastResponse: previous}
	_, err := guest.Execute(Request{Transport: http.DefaultClient.Do})
	if err == nil || guest.lastResponse != nil {
		t.Fatal("failed request retained the previous successful response")
	}
	body, err := io.ReadAll(previous.Body)
	if err != nil || stream.closed || string(body) != "previous stream" {
		t.Fatal("clearing response ownership closed the caller's stream")
	}
}

type purchaseTestStream struct {
	io.Reader
	closed bool
}

func (stream *purchaseTestStream) Close() error {
	stream.closed = true
	return nil
}
