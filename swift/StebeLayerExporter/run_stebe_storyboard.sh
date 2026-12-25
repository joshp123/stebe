#!/usr/bin/env bash
# Fast, single-source native Mac Catalyst storyboard capture for compiled `.stebe` applications.
# Precompiles `StebeLayerExporterCore` once per SDK/exporter hash into a cached `.o` + `.swiftmodule`,
# compiles ONLY the app's `<swiftDir>/*.swift` + `<storyboardHostSwift>` against it with `-DSTEBE_EXPORT_HOST`,
# retags Mach-O platform 2 -> 6 (Mac Catalyst), caches by content hash, and emits `<outDir>/renders/*.reference.png`,
# `*.element_boxes.json`, and `render_manifest.json` with zero HTML and zero Chrome.
#
# Usage: run_stebe_storyboard.sh <swiftDir> <storyboardHostSwift> <outDir>

set -euo pipefail

if [[ $# -lt 3 ]]; then
    echo "Usage: $0 <swiftDir> <storyboardHostSwift> <outDir>" >&2
    exit 2
fi

SWIFT_DIR="$1"
STORYBOARD_HOST_SWIFT="$2"
OUT_DIR="$3"

if [[ ! -d "$SWIFT_DIR" ]]; then
    echo "run_stebe_storyboard.sh: swiftDir does not exist: $SWIFT_DIR" >&2
    exit 1
fi
if [[ ! -f "$STORYBOARD_HOST_SWIFT" ]]; then
    echo "run_stebe_storyboard.sh: storyboardHostSwift does not exist: $STORYBOARD_HOST_SWIFT" >&2
    exit 1
fi

mkdir -p "$OUT_DIR/renders"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CACHE_ROOT="${TMPDIR:-/tmp}/stebe-storyboard-cache-v2"
mkdir -p "$CACHE_ROOT/hosts" "$CACHE_ROOT/dylib" "$CACHE_ROOT/core"

SDK_ENV_FILE="$CACHE_ROOT/sdk.env"
if [[ -z "${STEBE_IOS_SDK_VERSION:-}" && -f "$SDK_ENV_FILE" ]]; then
    # shellcheck disable=SC1090
    source "$SDK_ENV_FILE"
fi
if [[ -z "${SDK_PATH:-}" || ! -d "${SDK_PATH:-}" ]]; then
    SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path)"
    IOS_SDK_VERSION="${STEBE_IOS_SDK_VERSION:-$(xcrun --sdk iphoneos --show-sdk-version)}"
    printf 'SDK_PATH=%q\nIOS_SDK_VERSION=%q\n' "$SDK_PATH" "$IOS_SDK_VERSION" > "$SDK_ENV_FILE"
fi
TARGET_TRIPLE="arm64-apple-ios${IOS_SDK_VERSION}"

eval "$(python3 - "$SWIFT_DIR" "$STORYBOARD_HOST_SWIFT" "$SCRIPT_DIR" "$IOS_SDK_VERSION" <<'PY'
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

dylib_src = str(exp_dir / "IosCoreTextDynamicTypeInterposer.c")
dylib_hash = hash_files(f"storyboard-dylib-v2:{sdk_ver}:", [dylib_src])
core_hash = hash_files(f"storyboard-core-v2:{sdk_ver}:", exp_files)

app_inputs = app_swift_files + [str(storyboard_host)]
host_hash = hash_files(
    f"storyboard-host-v2:{sdk_ver}:{dylib_hash}:{core_hash}:",
    app_inputs + [str(exp_dir / "Info.plist")],
)

print(f"DYLIB_HASH={shlex.quote(dylib_hash)}")
print(f"CORE_HASH={shlex.quote(core_hash)}")
print(f"HOST_HASH={shlex.quote(host_hash)}")
print("EXP_INPUTS=(" + " ".join(shlex.quote(p) for p in exp_files) + ")")
print("APP_INPUTS=(" + " ".join(shlex.quote(p) for p in app_inputs) + ")")
PY
)"

DYLIB_PATH="$CACHE_ROOT/dylib/DynamicTypeAndCoreText-${DYLIB_HASH}.dylib"
CORE_DIR="$CACHE_ROOT/core/$CORE_HASH"
CORE_OBJ="$CORE_DIR/StebeLayerExporterCore.o"
CACHE_DIR="$CACHE_ROOT/hosts/$HOST_HASH"
APP_BUNDLE="$CACHE_DIR/StebeStoryboardHost.app"
HOST_BIN="$APP_BUNDLE/Contents/MacOS/StebeLayerExporterHost"

# 1. Build & cache lightweight iOS Dynamic Type + CoreText interposer dylib once per SDK/source hash.
if [[ ! -f "$DYLIB_PATH" ]]; then
    DYLIB_TMP="$(mktemp -d "${TMPDIR:-/tmp}/stebe-storyboard-dylib.XXXXXX")"
    xcrun --sdk iphoneos clang \
        -isysroot "$SDK_PATH" \
        -target "$TARGET_TRIPLE" \
        -dynamiclib \
        "$SCRIPT_DIR/IosCoreTextDynamicTypeInterposer.c" \
        -framework CoreText \
        -framework CoreGraphics \
        -framework CoreFoundation \
        -Wl,-undefined,dynamic_lookup \
        -o "$DYLIB_TMP/IosDynamicTypeRaw.dylib"

    "$SCRIPT_DIR/retag_ios_macho_to_catalyst.sh" \
        "$DYLIB_TMP/IosDynamicTypeRaw.dylib" \
        "$DYLIB_TMP/DynamicTypeAndCoreText.dylib"
    codesign -s - --force "$DYLIB_TMP/DynamicTypeAndCoreText.dylib" >/dev/null 2>&1
    mv "$DYLIB_TMP/DynamicTypeAndCoreText.dylib" "$DYLIB_PATH"
    rm -r "$DYLIB_TMP"
fi

# 2. Precompile & cache `StebeLayerExporterCore` (.o + .swiftmodule) once per SDK/exporter hash.
if [[ ! -f "$CORE_OBJ" ]]; then
    CORE_TMP="$(mktemp -d "${TMPDIR:-/tmp}/stebe-storyboard-core.XXXXXX")"
    xcrun --sdk iphoneos swiftc \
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
    if [[ -d "$CORE_DIR" ]]; then
        rm -r "$CORE_DIR"
    fi
    mv "$CORE_TMP" "$CORE_DIR"
fi

# 3. Compile ONLY the app Swift + StebeStoryboardHost.swift and link against cached StebeLayerExporterCore.o.
if [[ ! -x "$HOST_BIN" ]]; then
    BUILD_TMP="$(mktemp -d "${TMPDIR:-/tmp}/stebe-storyboard-build.XXXXXX")"
    mkdir -p "$BUILD_TMP/StebeStoryboardHost.app/Contents/MacOS" "$BUILD_TMP/StebeStoryboardHost.app/Contents/Resources"
    cp "$SCRIPT_DIR/Info.plist" "$BUILD_TMP/StebeStoryboardHost.app/Contents/Info.plist"

    xcrun --sdk iphoneos swiftc \
        -sdk "$SDK_PATH" \
        -target "$TARGET_TRIPLE" \
        -swift-version 6 \
        -parse-as-library \
        -Onone \
        -I "$CORE_DIR" \
        -D STEBE_EXPORT_HOST \
        -D STEBE_NATIVE_STORYBOARD_ONLY \
        -Xlinker -stack_size -Xlinker 0x800000 \
        -module-name StebeStoryboardHost \
        "${APP_INPUTS[@]}" \
        "$CORE_OBJ" \
        -o "$BUILD_TMP/StebeLayerExporterHostRaw"

    "$SCRIPT_DIR/retag_ios_macho_to_catalyst.sh" \
        "$BUILD_TMP/StebeLayerExporterHostRaw" \
        "$BUILD_TMP/StebeStoryboardHost.app/Contents/MacOS/StebeLayerExporterHost"
    codesign -s - --force "$BUILD_TMP/StebeStoryboardHost.app" >/dev/null 2>&1

    mkdir -p "$CACHE_DIR"
    if [[ -d "$APP_BUNDLE" ]]; then
        rm -r "$APP_BUNDLE"
    fi
    mv "$BUILD_TMP/StebeStoryboardHost.app" "$APP_BUNDLE"
    rm -r "$BUILD_TMP"
fi

# 4. Execute headless Mac Catalyst storyboard host across parallel shards to emit native PNGs,
#    element_boxes.json, and merged render_manifest.json.
SHARDS="${STEBE_RENDER_SHARDS:-4}"
if [[ "$SHARDS" -gt 1 ]]; then
    PIDS=()
    for ((i = 0; i < SHARDS; i++)); do
        STEBE_EXPORT_OUTPUT_DIR="$OUT_DIR/renders" \
        STEBE_JOB_SHARD="${i}/${SHARDS}" \
        STEBE_MANIFEST_FILENAME="render_manifest.shard-${i}.json" \
        DYLD_INSERT_LIBRARIES="$DYLIB_PATH" \
            "$HOST_BIN" &
        PIDS+=($!)
    done
    FAIL=0
    for pid in "${PIDS[@]}"; do
        if ! wait "$pid"; then
            FAIL=1
        fi
    done
    if [[ "$FAIL" -ne 0 ]]; then
        exit 1
    fi
    python3 - "$OUT_DIR/renders" "$SHARDS" <<'PY'
import json, pathlib, sys
renders = pathlib.Path(sys.argv[1])
shards = int(sys.argv[2])
buckets = []
for i in range(shards):
    p = renders / f"render_manifest.shard-{i}.json"
    if p.exists():
        buckets.append(json.loads(p.read_text(encoding="utf-8")))
        p.unlink()
    else:
        buckets.append([])
# Re-interleave stride-sharded buckets back into original deterministic job order.
merged = []
max_len = max((len(b) for b in buckets), default=0)
for row in range(max_len):
    for b in buckets:
        if row < len(b):
            merged.append(b[row])
(renders / "render_manifest.json").write_text(json.dumps(merged, indent=2) + "\n", encoding="utf-8")
PY
else
    STEBE_EXPORT_OUTPUT_DIR="$OUT_DIR/renders" \
    DYLD_INSERT_LIBRARIES="$DYLIB_PATH" \
        "$HOST_BIN"
fi
