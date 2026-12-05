package sapbridge

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"

	"github.com/a23bc/dlipa-rebuild/sapbridge/internal/sap"
)

// PurchaseOnce sends one free-licence request using AMSPurchaseRequestEncoder.
// Input is JSON for gomobile; the result preserves the HTTP status and plist.
func (s *Signer) PurchaseOnce(inputJSON string) (string, error) {
	var input sap.PurchaseInput
	if err := json.Unmarshal([]byte(inputJSON), &input); err != nil {
		return "", fmt.Errorf("purchase input: %w", err)
	}
	if s == nil {
		return "", errors.New("purchase: signer is closed")
	}
	if _, err := input.Request(s.hardware); err != nil {
		return "", err
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.inner == nil {
		return "", errors.New("purchase: signer is closed")
	}
	image, err := appleMediaServicesImage()
	if err != nil {
		return "", err
	}
	response, err := s.inner.(interface {
		PurchaseOnce(context.Context, []byte, sap.PurchaseInput) (sap.AuthenticateResult, error)
	}).PurchaseOnce(context.Background(), image, input)
	if err != nil {
		return "", err
	}
	output, err := json.Marshal(struct {
		Status     int                 `json:"status"`
		Headers    map[string][]string `json:"headers"`
		BodyBase64 string              `json:"bodyBase64"`
		URL        string              `json:"url"`
	}{response.Status, response.Headers, base64.StdEncoding.EncodeToString(response.Body), response.URL})
	return string(output), err
}
