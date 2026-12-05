package sapbridge

import (
	"encoding/base64"
	"encoding/json"
	"testing"

	"github.com/a23bc/dlipa-rebuild/sapbridge/internal/sap"
)

func TestVersionPreparationFailsBeforeOpeningGuest(t *testing.T) {
	for _, input := range []string{
		`{`,
		`{"appID":6738967378}`,
		`{"appID":0,"externalVersionID":"100"}`,
		`{"appID":6738967378,"externalVersionID":"100","anisetteState":"invalid base64"}`,
	} {
		if _, err := (&Signer{}).PrepareVersionRequest(input); err == nil {
			t.Fatalf("invalid input was accepted: %s", input)
		}
	}
	var signer *Signer
	if _, err := signer.PrepareVersionRequest(`{"appID":6738967378,"externalVersionID":"100"}`); err == nil {
		t.Fatal("nil signer accepted a metadata request")
	}
}

// This is the wire contract decoded by Swift. HTTP body bytes must survive JSON
// unchanged, including non-text bytes; no download result should be fabricated.
func TestPreparedVersionWireContract(t *testing.T) {
	wantBody := []byte{0, 0xff, '<', 'p', 'l', 'i', 's', 't', '>'}
	result := sap.EntDownloadResult{PreparedRequest: &sap.PreparedVersionRequest{
		URL: "https://downloaddispatch.itunes.apple.com/metadata", Method: "POST",
		Headers: map[string]string{"X-Token": "fixture"}, Body: wantBody,
	}}
	encoded, err := json.Marshal(result)
	if err != nil {
		t.Fatal(err)
	}
	var decoded struct {
		PreparedRequest struct {
			URL, Method, BodyBase64 string
			Headers                 map[string]string
		}
	}
	if err := json.Unmarshal(encoded, &decoded); err != nil {
		t.Fatal(err)
	}
	body, err := base64.StdEncoding.DecodeString(decoded.PreparedRequest.BodyBase64)
	if err != nil || string(body) != string(wantBody) {
		t.Fatalf("request body changed across bridge: %x, %v", body, err)
	}
	if decoded.PreparedRequest.Method != "POST" || decoded.PreparedRequest.Headers["X-Token"] != "fixture" {
		t.Fatal("prepared envelope no longer matches the Swift decoder")
	}
}
