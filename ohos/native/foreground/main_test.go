package main

import (
	"testing"

	hcore "github.com/hiddify/hiddify-core/v2/hcore"
)

func TestValidateForeground(t *testing.T) {
	for _, tc := range []struct {
		name    string
		mode    hcore.SetupMode
		address string
		ok      bool
	}{
		{"authenticated loopback", hcore.SetupMode_GRPC_NORMAL, "127.0.0.1:17078", true},
		{"insecure mode", hcore.SetupMode_GRPC_NORMAL_INSECURE, "127.0.0.1:17078", false},
		{"wildcard", hcore.SetupMode_GRPC_NORMAL, "0.0.0.0:17078", false},
		{"non loopback", hcore.SetupMode_GRPC_NORMAL, "192.0.2.10:17078", false},
		{"empty port", hcore.SetupMode_GRPC_NORMAL, "127.0.0.1:", false},
		{"port zero", hcore.SetupMode_GRPC_NORMAL, "127.0.0.1:0", false},
		{"invalid port", hcore.SetupMode_GRPC_NORMAL, "127.0.0.1:65536", false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if err := validateForeground(tc.mode, tc.address); (err == nil) != tc.ok {
				t.Fatalf("unexpected result: %v", err)
			}
		})
	}
}
