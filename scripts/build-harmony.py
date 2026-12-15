"""Incremental ARM64 phone build. Invoke through scripts/build-harmony.sh."""

import argparse
import fcntl
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
CACHE = ROOT / ".dart_tool/harmony_build"
DEPS = ROOT / ".dart_tool/harmony_deps"
LIBS = ROOT / "ohos/entry/libs/arm64-v8a"
CORE = LIBS / "libhiddify_core.so"
BRIDGE = LIBS / "libhiddify_vpn_bridge.so"
SDK = Path(os.environ["DEVECO_SDK_HOME"])
NATIVE = SDK / "default/openharmony/native"
FLUTTER = Path(os.environ["FLUTTER_ROOT"])


def run(*args, **kwargs):
    subprocess.run(args, check=True, **kwargs)


def digest(*paths):
    checksum = hashlib.sha256()
    for path in map(Path, paths):
        if path.is_symlink():
            checksum.update(os.fsencode(os.readlink(path)))
            if not path.exists():
                continue
        if path.is_dir():
            for directory, dirs, files in os.walk(path):
                dirs[:] = sorted(d for d in dirs if d != ".git")
                for name in sorted(files):
                    if name != ".git":
                        checksum.update(digest(Path(directory) / name).encode())
        else:
            checksum.update(os.fsencode(path) + b"\0")
            with path.open("rb") as source:
                for chunk in iter(lambda: source.read(1024 * 1024), b""):
                    checksum.update(chunk)
    return checksum.hexdigest()


def stage(name, key, outputs, build, force):
    stamp = CACHE / name
    if not force and stamp.exists() and all(p.exists() for p in outputs):
        if stamp.read_text() == key + digest(*outputs):
            print("[reuse]", name, flush=True)
            return
    print("[build]", name, flush=True)
    stamp.unlink(missing_ok=True)
    build()
    stamp.write_text(key + digest(*outputs))


def install(source, target):
    if source.resolve() != target.resolve():
        with tempfile.TemporaryDirectory(dir=target.parent) as tmp:
            copy = Path(tmp) / target.name
            shutil.copy2(source, copy)
            copy.replace(target)


def build_native(args, sdk_key):
    LIBS.mkdir(parents=True, exist_ok=True)
    validation = digest("scripts/harmony-elf.sh")
    if args.prebuilt_core:
        source = args.prebuilt_core.resolve(strict=True)

        def use_prebuilt():
            run("bash", "-euc", 'sdk=$1; out=$2; source scripts/harmony-elf.sh; validate_core "$3"',
                "check-core", NATIVE, CACHE, source)
            install(source, CORE)

        key = sdk_key + validation + digest(source)
        stage("prebuilt", key, [CORE], use_prebuilt, args.force)
    else:
        stock = os.getenv("OHOS_GO_ROOT")
        if not stock and shutil.which("go"):
            stock = subprocess.check_output(["go", "env", "GOROOT"], text=True).strip()
        go = Path(stock or ".").resolve()
        if not (go / "bin/go").is_file() or (go / "VERSION").read_text().splitlines()[0] != "go1.27.5":
            sys.exit("Set OHOS_GO_ROOT to stock Go 1.27.5 or supply --prebuilt-core PATH.")
        core = ROOT / "hiddify-core"
        # Initialize missing modules only. Leave existing checkouts and local edits intact.
        status = subprocess.check_output(["git", "submodule", "status", "--recursive", "hiddify-core"], text=True)
        if any(line.startswith(("+", "U")) for line in status.splitlines()):
            sys.exit("Core revision differs from the pinned submodule. Check git submodule status --recursive.")
        if any(line.startswith("-") for line in status.splitlines()):
            run("git", "submodule", "update", "--init", "--recursive", "--", "hiddify-core")
        tool_key = digest("scripts/prepare-harmony-go.sh", go / "VERSION", go / "bin/go", go / "src")
        tool = CACHE / "toolchain"

        def prepare_go():
            with tempfile.TemporaryDirectory(dir=CACHE) as tmp:
                fresh = Path(tmp) / "toolchain"
                # git apply in the isolated Go tree must not discover the app repository.
                run("bash", "scripts/prepare-harmony-go.sh", go, fresh,
                    env=dict(os.environ, GIT_CEILING_DIRECTORIES=str(CACHE)))
                if tool.exists():
                    tool.rename(Path(tmp) / "previous")
                fresh.rename(tool)

        compiler = tool / "go/bin/go"
        stage("go.stamp", tool_key, [compiler, tool / "go/pkg/tool", tool / "go/src"], prepare_go, args.force)

        def compile_core():
            with tempfile.TemporaryDirectory(dir=CACHE) as tmp:
                out = Path(tmp) / "core"
                run("bash", "scripts/probe-harmony-core.sh", NATIVE, out, core, "--foreground",
                    env=dict(os.environ, GO=str(compiler)))
                install(out / CORE.name, CORE)

        key = sdk_key + validation + digest(
            CACHE / "go.stamp",
            "scripts/probe-harmony-core.sh", "scripts/prepare-harmony-tun-overlay.py",
            "ohos/native/foreground", core)
        stage("core", key, [CORE], compile_core, args.force)

    def compile_bridge():
        with tempfile.TemporaryDirectory(dir=CACHE) as tmp:
            out = Path(tmp)
            (out / CORE.name).symlink_to(CORE)
            run("bash", "scripts/build-harmony-vpn-bridge.sh", NATIVE, out)
            install(out / BRIDGE.name, BRIDGE)

    bridge_key = sdk_key + digest(CORE, "scripts/build-harmony-vpn-bridge.sh", "ohos/entry/src/main/cpp")
    stage("bridge", bridge_key, [BRIDGE], compile_bridge, args.force)


def build_flutter(args, sdk_key):
    pub = Path(os.getenv("PUB_CACHE", Path.home() / ".pub-cache")).expanduser()
    for name, version in [("accessibility_tools", "3.0.0"), ("sqlite3", "3.9.3")]:
        if not any((pub / "hosted").glob(f"*/{name}-{version}/pubspec.yaml")):
            if args.offline:
                sys.exit(f"Missing {name} {version} in the pub cache. Run without --offline.")
            run("dart", "pub", "cache", "add", name, "--version", version)
    overrides = Path("pubspec_overrides.yaml")
    key = sdk_key + digest("scripts/prepare-harmony-deps.py", "pubspec.yaml")
    outputs = [overrides, DEPS / "sqlite3/ohos/libsqlite3.so", DEPS / "sqlite3/hook/build.dart"]
    for package in ("accessibility_tools", "material_ui", "cupertino_ui", "sqlite3"):
        outputs.extend([DEPS / package / "lib", DEPS / package / "pubspec.yaml"])
    stage("dependencies", key, outputs,
          lambda: run(sys.executable, "scripts/prepare-harmony-deps.py", "--native-sdk", NATIVE),
          args.force or not Path("ohos/build-profile.json5").exists())

    lock = Path("pubspec.lock")
    # Flutter refreshes tracked desktop registrants even for OHOS builds.
    tracked = [lock, Path("macos/Flutter/GeneratedPluginRegistrant.swift")]
    for platform in ("linux", "windows"):
        tracked.extend(Path(platform, "flutter").glob("generated_plugin*"))
    originals = {p: p.read_bytes() for p in tracked if p.is_file()}
    try:
        pub_host = os.getenv("PUB_HOSTED_URL", "https://pub.dev")
        pub_key = hashlib.sha256(f"{pub.resolve()}|{pub_host}".encode()).hexdigest()
        flutter_key = pub_key + digest(FLUTTER / "bin/cache/flutter.version.json", lock, "pubspec.yaml",
                             overrides, "third_party", CACHE / "dependencies")
        resolved = CACHE / "pubspec.lock"

        def resolve():
            run("flutter", "pub", "get", *(["--offline"] if args.offline else []))
            resolved.write_bytes(lock.read_bytes())

        stage("pub", flutter_key, [resolved, Path(".dart_tool/package_config.json"),
                                   Path(".flutter-plugins-dependencies")], resolve, args.force)
        if lock.read_bytes() != resolved.read_bytes():
            lock.write_bytes(resolved.read_bytes())

        def generate():
            run("dart", "run", "slang")
            run("dart", "run", "build_runner", "build")

        generator_key = digest(CACHE / "pub", "build.yaml", "assets/translations", "analysis_options.yaml")
        stage("generate", generator_key, [Path("lib"), Path("test")], generate, args.force)
        flags = ["--no-codesign"] if args.no_codesign else []
        run("flutter", "build", "hap", "--debug", "--no-pub", "--target-platform", "ohos-arm64", *flags)
    finally:
        for path, data in originals.items():
            if not path.exists() or path.read_bytes() != data:
                path.write_bytes(data)
    kind = "unsigned" if args.no_codesign else "signed"
    hap = Path(f"build/ohos/hap/entry-default-{kind}.hap")
    with zipfile.ZipFile(hap) as package:
        for name in (CORE.name, BRIDGE.name, "libsqlite3.so"):
            if not package.getinfo(f"libs/arm64-v8a/{name}").file_size:
                sys.exit(f"Empty HAP library: {name}")
    print("Verified", hap)


def main():
    parser = argparse.ArgumentParser(prog="bash scripts/build-harmony.sh", description=__doc__)
    parser.add_argument("--force", action="store_true", help="Rerun all cached build stages")
    parser.add_argument("--prebuilt-core", type=Path, help="Use a trusted local OHOS core instead of Go")
    parser.add_argument("--no-codesign", action="store_true", help="Build an unsigned debug HAP")
    parser.add_argument("--offline", action="store_true", help="Use cached Dart packages for pub get")
    args = parser.parse_args()
    CACHE.mkdir(parents=True, exist_ok=True)
    with (CACHE / "lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if not (FLUTTER / "bin/cache/flutter.version.json").exists():
            run(FLUTTER / "bin/flutter", "--version")
        run(sys.executable, "scripts/check-harmony-toolchain.py", "--flutter-sdk", FLUTTER, "--deveco-sdk", SDK)
        sdk_key = digest(NATIVE / "oh-uni-package.json", NATIVE / "llvm/bin/clang")
        build_native(args, sdk_key)
        build_flutter(args, sdk_key)


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        sys.exit(f"Failed: {error.cmd[0]} (exit {error.returncode})")
    except (OSError, KeyError, zipfile.BadZipFile) as error:
        sys.exit(f"HarmonyOS build failed: {error}")
