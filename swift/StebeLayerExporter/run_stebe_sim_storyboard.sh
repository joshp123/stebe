#!/usr/bin/env bash
# Genuine iOS Simulator storyboard capture for compiled `.stebe` applications.
# Renders every screen, sheet, alert, confirmationDialog, Picker, DatePicker, and TabView using
# Apple's actual iPhone iOS UIKit & Liquid Glass engine (zero Mac Catalyst chrome discrepancies).
#
# Usage: run_stebe_sim_storyboard.sh <swiftDir> <storyboardHostSwift> <outDir> [simUDID]

set -euo pipefail

if [[ $# -lt 3 ]]; then
    echo "Usage: $0 <swiftDir> <storyboardHostSwift> <outDir> [simUDID]" >&2
    exit 2
fi

SWIFT_DIR="$1"
STORYBOARD_HOST_SWIFT="$2"
OUT_DIR="$3"
SIM_UDID="${4:-${STEBE_SIM_UDID:-booted}}"

mkdir -p "$OUT_DIR/renders"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CACHE_ROOT="${TMPDIR:-/tmp}/stebe-sim-storyboard-cache-v1"
mkdir -p "$CACHE_ROOT/core" "$CACHE_ROOT/hosts"

SDK_PATH="$(xcrun --sdk iphonesimulator --show-sdk-path)"
IOS_SDK_VERSION="${STEBE_IOS_SDK_VERSION:-$(xcrun --sdk iphonesimulator --show-sdk-version)}"
IOS_DEPLOYMENT_TARGET="${STEBE_IOS_DEPLOYMENT_TARGET:-27.0}"
TARGET_TRIPLE="arm64-apple-ios${IOS_DEPLOYMENT_TARGET}-simulator"
BUNDLE_ID="local.stebe.sim-storyboard-host"

eval "$(python3 - "$SWIFT_DIR" "$STORYBOARD_HOST_SWIFT" "$SCRIPT_DIR" "$IOS_SDK_VERSION:$IOS_DEPLOYMENT_TARGET" <<'PY'
import hashlib, pathlib, re, shlex, sys

swift_dir = pathlib.Path(sys.argv[1]).resolve()
storyboard_host = pathlib.Path(sys.argv[2]).resolve()
exp_dir = pathlib.Path(sys.argv[3]).resolve()
sdk_ver = sys.argv[4]

host_text = storyboard_host.read_text(encoding="utf-8", errors="ignore")
host_has_main = bool(re.search(r'(?m)^\s*@main\b', host_text))

app_swift_files = []
for p in sorted(swift_dir.glob("*.swift")):
    rp = p.resolve()
    if rp == storyboard_host or p.name == storyboard_host.name:
        continue
    if host_has_main and p.name == "Application.swift":
        txt = p.read_text(encoding="utf-8", errors="ignore")
        if re.search(r'(?m)^\s*@main\b', txt):
            continue
    app_swift_files.append(str(rp))

exp_files = [
    str(exp_dir / "InvisibleCatalystHost.swift"),
    str(exp_dir / "IphoneSystemColourPalette.swift"),
    str(exp_dir / "LiveLayerToHtmlFragmentExporter.swift"),
    str(exp_dir / "StebeExporterHarnessMain.swift"),
]

def hash_files(tag, paths):
    h = hashlib.sha256()
    h.update(tag.encode())
    for p_str in paths:
        p = pathlib.Path(p_str)
        h.update(p.name.encode())
        h.update(b"\0")
        h.update(p.read_bytes())
        h.update(b"\0")
    return h.hexdigest()[:20]

core_hash = hash_files(f"sim-core-v1:{sdk_ver}:", exp_files)
app_inputs = app_swift_files + [str(storyboard_host)]
host_hash = hash_files(f"sim-host-v1:{sdk_ver}:{core_hash}:", app_inputs)

print(f"CORE_HASH={shlex.quote(core_hash)}")
print(f"HOST_HASH={shlex.quote(host_hash)}")
print("EXP_INPUTS=(" + " ".join(shlex.quote(p) for p in exp_files) + ")")
print("APP_INPUTS=(" + " ".join(shlex.quote(p) for p in app_inputs) + ")")
PY
)"

CORE_DIR="$CACHE_ROOT/core/$CORE_HASH"
CORE_OBJ="$CORE_DIR/StebeLayerExporterCore.o"
CACHE_DIR="$CACHE_ROOT/hosts/$HOST_HASH"
APP_BUNDLE="$CACHE_DIR/StebeSimStoryboardHost.app"

if [[ ! -f "$CORE_OBJ" ]]; then
    CORE_TMP="$(mktemp -d "${TMPDIR:-/tmp}/stebe-sim-core.XXXXXX")"
    xcrun --sdk iphonesimulator swiftc \
        -sdk "$SDK_PATH" \
        -target "$TARGET_TRIPLE" \
        -swift-version 6 \
        -parse-as-library \
        -whole-module-optimization \
        -Onone \
        -D STEBE_EXPORT_HOST \
        -D STEBE_NATIVE_STORYBOARD_ONLY \
        -module-name StebeLayerExporterCore \
        -emit-module \
        -emit-module-path "$CORE_TMP/StebeLayerExporterCore.swiftmodule" \
        -emit-object \
        "${EXP_INPUTS[@]}" \
        -o "$CORE_TMP/StebeLayerExporterCore.o"

    mkdir -p "$CACHE_ROOT/core"
    if [[ -d "$CORE_DIR" ]]; then rm -r "$CORE_DIR"; fi
    mv "$CORE_TMP" "$CORE_DIR"
fi

if [[ ! -d "$APP_BUNDLE" ]]; then
    BUILD_TMP="$(mktemp -d "${TMPDIR:-/tmp}/stebe-sim-build.XXXXXX")"
    mkdir -p "$BUILD_TMP/StebeSimStoryboardHost.app"
    cat > "$BUILD_TMP/StebeSimStoryboardHost.app/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>StebeSimStoryboardHost</string>
<key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
<key>CFBundleName</key><string>StebeSimStoryboardHost</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>MinimumOSVersion</key><string>${IOS_DEPLOYMENT_TARGET}</string>
<key>UIDeviceFamily</key><array><integer>1</integer></array>
<key>UILaunchScreen</key><dict/>
<key>UIApplicationSceneManifest</key><dict>
<key>UIApplicationSupportsMultipleScenes</key><false/>
</dict>
</dict></plist>
EOF

    xcrun --sdk iphonesimulator swiftc \
        -sdk "$SDK_PATH" \
        -target "$TARGET_TRIPLE" \
        -swift-version 6 \
        -parse-as-library \
        -Onone \
        -I "$CORE_DIR" \
        -D STEBE_EXPORT_HOST \
        -D STEBE_NATIVE_STORYBOARD_ONLY \
        -module-name StebeSimStoryboardHost \
        "${APP_INPUTS[@]}" \
        "$CORE_OBJ" \
        -o "$BUILD_TMP/StebeSimStoryboardHost.app/StebeSimStoryboardHost"

    codesign -s - --force "$BUILD_TMP/StebeSimStoryboardHost.app" >/dev/null 2>&1
    mkdir -p "$CACHE_DIR"
    if [[ -d "$APP_BUNDLE" ]]; then rm -r "$APP_BUNDLE"; fi
    mv "$BUILD_TMP/StebeSimStoryboardHost.app" "$APP_BUNDLE"
    rm -r "$BUILD_TMP"
fi

ABS_RENDERS="$(cd "$OUT_DIR/renders" && pwd)"
rm -f "$ABS_RENDERS/_stebe_export_done"

xcrun simctl terminate "$SIM_UDID" "$BUNDLE_ID" >/dev/null 2>&1 || true
xcrun simctl install "$SIM_UDID" "$APP_BUNDLE"
SIMCTL_CHILD_STEBE_EXPORT_OUTPUT_DIR="$ABS_RENDERS" \
SIMCTL_CHILD_STEBE_STORYBOARD_APPEARANCES="${STEBE_STORYBOARD_APPEARANCES:-light}" \
    xcrun simctl launch --console "$SIM_UDID" "$BUNDLE_ID"

if [[ ! -f "$ABS_RENDERS/_stebe_export_done" ]]; then
    echo "run_stebe_sim_storyboard.sh: simulator export did not complete cleanly" >&2
    exit 1
fi
rm -f "$ABS_RENDERS/_stebe_export_done"
