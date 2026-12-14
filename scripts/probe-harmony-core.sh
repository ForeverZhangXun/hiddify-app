#!/usr/bin/env bash
# A build probe only: it does not package the desktop entry as a functioning OHOS VPN.
set -euo pipefail

usage() {
  echo "Usage: $0 <OHOS native SDK directory> <new output directory> [core checkout [--foreground]]" >&2
}
[[ $# -ge 2 && $# -le 4 ]] || { usage; exit 2; }
repo="$(cd "$(dirname "$0")/.." && pwd -P)"

sdk="$(cd "$1" && pwd -P)"
out="$2"
core="${3:-}"
go_bin="${GO:-go}"
mode="${4:-}"
[[ -z "$mode" || "$mode" == "--foreground" ]] || { usage; exit 2; }

[[ -x "$sdk/llvm/bin/clang" && -x "$sdk/llvm/bin/llvm-readelf" && -d "$sdk/sysroot" ]] || {
  echo 'The DevEco native SDK must contain Clang, llvm-readelf and sysroot.' >&2
  exit 2
}
command -v "$go_bin" >/dev/null
"$go_bin" version
mkdir "$out"
out="$(cd "$out" && pwd -P)"

# Go uses the Linux arm64 target. C headers and the linker must come from the
# OHOS SDK, not from a Linux or Android sysroot.
cat > "$out/ohos-cc" <<EOF
#!/bin/sh
exec "$sdk/llvm/bin/clang" --target=aarch64-linux-ohos --sysroot="$sdk/sysroot" "\$@"
EOF
cat > "$out/ohos-cxx" <<EOF
#!/bin/sh
exec "$sdk/llvm/bin/clang++" --target=aarch64-linux-ohos --sysroot="$sdk/sysroot" "\$@"
EOF
chmod 700 "$out/ohos-cc" "$out/ohos-cxx"
export GOOS=linux GOARCH=arm64 CGO_ENABLED=1 GOTOOLCHAIN=local
export CC="$out/ohos-cc" CXX="$out/ohos-cxx"
export CGO_LDFLAGS="-Wl,-z,max-page-size=16384"
export GOFLAGS="${GOFLAGS:--p=6}"

validate_elf() {
  if ! "$sdk/llvm/bin/llvm-readelf" -h -d --version-info "$1" > "$1.elf.txt"; then
    return 1
  fi
  grep -q 'Machine:.*AArch64' "$1.elf.txt" &&
    grep -q 'Shared library: \[libc\.so\]' "$1.elf.txt" &&
    ! grep -Eq 'GLIBC_|libc\.so\.6|ld-linux-aarch64' "$1.elf.txt"
}

validate_dlopen_tls() {
  "$sdk/llvm/bin/llvm-readelf" -d -rW "$1" > "$1.tls.txt" || return 1
  if grep -Eq '(STATIC_TLS|R_AARCH64_TLS_TPREL)' "$1.tls.txt" ||
      ! grep -q 'R_AARCH64_TLSDESC' "$1.tls.txt"; then
    echo "Not safe for dlopen on HarmonyOS: $1 (use scripts/prepare-harmony-go.sh)." >&2
    return 1
  fi
}

cat > "$out/smoke.go" <<'EOF'
package main

import "C"

//export hiddifyHarmonyCgoProbe
func hiddifyHarmonyCgoProbe() C.int { return 1 }

func main() {}
EOF
"$go_bin" build -trimpath -buildmode=c-shared -o "$out/libohos_probe.so" "$out/smoke.go"
validate_elf "$out/libohos_probe.so"
if [[ "$mode" == "--foreground" ]]; then
  validate_dlopen_tls "$out/libohos_probe.so"
fi
echo "PASS: OHOS arm64 cgo shared-library link probe: $out/libohos_probe.so"

if [[ -z "$core" ]]; then
  exit 0
fi

cd -P "$core"
[[ -f go.mod && -f ray2sing/go.mod && -f hiddify-sing-box/go.mod &&
   -f hiddify-sing-box/replace/sing/go.mod ]] || {
  echo 'Populate the pinned Hiddify Core checkout and recursive submodules first.' >&2
  exit 2
}

# This is the existing desktop C-shared entry point. It deliberately does not
# claim to be the mobile VPN entry point or register an extension ability.
tags='with_gvisor,with_quic,with_wireguard,with_utls,with_clash_api,with_grpc,tfogo_checklinkname0,with_conntrack,with_musl'
if [[ "$mode" == "--foreground" ]]; then
  lib="$out/libhiddify_core.so"
  overlay="$(python3 "$repo/scripts/prepare-harmony-tun-overlay.py" "$PWD" "$out")"
  "$go_bin" build -overlay="$overlay" -mod=readonly -trimpath -buildmode=c-shared \
    -ldflags='-s -w -checklinkname=0' -tags="$tags" -o "$lib" \
    "$repo/ohos/native/foreground/main.go" "$repo/ohos/native/foreground/vpn.go" \
    "$repo/ohos/native/foreground/vpn_network.go" "$repo/ohos/native/foreground/vpn_tun.go"
  # Confirm that Go actually used the overlay even when the checkout was
  # reached through a symlink (e.g. /tmp on macOS).
  if ! LC_ALL=C grep -aFq 'invalid system TUN descriptor or name' "$lib"; then
    echo 'HarmonyOS TUN overlay not linked in the native core.' >&2
    exit 1
  fi
  validate_elf "$lib"
  validate_dlopen_tls "$lib"
  "$sdk/llvm/bin/llvm-readelf" --dyn-syms --wide "$lib" > "$lib.symbols.txt"
  for symbol in setup freeString GetServerPublicKey AddGrpcClientPublicKey ohosVpnSetup ohosVpnCertificate ohosVpnTakeRequest ohosVpnAnswer ohosVpnStop ohosVpnFailed; do
    grep -Eq "[[:space:]]${symbol}$" "$lib.symbols.txt"
  done
  echo "PASS: authenticated foreground core for OHOS arm64: $lib"
  echo 'The VPN entry point must be called only by the OHOS VPN extension.'
  exit 0
fi

"$go_bin" build -mod=readonly -trimpath -buildmode=c-shared -ldflags='-checklinkname=0' \
  -tags="$tags" -o "$out/libhiddify_core_probe.so" ./platform/desktop
validate_elf "$out/libhiddify_core_probe.so"
echo "PASS: Hiddify Core c-shared link probe: $out/libhiddify_core_probe.so"
echo 'No VPN capability is implied. This library is not copied into the application.'
