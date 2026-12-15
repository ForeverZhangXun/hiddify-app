# Hiddify for HarmonyOS NEXT

The `harmony` branch builds a native HAP for **ARM64 phones**. The
[build profile](../ohos/build-profile.template.json5) sets the minimum to
**HarmonyOS 6.1.1 (API 24)** and targets API 26. The app uses the system VPN
service and currently offers VPN mode only.

A signed debug build was tested on a phone with a subscription. The phone
connected to a server, loaded web pages and kept the VPN running when the
app returned to the foreground. Wi-Fi and cellular handoffs, IPv6 and DNS
routing still need separate device tests. QR import uses the HarmonyOS
Scan Kit system UI. Camera and album recognition still need device testing.
Settings, routing rules and profile imports use the system document picker.
Selected files must be nonempty and at most 64 MiB. Settings, routing rules
and logs can be exported to a location chosen in the system save dialog.
Clipboard imports use the system paste control. Deep links and end-to-end
sharing still need device testing.

[中文快速开始](../README_cn.md#鸿蒙版快速开始) · [First connection](#first-connection)

## One-command build

Use macOS with Bash, Python 3.9+, Git, curl, shasum, Flutter OHOS
`3.50.0+ohos-1.4.3`, DevEco Studio with API 26 and stock Go 1.27.5.
The first source build needs GitHub SSH access for the recursive Core
submodules and network access for the Go patch, modules, SQLite and packages.
The script runs locally and does not install anything on a phone.

From the repository root, adjust these defaults if needed. Set `OHOS_GO_ROOT`
to the directory containing `bin/go` if the Go on PATH is a different version.

```bash
export FLUTTER_ROOT="$HOME/development/flutter-ohos-3.50.0-1.4.3"
export TOOL_HOME=/Applications/DevEco-Studio.app/Contents
# Optional for a non-default DevEco SDK location
export DEVECO_SDK_HOME="$TOOL_HOME/sdk"
# export OHOS_GO_ROOT=/path/to/stock-go1.27.5
bash scripts/build-harmony.sh --no-codesign
```

This creates `build/ohos/hap/entry-default-unsigned.hap` and prepares the
local build profile. Open `ohos/` in DevEco Studio, configure debug signing
for your device, then run the following command for a signed debug HAP.

```bash
bash scripts/build-harmony.sh
```

The signed output is `build/ohos/hap/entry-default-signed.hap`. Continue
with the [HDC installation steps](#3-sign-and-install-the-hap). The script
checks the HAP for all three ARM64 libraries. Keep the local signing profile,
generated overrides, build caches and binaries out of Git.

### Incremental builds

Run the same command after editing the app. The script prints `[build]` or
`[reuse]` for each cached stage. It checks input and output hashes under
`.dart_tool/harmony_build/` and still runs Flutter/Hvigor for the final HAP.

| Stage | What causes it to run again |
| --- | --- |
| Go toolchain | Stock Go sources, version, executable or patch preparation script change |
| Core | Core or nested module files, foreground Go code, TUN overlay, Go toolchain, native SDK or build checks change |
| VPN bridge | Core binary, bridge sources, native SDK or link script change |
| SQLite and local packages | Dependency preparation script, manifest or native SDK changes, or missing local profile |
| Pub and generated Dart | SDK and package inputs, translation files, generator configuration, or Dart sources and tests change |

Missing or modified cached outputs invalidate the corresponding stage.
Use `--force` after changing build flags or SDK files in place. This reruns
the wrapper stages while leaving compiler caches available. The script
restores the original project lockfile and desktop plugin registrants on exit.
If a submodule is checked out at a different revision, inspect
`git submodule status --recursive` and preserve local work before switching revisions.

### Reuse a locally built Core

If a compatible Core is already available, this skips the Go toolchain and
submodule steps. Use a trusted library built for this revision. Structural
checks cover ARM64, OHOS linkage, TLS, the TUN overlay and required symbols.
They cannot establish provenance or prove that the source revision matches.

```bash
bash scripts/build-harmony.sh --prebuilt-core ohos/entry/libs/arm64-v8a/libhiddify_core.so
```

Repeat the flag for subsequent builds that should use that binary.
`--offline` selects cached packages for Dart pub resolution only. Other tools
may still need network access. Run `bash scripts/build-harmony.sh --help`
for options. The sections below document the individual steps for debugging.

## 1. Prepare Flutter and DevEco

Run the commands from the repository root on macOS in the same shell.
Replace the Flutter path with your local SDK directory. You also need
Python 3, Git, Bash and an unmodified Go 1.27.5 installation.

Use a dedicated [Flutter OHOS SDK](https://gitcode.com/oh-flutter/flutter_flutter)
at tag `3.50.0+ohos-1.4.3` and DevEco Studio with the API 26 SDK. Keep the stock
SDK for the existing desktop and Android workflows.

```bash
export FLUTTER_ROOT=/path/to/flutter-ohos
export TOOL_HOME=/Applications/DevEco-Studio.app/Contents
export DEVECO_SDK_HOME="$TOOL_HOME/sdk"
export PATH="$FLUTTER_ROOT/bin:$TOOL_HOME/tools/ohpm/bin:$TOOL_HOME/tools/hvigor/bin:$TOOL_HOME/tools/node/bin:$DEVECO_SDK_HOME/default/openharmony/toolchains:$PATH"

python3 scripts/check-harmony-toolchain.py --flutter-sdk "$FLUTTER_ROOT" --deveco-sdk "$DEVECO_SDK_HOME"
dart pub cache add accessibility_tools --version 3.0.0
dart pub cache add sqlite3 --version 3.9.3
python3 scripts/prepare-harmony-deps.py --native-sdk "$DEVECO_SDK_HOME/default/openharmony/native"
flutter pub get
dart run slang
dart run build_runner build
```

The preparation script creates `ohos/build-profile.json5` from the unsigned
`ohos/build-profile.template.json5` if missing. It preserves an existing
profile. Flutter and DevEco write signing material to the ignored local file.
Keep shared SDK and module changes in the template and apply those changes
to existing local profiles without copying signing material back.

The script also creates an ignored local override file for this build
only. It refuses to overwrite an independently authored one. It uses SDK
Material and Cupertino components, preserves accessibility checking, and
builds an OHOS SQLite shared library with DevEco's
NDK rather than bundling a Linux binary. Run
`python3 scripts/prepare-harmony-deps.py --clear` before returning to a different
platform, then re-resolve dependencies with that platform's Flutter SDK. Keep
build-specific lockfile changes, signing files and build products out of commits.

## 2. Build the native core and VPN bridge

Check out the pinned Core revision with all its recursive submodules. The
stock Go 1.27.5 build links but HarmonyOS rejects it at `dlopen` because
its Go runtime uses initial-exec thread-local storage. Use an isolated
toolchain with the dynamic TLS changes from [Go CL 696635](https://go-review.googlesource.com/c/go/+/696635).
It leaves the host SDK untouched. The native build checks both the
minimal probe and the full library for TLSDESC relocations and rejects
initial-exec TLS.

```bash
git submodule update --init --recursive -- hiddify-core
export OHOS_NATIVE="$DEVECO_SDK_HOME/default/openharmony/native"
export OHOS_WORK="$(mktemp -d)"
bash scripts/prepare-harmony-go.sh /path/to/stock-go1.27.5 "$OHOS_WORK/toolchain"
GO="$OHOS_WORK/toolchain/go/bin/go" \
  bash scripts/probe-harmony-core.sh "$OHOS_NATIVE" "$OHOS_WORK/core" "$PWD/hiddify-core" --foreground
bash scripts/build-harmony-vpn-bridge.sh "$OHOS_NATIVE" "$OHOS_WORK/core"
mkdir -p ohos/entry/libs/arm64-v8a
cp "$OHOS_WORK/core/libhiddify_core.so" "$OHOS_WORK/core/libhiddify_vpn_bridge.so" \
  ohos/entry/libs/arm64-v8a/
```

Replace `/path/to/stock-go1.27.5` with the Go installation root containing
`bin/go`. The [submodule URL](../.gitmodules) uses GitHub SSH. Use
`--foreground` to build both entry points. The probe-only library cannot
run the VPN. Both shared libraries are local build products.

## 3. Sign and install the HAP

Open `ohos/` in DevEco Studio and configure debug signing for your phone
under **File → Project Structure → Signing Configs**. Connect the phone
with USB debugging enabled and approve the computer on the device.
With one authorized phone connected, run the following commands.

```bash
flutter build hap --debug --no-pub --target-platform ohos-arm64
hdc list targets
hdc install -r build/ohos/hap/entry-default-signed.hap
hdc shell aa start -a EntryAbility -b com.forever.myhiddify
```

For an update, use the same bundle ID and signing identity as the installed
app. If you only need a compile check, add `--no-codesign` to the build
command. This produces `entry-default-unsigned.hap` for inspection.

## First connection

1. Tap **+**. Enter the subscription URL manually, use the clipboard
   option and tap **Paste**, or choose **QR code**. On the system scanner
   screen, point the camera at the code or select an image from the album.
2. Select a profile and server, tap **Connect** and grant VPN access when prompted.
3. Open a page in a browser and return to Hiddify. Confirm the connection
   remains active. Tap **Disconnect** and check that the VPN indicator clears.

## How the HarmonyOS port works

- App paths and installed version information use a first-party Stage
  method channel. Shared preferences use the existing file-backed store
  inside the app sandbox. Unavailable dynamic color, deep links and
  in-app updates are not invoked on OHOS.
- The pinned [hiddify-core revision](https://github.com/hiddify/hiddify-core/tree/e2975bc3daf6a7571623637deebd9beb54fcfaba)
  cross-builds for OHOS arm64 with a dedicated Go 1.27.5 toolchain and DevEco Clang.
  The foreground process still handles subscription parsing. The system VPN
  extension loads a separate core instance and receives the system TUN file
  descriptor directly in its own process. Its control server is IPv4 loopback
  only, authenticated by mutual TLS, with the server certificate pinned by the
  app. Neither subscription contents nor private keys go in the ability Want.
  While the VPN is running, pausing the app closes the foreground gRPC
  listener. On resume, call the native core's idempotent Setup before the
  foreground mTLS handshake. The VPN extension keeps its own channel.
- Connect invokes [VpnExtensionAbility](https://developer.huawei.com/consumer/en/doc/harmonyos-guides/net-vpnextension/)
  with the system's usual consent flow. The extension applies IPv4 and IPv6 routes and DNS
  from the native core. It tests the public NetworkKit physical-network bind
  without sending any packets, then binds each outbound socket to a non-VPN
  network. The same NetworkKit selection supplies sing-box with the physical
  interface name, addresses, type and MTU. Both the interface list and the
  default network callback use the NetworkKit netId as their lookup key.
  Publish the initial list synchronously before the first dial. Linux
  interface enumeration can leave the list empty in the extension even when
  the socket binding succeeds. Queries configured to use the system-local DNS
  transport use NetworkKit on that same physical network. Custom DNS servers
  and their detours are unchanged. The IPv4 VPN routes omit only 127.0.0.0/8,
  keeping the app's authenticated local control channel on loopback; the IPv6
  route is unchanged. Startup does not wait for process-wide `protectProcessNet`, which
  stalled before tunnel creation on the debug phone. Consent is requested
  only from Connect. The HarmonyOS-only build overlay uses the system's
  documented `vpn-tun` name on the already opened descriptor, without a
  Linux `TUNGETIFF` metadata/flags probe. The pinned upstream checkout and
  non-OHOS builds are untouched.
- Only VPN mode is exposed on HarmonyOS. The first port does not claim an
  OS kill switch or always-on VPN. A profile restart tears down the system
  extension and establishes a fresh tunnel instead of replacing the TUN in
  place.

## Device VPN smoke test

Use the same debug signature to install over the previous build. Confirm
cold start never prompts. With the app in front, try Connect and decline the
system prompt once; confirm it stays stopped. Then allow the prompt, verify
the operating system's VPN indicator and actual IPv4, IPv6 and DNS traffic
using a test profile and controlled endpoints. Check Wi-Fi/cellular changes,
app backgrounding, external stop from Settings, app disconnect and a second
connect. Do not treat a successful build or a VPN indicator alone as proof
that traffic goes through the intended tunnel.

For a debuggable install, inspect the latest run in `app.log` and the new
lines in `vpn-core/data/box.log` under the application's files directory.
The latter spans sessions. A missing default interface followed by
`no available network interface` indicates that network selection failed
before the dial. Check the foreground handshake separately after returning
from a browser. Keep raw logs private because they can contain destinations
and profile details.
