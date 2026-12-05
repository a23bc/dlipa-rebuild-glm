package sap

import (
	"bytes"
	"compress/gzip"
	"errors"
	"io"
	"net/http"
	"strings"
	"testing"

	"github.com/a23bc/dlipa-rebuild/sapbridge/internal/store/emulator"
)

func fixturePurchase() PurchaseInput {
	return PurchaseInput{Endpoint: "https://p22-buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/buyProduct",
		GUID: "020000000001", DSID: "1234567890", Token: "fixture-password-token",
		Storefront: "143480-2,34", Cookie: "fixture=account-a", AppID: 6738967378, PricingParameters: "STDQ"}
}

var fixtureHardware = []byte{2, 0, 0, 0, 0, 1}

func TestPurchaseUsesNativeOperationAndNativeLoginCredential(t *testing.T) {
	input, err := fixturePurchase().Request(fixtureHardware)
	if err != nil {
		t.Fatal(err)
	}
	if input.Operation != "purchase" || input.Body != nil || input.Sign != nil || !input.NoRedirects {
		t.Fatal("purchase must use the native encoder with no manual body, signature or automatic redirects")
	}
	if input.Parameters["price"] != "0" || input.Parameters["productType"] != "C" || input.Parameters["salableAdamId"] != int64(6738967378) {
		t.Fatal("free price or 64-bit product identifier changed")
	}
	if input.Headers.Get("X-Token") != "fixture-password-token" || input.Headers.Get("User-Agent") != purchaseUserAgent {
		t.Fatal("purchase does not match the native login credential and client version")
	}
	if input.Headers.Get("Cookie") != "fixture=account-a" || len(input.Bag) == 0 {
		t.Fatal("purchase lost its account cookie or bag")
	}
}

func TestPurchaseRejectsInvalidInputBeforeOpeningRuntime(t *testing.T) {
	for name, mutate := range map[string]func(*PurchaseInput){
		"non-free pricing": func(input *PurchaseInput) { input.PricingParameters = "PAID" },
		"missing app":      func(input *PurchaseInput) { input.AppID = 0 },
		"negative app":     func(input *PurchaseInput) { input.AppID = -1 },
		"missing token":    func(input *PurchaseInput) { input.Token = "" },
		"header injection": func(input *PurchaseInput) { input.Cookie = "fixture=1\r\nX-Test: injected" },
		"wrong machine":    func(input *PurchaseInput) { input.GUID = "020000000002" },
		"empty dsid":       func(input *PurchaseInput) { input.DSID = "" },
		"overflow dsid":    func(input *PurchaseInput) { input.DSID = "18446744073709551615" },
	} {
		t.Run(name, func(t *testing.T) {
			input := fixturePurchase()
			mutate(&input)
			if _, err := input.Request(fixtureHardware); err == nil {
				t.Fatal("invalid purchase accepted")
			}
		})
	}
}

func TestPurchaseEndpointRestriction(t *testing.T) {
	for _, endpoint := range []string{
		"https://buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/buyProduct",
		"https://p22-buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/buyProduct/?Pod=22",
		"https://p22-buy.itunes.apple.com:443/WebObjects/MZBuy.woa/wa/buyProduct",
	} {
		if _, err := validatePurchaseEndpoint(endpoint); err != nil {
			t.Errorf("valid endpoint refused: %s", endpoint)
		}
	}
	for _, endpoint := range []string{
		"http://buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/buyProduct",
		"https://buy.itunes.apple.com:8443/WebObjects/MZFinance.woa/wa/buyProduct",
		"https://user:pass@buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/buyProduct",
		"https://buy.itunes.apple.com.evil.test/WebObjects/MZFinance.woa/wa/buyProduct",
		"https://evil-buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/buyProduct",
		"https://buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/authenticate",
		"https://buy.itunes.apple.com/WebObjects/MZFinance.woa/wa/buyProduct#fragment",
	} {
		if _, err := validatePurchaseEndpoint(endpoint); err == nil {
			t.Errorf("untrusted endpoint accepted: %s", endpoint)
		}
	}
}

type purchaseExecutorFunc func(emulator.Request) (*http.Response, error)

func (execute purchaseExecutorFunc) Execute(input emulator.Request) (*http.Response, error) {
	return execute(input)
}

func TestPurchasePreservesServerFailureAndAllCookies(t *testing.T) {
	const failure = "<plist><dict><key>failureType</key><string>2002</string></dict></plist>"
	var compressed bytes.Buffer
	writer := gzip.NewWriter(&compressed)
	_, _ = writer.Write([]byte(failure))
	_ = writer.Close()
	executor := purchaseExecutorFunc(func(input emulator.Request) (*http.Response, error) {
		if input.Transport == nil {
			t.Fatal("purchase has no transport")
		}
		return &http.Response{StatusCode: 200, Header: http.Header{
			"Content-Encoding": {"gzip"}, "Set-Cookie": {"one=1", "two=2"},
		}, Body: io.NopCloser(bytes.NewReader(compressed.Bytes()))}, nil
	})
	result, err := executePurchase(executor, emulator.Request{URL: fixturePurchase().Endpoint}, http.DefaultClient.Do)
	if err != nil {
		t.Fatal(err)
	}
	if result.Status != 200 || string(result.Body) != failure || len(result.Headers["Set-Cookie"]) != 2 {
		t.Fatal("the bridge obscured a server refusal or lost cookies")
	}
}

func TestPurchaseTransportFailureIsNeverSuccess(t *testing.T) {
	want := errors.New("offline fixture transport failure")
	executor := purchaseExecutorFunc(func(emulator.Request) (*http.Response, error) { return nil, want })
	result, err := executePurchase(executor, emulator.Request{}, http.DefaultClient.Do)
	if !errors.Is(err, want) || result.Status != 0 || len(result.Body) != 0 {
		t.Fatal("a request that did not reach the server became a purchase response")
	}
}

func TestPurchaseRejectsOversizedResponse(t *testing.T) {
	executor := purchaseExecutorFunc(func(emulator.Request) (*http.Response, error) {
		return &http.Response{StatusCode: 200, Header: http.Header{}, Body: io.NopCloser(strings.NewReader(strings.Repeat("x", maxAuthBody+1)))}, nil
	})
	if _, err := executePurchase(executor, emulator.Request{}, http.DefaultClient.Do); err == nil {
		t.Fatal("oversized purchase response accepted")
	}
}
