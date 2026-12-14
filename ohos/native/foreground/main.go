// This is the foreground profile/configuration core, not a VPN or tunnel entry point.
package main

/*
#include <stdbool.h>
#include <stdlib.h>
*/
import "C"

import (
	"errors"
	"net"
	"strconv"
	"unsafe"

	hcore "github.com/hiddify/hiddify-core/v2/hcore"
)

func main() {}

func ownedError(err error) *C.char {
	if err == nil {
		return C.CString("")
	}
	return C.CString(err.Error())
}

func validateForeground(mode hcore.SetupMode, listen string) error {
	if mode != hcore.SetupMode_GRPC_NORMAL {
		return errors.New("the HarmonyOS foreground core requires authenticated gRPC")
	}
	host, portString, err := net.SplitHostPort(listen)
	port, invalidPort := strconv.ParseUint(portString, 10, 16)
	if err != nil || invalidPort != nil || host != "127.0.0.1" || port == 0 {
		return errors.New("the HarmonyOS foreground core must listen on IPv4 loopback")
	}
	return nil
}

//export setup
func setup(baseDir, workingDir, tempDir *C.char, mode C.int, listen, secret *C.char, statusPort C.longlong, debug C.bool) *C.char {
	setupMode := hcore.SetupMode(mode)
	address := C.GoString(listen)
	if err := validateForeground(setupMode, address); err != nil {
		return ownedError(err)
	}
	// Do not start the optional debug HTTP endpoint on a user's phone.
	return ownedError(hcore.Setup(&hcore.SetupRequest{
		BasePath: C.GoString(baseDir), WorkingDir: C.GoString(workingDir), TempDir: C.GoString(tempDir),
		Listen: address, Secret: C.GoString(secret), Mode: setupMode,
	}, nil))
}

//export GetServerPublicKey
func GetServerPublicKey() *C.char {
	return C.CString(string(hcore.GetGrpcServerPublicKey()))
}

//export AddGrpcClientPublicKey
func AddGrpcClientPublicKey(publicKey *C.char) *C.char {
	if publicKey == nil {
		return ownedError(errors.New("missing client certificate"))
	}
	return ownedError(hcore.AddGrpcClientPublicKey([]byte(C.GoString(publicKey))))
}

//export freeString
func freeString(value *C.char) {
	C.free(unsafe.Pointer(value))
}
