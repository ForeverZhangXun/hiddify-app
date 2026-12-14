#!/usr/bin/env bash
set -euo pipefail
[[ $# == 2 ]] || { echo "Usage: $0 <OHOS native SDK directory> <core output directory>" >&2; exit 2; }
repo="$(cd "$(dirname "$0")/.." && pwd -P)"
sdk="$(cd "$1" && pwd -P)"
out="$(cd "$2" && pwd -P)"
"$sdk/llvm/bin/clang++" --target=aarch64-linux-ohos --sysroot="$sdk/sysroot" \
  -std=c++17 -O2 -Wall -Wextra -Wno-missing-field-initializers -fPIC -shared -static-libstdc++ \
  -Wl,-z,defs,-z,max-page-size=16384,-soname,libhiddify_vpn_bridge.so \
  "$repo/ohos/entry/src/main/cpp/vpn_bridge.cpp" -L"$out" -lhiddify_core -lace_napi.z \
  -o "$out/libhiddify_vpn_bridge.so"
"$sdk/llvm/bin/llvm-readelf" -d "$out/libhiddify_vpn_bridge.so" > "$out/vpn-bridge.elf.txt"
grep -F 'Shared library: [libhiddify_core.so]' "$out/vpn-bridge.elf.txt"
