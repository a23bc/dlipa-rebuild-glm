package sapbridge

import "testing"

func TestPurchaseBridgeFailsBeforeLoadingAssets(t *testing.T) {
	for _, input := range []string{"{", "{}", "{\"appID\":6738967378,\"endpoint\":\"https://example.com/buyProduct\"}"} {
		if _, err := (&Signer{}).PurchaseOnce(input); err == nil {
			t.Fatal("invalid purchase was accepted")
		}
	}
	var signer *Signer
	if _, err := signer.PurchaseOnce("{}"); err == nil {
		t.Fatal("nil signer accepted a purchase")
	}
}
