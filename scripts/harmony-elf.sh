# Shared ELF checks. The caller supplies sdk and a writable report directory.
validate_elf() {
  if ! "$sdk/llvm/bin/llvm-readelf" -h -d --version-info "$1" > "$out/check.elf.txt"; then
    return 1
  fi
  grep -q 'Machine:.*AArch64' "$out/check.elf.txt" &&
    grep -q 'Shared library: \[libc\.so\]' "$out/check.elf.txt" &&
    ! grep -Eq 'GLIBC_|libc\.so\.6|ld-linux-aarch64' "$out/check.elf.txt"
}

validate_dlopen_tls() {
  "$sdk/llvm/bin/llvm-readelf" -d -rW "$1" > "$out/check.tls.txt" || return 1
  if grep -Eq '(STATIC_TLS|R_AARCH64_TLS_TPREL)' "$out/check.tls.txt" ||
      ! grep -q 'R_AARCH64_TLSDESC' "$out/check.tls.txt"; then
    echo "Not safe for dlopen on HarmonyOS: $1 (use scripts/prepare-harmony-go.sh)." >&2
    return 1
  fi
}

validate_core() {
  local lib="$1" symbol
  # Confirm that Go actually used the overlay even when the checkout was
  # reached through a symlink (e.g. /tmp on macOS).
  if ! LC_ALL=C grep -aFq 'invalid system TUN descriptor or name' "$lib"; then
    echo 'HarmonyOS TUN overlay not linked in the native core.' >&2
    exit 1
  fi
  validate_elf "$lib"
  validate_dlopen_tls "$lib"
  "$sdk/llvm/bin/llvm-readelf" --dyn-syms --wide "$lib" > "$out/core.symbols.txt"
  for symbol in setup freeString GetServerPublicKey AddGrpcClientPublicKey ohosVpnSetup ohosVpnCertificate ohosVpnTakeRequest ohosVpnAnswer ohosVpnStop ohosVpnFailed; do
    grep -Eq "[[:space:]]${symbol}$" "$out/core.symbols.txt"
  done
}
