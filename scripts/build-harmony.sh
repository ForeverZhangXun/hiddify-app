#!/usr/bin/env bash
# Build from any working directory using the dedicated Flutter OHOS SDK.
set -euo pipefail
cd "$(dirname "$0")/.."
export FLUTTER_ROOT="${FLUTTER_ROOT:-$HOME/development/flutter-ohos-3.50.0-1.4.3}"
export TOOL_HOME="${TOOL_HOME:-/Applications/DevEco-Studio.app/Contents}"
export DEVECO_SDK_HOME="${DEVECO_SDK_HOME:-$TOOL_HOME/sdk}"
export PATH="$FLUTTER_ROOT/bin:$TOOL_HOME/tools/ohpm/bin:$TOOL_HOME/tools/hvigor/bin:$TOOL_HOME/tools/node/bin:$DEVECO_SDK_HOME/default/openharmony/toolchains:$PATH"
exec python3 scripts/build-harmony.py "$@"
