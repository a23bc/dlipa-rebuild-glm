package sap

import (
	"bytes"
	"compress/gzip"
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/a23bc/dlipa-rebuild/sapbridge/internal/store/emulator"
	"github.com/a23bc/dlipa-rebuild/sapbridge/internal/store/profile"
)

const purchaseUserAgent = "Configurator/2.21 (Macintosh; OS X 27.0.1; 26A434) AppleWebKit/0625.2.5.11.6"

// PurchaseInput describes a free licence. The bridge owns the price and product
// type; callers cannot turn this into a paid purchase or reuse another GUID.
type PurchaseInput struct {
	Endpoint          string         `json:"endpoint"`
	GUID              string         `json:"guid"`
	DSID              string         `json:"dsid"`
	Token             string         `json:"token"`
	Storefront        string         `json:"storefront"`
	Cookie            string         `json:"cookie"`
	AppID             int64          `json:"appID"`
	PricingParameters string         `json:"pricingParameters"`
	Bag               map[string]any `json:"bag"`
}

func (input PurchaseInput) Request(hardware []byte) (emulator.Request, error) {
	endpoint, err := validatePurchaseEndpoint(input.Endpoint)
	if err != nil {
		return emulator.Request{}, err
	}
	guid, err := parseHardwareGUID(input.GUID)
	if err != nil || !bytes.Equal(guid, hardware) {
		return emulator.Request{}, errors.New("purchase: hardware identity mismatch")
	}
	dsid, err := strconv.ParseUint(input.DSID, 10, 64)
	if err != nil || dsid == 0 || dsid > 1<<63-1 {
		return emulator.Request{}, errors.New("purchase: invalid account identifier")
	}
	if input.AppID <= 0 || input.Token == "" {
		return emulator.Request{}, errors.New("purchase: product or password token is missing")
	}
	for _, value := range []string{input.Token, input.Storefront, input.Cookie} {
		if strings.ContainsAny(value, "\r\n") {
			return emulator.Request{}, errors.New("purchase: invalid header value")
		}
	}
	if input.PricingParameters != "STDQ" && input.PricingParameters != "GAME" {
		return emulator.Request{}, errors.New("purchase: unsupported pricing parameter")
	}
	headers := make(http.Header)
	headers.Set("Content-Type", "application/x-apple-plist")
	headers.Set("User-Agent", purchaseUserAgent)
	headers.Set("iCloud-DSID", input.DSID)
	headers.Set("X-Dsid", input.DSID)
	headers.Set("X-Token", input.Token)
	headers.Set("X-Apple-Store-Front", input.Storefront)
	if input.Cookie != "" {
		headers.Set("Cookie", input.Cookie)
	}
	bag := input.Bag
	if len(bag) == 0 {
		bag = map[string]any{"buyProduct": endpoint}
	}
	return emulator.Request{
		URL: endpoint, Method: http.MethodPost, Operation: "purchase", Format: "xml",
		NoRedirects: true, Headers: headers, Bag: bag, HardwareID: hardware,
		Parameters: map[string]any{
			"appExtVrsId": "0", "hasAskedToFulfillPreorder": "true",
			"buyWithoutAuthorization": "true", "hasDoneAgeCheck": "true",
			"guid": strings.ToUpper(input.GUID), "needDiv": "0",
			"origPage":         "Software-" + strconv.FormatInt(input.AppID, 10),
			"origPageLocation": "Buy", "price": "0",
			"pricingParameters": input.PricingParameters, "productType": "C",
			"salableAdamId": input.AppID,
		},
	}, nil
}

// PurchaseOnce uses the same native encoder as upstream's purchase operation.
// Reuse a resident guest, keeping purchase off the SAP engine before kbsync.
// The purchase encoder owns its authentication markers and client headers; it
// does not request a new Store AMD proof or a SAP action signature.
func (s *Signer) PurchaseOnce(ctx context.Context, image []byte, input PurchaseInput) (AuthenticateResult, error) {
	if s == nil {
		return AuthenticateResult{}, errors.New("purchase: signer is closed")
	}
	request, err := input.Request(s.hardware)
	if err != nil {
		return AuthenticateResult{}, err
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closed || s.machine == nil {
		return AuthenticateResult{}, errors.New("purchase: signer is closed")
	}
	if len(image) < 4 {
		return AuthenticateResult{}, errors.New("purchase: AppleMediaServices image is missing")
	}
	runtime := s.authRuntime
	if runtime == nil {
		runtime = s.storeRuntime
	}
	if runtime == nil {
		prepared, loadErr := profile.Load(ctx)
		if loadErr != nil {
			return AuthenticateResult{}, fmt.Errorf("purchase: load profile: %w", loadErr)
		}
		runtime, err = emulator.Open(ctx, image, prepared)
		if err != nil {
			return AuthenticateResult{}, fmt.Errorf("purchase: open runtime: %w", err)
		}
		s.authRuntime = runtime
	}
	client := &http.Client{Timeout: 60 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error {
		return http.ErrUseLastResponse
	}}
	return executePurchase(runtime, request, client.Do)
}

type purchaseExecutor interface {
	Execute(emulator.Request) (*http.Response, error)
}

func executePurchase(runtime purchaseExecutor, input emulator.Request, transport func(*http.Request) (*http.Response, error)) (AuthenticateResult, error) {
	input.Transport = transport
	response, err := runtime.Execute(input)
	if err != nil {
		return AuthenticateResult{}, fmt.Errorf("purchase: execute: %w", err)
	}
	defer response.Body.Close()
	reader := io.Reader(response.Body)
	// The guest normally decodes the response. Finance errors can return its
	// original compressed bytes, which upstream's backend decompresses here.
	if strings.EqualFold(response.Header.Get("Content-Encoding"), "gzip") {
		decoded, decodeErr := gzip.NewReader(response.Body)
		if decodeErr != nil {
			return AuthenticateResult{}, fmt.Errorf("purchase: gzip response: %w", decodeErr)
		}
		defer decoded.Close()
		reader = decoded
	}
	body, err := io.ReadAll(io.LimitReader(reader, maxAuthBody+1))
	if err != nil {
		return AuthenticateResult{}, fmt.Errorf("purchase: read response: %w", err)
	}
	if len(body) > maxAuthBody {
		return AuthenticateResult{}, errors.New("purchase: response exceeds size limit")
	}
	result := AuthenticateResult{Status: response.StatusCode, Headers: response.Header, Body: body, URL: input.URL}
	if response.Request != nil && response.Request.URL != nil {
		result.URL = response.Request.URL.String()
	}
	return result, nil
}

func validatePurchaseEndpoint(raw string) (string, error) {
	parsed, err := url.Parse(raw)
	if err != nil || parsed.Scheme != "https" || parsed.User != nil || parsed.Fragment != "" || parsed.RawPath != "" {
		return "", errors.New("purchase: invalid endpoint")
	}
	if parsed.Port() != "" && parsed.Port() != "443" {
		return "", errors.New("purchase: invalid endpoint port")
	}
	host := strings.ToLower(parsed.Hostname())
	if host != "buy.itunes.apple.com" {
		pod, ok := strings.CutSuffix(host, "-buy.itunes.apple.com")
		if !ok || !strings.HasPrefix(pod, "p") {
			return "", errors.New("purchase: invalid endpoint host")
		}
		if _, err := strconv.ParseUint(strings.TrimPrefix(pod, "p"), 10, 32); err != nil {
			return "", errors.New("purchase: invalid endpoint pod")
		}
	}
	switch strings.TrimRight(parsed.Path, "/") {
	case "/WebObjects/MZFinance.woa/wa/buyProduct", "/WebObjects/MZBuy.woa/wa/buyProduct":
		return parsed.String(), nil
	default:
		return "", errors.New("purchase: invalid endpoint path")
	}
}
