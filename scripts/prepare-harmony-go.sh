#!/usr/bin/env bash
# Prepare an isolated Go 1.27.5 toolchain for dynamically loading arm64 OHOS libraries.
set -euo pipefail
[[ $# == 2 ]] || { echo "Usage: $0 <unmodified Go 1.27.5 root> <new output directory>" >&2; exit 2; }
source_root="$(cd "$1" && pwd -P)"
[[ "$(head -n1 "$source_root/VERSION")" == "go1.27.5" && -x "$source_root/bin/go" ]]
mkdir "$2"
out="$(cd "$2" && pwd -P)"
patch="$out/non-glibc-tls.diff"
# Go review CL 696635, mirrored by GitHub PR 75048; not in upstream Go 1.27.5.
# This snapshot corresponds to commit 1a087d05b5cf9573876b18812d8d5516f16bbe57.
# A local snapshot can be supplied for offline builds; it is still hash-checked.
if [[ -n "${OHOS_GO_PATCH:-}" ]]; then
  cp "$OHOS_GO_PATCH" "$patch"
else
  curl --fail --silent --show-error --location --max-time 60 \
    https://github.com/golang/go/pull/75048.diff -o "$patch"
fi
(cd "$out" && echo '64bb64ecb2f8e55380fa45bdadc71ecf72b350f652a489dc3b0b5148b532fce0  non-glibc-tls.diff' | shasum -a 256 -c -)
mkdir "$out/go"
cp -R "$source_root/." "$out/go/"
cd "$out/go"
git apply --exclude=src/runtime/cgo/callbacks.go --exclude=src/runtime/cgo/gcc_unix.c \
  --exclude='*test*' --include='src/*' "$patch"

# Two runtime/cgo files moved since the review's base. Preserve the Go
# 1.27 code and transplant only the pinned additions, with Linux-only linkage.
python3 - "$patch" <<'PY'
import sys
from pathlib import Path

patch = Path(sys.argv[1]).read_text()

def new_lines(filename):
    start = f"diff --git a/{filename} b/{filename}\n"
    section = patch.split(start, 1)[1].split("\ndiff --git ", 1)[0]
    return ["\n".join(line[1:] for line in hunk.splitlines()
                      if line.startswith("+"))
            for hunk in section.split("\n@@ ")[1:]]

gcc = Path("src/runtime/cgo/gcc_unix.c")
source = gcc.read_text()
markers = ("static void (*setg_gcc)(void*);", "\tif (x_cgo_inittls) {")
additions = new_lines(str(gcc))
assert len(additions) == len(markers)
for marker, addition in zip(markers, additions):
    assert source.count(marker) == 1
    source = source.replace(marker, addition + "\n" + marker, 1)
gcc.write_text(source)
callbacks = Path("src/runtime/cgo/callbacks.go")
license_header = callbacks.read_text().split("\n\n", 1)[0]
addition, = new_lines(str(callbacks))
Path("src/runtime/cgo/dlopen_linux.go").write_text(
    license_header + '\n\npackage cgo\n\nimport _ "unsafe"\n' + addition + "\n")
PY

(cd src && GOROOT_BOOTSTRAP="$source_root" ./make.bash --no-banner)
"$out/go/bin/go" version
echo "Use GO=$out/go/bin/go for the OHOS foreground build."
