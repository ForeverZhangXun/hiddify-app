#!/usr/bin/env python3
"""Read-only HarmonyOS build preflight; does not install dependencies or mutate pubspec.yaml."""

import argparse
import json
import re
import sys
from pathlib import Path


def version(value):
    match = re.fullmatch(r"(\d+)\.(\d+)\.(\d+)(?:\+[\w.-]+)?", value)
    return tuple(map(int, match.groups())) if match else None


def accepts_flutter(requirement, installed):
    floor, compiler = version(requirement), version(installed)
    return bool(floor and compiler and floor <= compiler < (floor[0] + 1, 0, 0))


def read_version_metadata(sdk):
    path = sdk / "bin/cache/flutter.version.json"
    if not path.is_file():
        return {}
    return json.loads(path.read_text(encoding="utf-8"))


def inspect(root, flutter_sdk, deveco_sdk):
    manifest = (root / "pubspec.yaml").read_text(encoding="utf-8")
    match = re.search(r"^  flutter:\s*\^(\d+\.\d+\.\d+)\s*$", manifest, re.MULTILINE)
    if not match:
        raise ValueError("Cannot read the Flutter SDK constraint from pubspec.yaml.")
    floor = match.group(1)
    metadata = read_version_metadata(flutter_sdk)
    installed = metadata.get("frameworkVersion") or metadata.get("flutterVersion") or ""
    tools = flutter_sdk / "packages/flutter_tools"
    embedder_template = tools / "templates/app/ohos.tmpl"
    sdk_metadata = deveco_sdk / "default/openharmony/ets/oh-uni-package.json"

    checks = [
        ("OHOS Flutter tooling", embedder_template.is_dir(), str(flutter_sdk)),
        ("Flutter SDK constraint", accepts_flutter(floor, installed), f"{installed or 'unknown'}; requires ^{floor}"),
        ("DevEco ETS SDK", sdk_metadata.is_file(), str(sdk_metadata)),
        ("Application OHOS host", (root / "ohos/entry/src/main/module.json5").is_file(), "ohos/entry/src/main/module.json5"),
    ]
    return checks


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--flutter-sdk", type=Path, required=True)
    parser.add_argument("--deveco-sdk", type=Path, required=True)
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    try:
        checks = inspect(root, args.flutter_sdk.expanduser(), args.deveco_sdk.expanduser())
    except (OSError, ValueError) as error:
        print(f"Preflight could not run: {error}", file=sys.stderr)
        return 2
    for name, passed, detail in checks:
        print(f"{'OK' if passed else 'BLOCKED'}  {name}: {detail}")
    print("This does not test plugin registration, native core/VPN availability, or device behavior.")
    return 0 if all(passed for _, passed, _ in checks) else 2


if __name__ == "__main__":
    sys.exit(main())
