# HarmonyOS NEXT port

Target: native HarmonyOS phone (`ohos-arm64`). An Android APK or a desktop
Linux library is not a substitute for an OHOS HAP or native core.

## Build with Flutter 3.50.0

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
flutter build hap --debug --no-pub --no-codesign --target-platform ohos-arm64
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

## Verification and remaining gates

- The actual Hiddify application compiled with Flutter
  `3.50.0+ohos-1.4.3` and DevEco API 26. The unsigned debug package is
  `build/ohos/hap/entry-default-unsigned.hap`.
  Archive validation confirmed the arm64 Flutter engine and SQLite library;
  the native-assets manifest maps SQLite to the bundled library.
- App paths and installed version information use a first-party Stage
  method channel. Shared preferences use the existing file-backed store
  inside the app sandbox. Unavailable dynamic color, deep links and
  in-app updates are not invoked on OHOS.
- The platform-name Flutter unit test passed in an isolated test project.
- For an installable build, configure debug signing in DevEco Studio. No
  account token or signing material belongs in this repository.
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
  with the system's usual consent flow. It requires system API 22 or later for
  first-start parameters. The extension applies IPv4 and IPv6 routes and DNS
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
- Verify cold start and persistence on a phone; then test user consent,
  connect/disconnect, foreground/background, network changes and cleanup.
  Deep links, file picking, scanning and sharing also require separate
  plugin integration and device testing.


### Rebuild the native core and VPN bridge

Check out the pinned Core revision with all its recursive submodules. The
stock Go 1.27.5 build links but HarmonyOS rejects it at `dlopen` because
its Go runtime uses initial-exec thread-local storage. Use an isolated
toolchain with the dynamic TLS changes from [Go CL 696635](https://go-review.googlesource.com/c/go/+/696635).
It leaves the host SDK untouched. The native build checks both the
minimal probe and the full library for TLSDESC relocations and rejects
initial-exec TLS.

```bash
bash scripts/prepare-harmony-go.sh /path/to/stock-go1.27.5 /path/to/new-ohos-go
GO=/path/to/new-ohos-go/go/bin/go \
  bash scripts/probe-harmony-core.sh "$DEVECO_SDK_HOME/default/openharmony/native" \
  /path/to/new-core-output /path/to/pinned-hiddify-core --foreground
bash scripts/build-harmony-vpn-bridge.sh "$DEVECO_SDK_HOME/default/openharmony/native" \
  /path/to/new-core-output
mkdir -p ohos/entry/libs/arm64-v8a
cp /path/to/new-core-output/libhiddify_core.so \
  /path/to/new-core-output/libhiddify_vpn_bridge.so ohos/entry/libs/arm64-v8a/
```

Run the Flutter HAP build again. The library is an ignored build artifact.
The script also supports a toolchain-only probe with no Core checkout and an
ABI-only cross-compile of the upstream desktop entry if a checkout is supplied
without `--foreground`; neither such probe should be packaged as a VPN.

### Device VPN smoke test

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
