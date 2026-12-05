package sapbridge

import (
	"encoding/json"
	"errors"

	"github.com/a23bc/dlipa-rebuild/sapbridge/internal/sap"
)

// PrepareVersionRequest builds one read-only version request on the existing
// Store runtime, returning its exact body and proof to the caller's transport.
// Nothing is sent or stored while the shared guest lock is held.
func (s *Signer) PrepareVersionRequest(inputJSON string) (string, error) {
	var input sap.EntDownloadInput
	if err := json.Unmarshal([]byte(inputJSON), &input); err != nil {
		return "", err
	}
	input.Purpose, input.PrepareOnly = "metadata", true
	if input.AppID <= 0 || input.ExternalVersionID == "" {
		return "", errors.New("version preparation requires explicit product/version IDs")
	}
	if s == nil {
		return "", errors.New("sapbridge: signer is closed")
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.inner == nil {
		return "", errors.New("sapbridge: signer is closed")
	}
	image, err := appleMediaServicesImage()
	if err != nil {
		return "", err
	}
	return s.inner.(interface {
		EntDownload([]byte, sap.EntDownloadInput) (string, error)
	}).EntDownload(image, input)
}
