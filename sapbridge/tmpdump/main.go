package main

import (
	"context"
	"fmt"
	"os"

	"github.com/a23bc/dlipa-rebuild/sapbridge/internal/store/profile"
)

func main() {
	data, err := profile.Load(context.Background())
	if err != nil {
		panic(err)
	}

	if err = os.MkdirAll("../build/profile", 0o755); err != nil {
		panic(err)
	}

	for name, blob := range map[string][]byte{
		"pages.bin":    data.Pages,
		"metadata.bin": data.Metadata,
		"plugin.bin":   data.Plugin,
	} {
		if err = os.WriteFile("../build/profile/"+name, blob, 0o644); err != nil {
			panic(err)
		}

		fmt.Printf("%s %d bytes\n", name, len(blob))
	}
}
