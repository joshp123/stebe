#!/usr/bin/env bash
# Repeatable SwiftUI-to-Stebe parity & regression audit.
# Usage: ./lang/audit_parity.sh <stebe_app_dir> [reference_swift_dir]
set -euo pipefail

if [ "$#" -lt 1 ]; then
    echo "usage: $0 <stebe_app_dir> [reference_swift_dir]" >&2
    exit 2
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="$(cd "$1" && pwd)"
REF_DIR="${2:-}"
if [ -n "$REF_DIR" ]; then
    REF_DIR="$(cd "$REF_DIR" && pwd)"
fi

STEBE_BIN="${STEBE_BIN:-}"
WORK="$(mktemp -d /tmp/stebe-parity-audit.XXXXXX)"
cleanup() {
    if [ -d "$WORK" ]; then
        rm -r "$WORK"
    fi
}
trap cleanup EXIT

if [ -z "$STEBE_BIN" ]; then
    BLOOD="${BLOOD:-blood}"
    (cd "$SCRIPT_DIR" && "$BLOOD" --db "$WORK/db" build --release -o "$WORK/stebe-lang" >/dev/null)
    STEBE_BIN="$WORK/stebe-lang"
fi

echo "=== Stebe Parity & Regression Audit ==="
echo "App:       $APP_DIR"
[ -n "$REF_DIR" ] && echo "Reference: $REF_DIR"

echo "--- 1. Compile Stebe modules + strict Swift 6 (-warnings-as-errors) ---"
"$STEBE_BIN" build "$APP_DIR" "$WORK/gen"
IOS_SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
IOS_VER="$(xcrun --sdk iphoneos --show-sdk-version)"
xcrun --sdk iphoneos swiftc -sdk "$IOS_SDK" -target "arm64-apple-ios${IOS_VER}" \
    -swift-version 6 -warnings-as-errors \
    -parse-as-library -whole-module-optimization -emit-object \
    "$WORK/gen/swift"/*.swift "$APP_DIR/NativeLeaves.swift" \
    -o "$WORK/app.o"
echo "PASS: Swift 6 iOS ${IOS_VER} compiled with zero errors and zero warnings"

echo "--- 2. Stebe vs NativeLeaves ratio & hygiene check ---"
python3 - "$APP_DIR" "$WORK/gen/swift" "$REF_DIR" <<'PY'
import pathlib, re, sys

app_dir = pathlib.Path(sys.argv[1])
gen_dir = pathlib.Path(sys.argv[2])
ref_arg = sys.argv[3]

stebe_files = sorted(app_dir.glob("*.stebe"))
stebe_lines = sum(len(p.read_text().splitlines()) for p in stebe_files)
leaves_path = app_dir / "NativeLeaves.swift"
leaves_lines = len(leaves_path.read_text().splitlines()) if leaves_path.exists() else 0
gen_files = sorted(gen_dir.glob("*.swift"))
gen_text = "\n".join(p.read_text() for p in gen_files)
leaves_text = leaves_path.read_text() if leaves_path.exists() else ""

# Detect leaked internal Stebe* Swift symbols inside .stebe source
leaks = []
for p in stebe_files:
    for lineno, line in enumerate(p.read_text().splitlines(), 1):
        for sym in ("StebeIcon.", "StebeColor.", "StebeSpace.", "StebeRadius.", "StebeRole_"):
            if sym in line:
                leaks.append(f"{p.name}:{lineno}: leaked internal Swift name '{sym}'")

share = 100.0 * stebe_lines / max(1, stebe_lines + leaves_lines)
print(f"Stebe source: {len(stebe_files)} modules, {stebe_lines} lines ({share:.1f}% of app); NativeLeaves.swift: {leaves_lines} lines")
if leaks:
    print("FAIL: internal Swift symbol leaks in .stebe source:")
    for l in leaks:
        print(" ", l)
    sys.exit(1)
print("PASS: zero internal Swift symbol leaks in .stebe source")

# Native SwiftUI control & chrome parity when a reference SwiftUI app is supplied
if ref_arg:
    ref_dir = pathlib.Path(ref_arg)
    ref_swift = [p for p in sorted(ref_dir.rglob("*.swift")) if "Tests" not in p.parts and "Preview" not in p.name]
    ref_text = "\n".join(p.read_text(errors="ignore") for p in ref_swift)

    primitives = [
        ("NavigationStack", r"\bNavigationStack\b"),
        ("TabView", r"\bTabView\b"),
        ("List", r"\bList\s*[\(\{]"),
        ("Form", r"\bForm\s*[\(\{]"),
        ("Section", r"\bSection\s*[\(\{]"),
        ("Button", r"\bButton\s*[\(\{]"),
        ("TextField", r"\bTextField\s*\("),
        ("Toggle", r"\bToggle\s*\("),
        ("Slider", r"\bSlider\s*\("),
        ("Picker", r"\bPicker\s*\("),
        (".alert", r"\.alert\s*\("),
        (".sheet", r"\.sheet\s*\("),
        (".toolbar", r"\.toolbar\s*[\(\{]"),
        (".listRowBackground", r"\.listRowBackground\s*\("),
    ]
    print("\n--- 3. Native SwiftUI control parity (Reference vs Stebe emitted vs NativeLeaves) ---")
    print(f"{'Primitive':<20} {'Ref':>5} {'Stebe':>7} {'Leaf':>6}  Status")
    missing_native = []
    for name, pat in primitives:
        rc = len(re.findall(pat, ref_text))
        sc = len(re.findall(pat, gen_text))
        lc = len(re.findall(pat, leaves_text))
        if rc == 0 and sc == 0 and lc == 0:
            continue
        if rc > 0 and sc > 0:
            status = "NATIVE IN STEBE"
        elif rc > 0 and lc > 0:
            status = "DELEGATED TO LEAF"
        elif rc > 0:
            status = "MISSING"
            missing_native.append(name)
        else:
            status = "EXTRA IN STEBE"
        print(f"{name:<20} {rc:>5} {sc:>7} {lc:>6}  {status}")

    # User-visible copy parity check (quoted UI labels in reference views)
    copy_pat = re.compile(r'(?:Text|Button|Section|Label|navigationTitle)\(\s*"([^"\\]{2,60})"')
    ref_copy = sorted({m.group(1) for m in copy_pat.finditer(ref_text) if not m.group(1).startswith("\\(")})
    port_text = "\n".join(p.read_text() for p in stebe_files) + "\n" + leaves_text
    found = [s for s in ref_copy if s in port_text]
    missing_copy = [s for s in ref_copy if s not in port_text]
    pct = 100.0 * len(found) / max(1, len(ref_copy))
    print(f"\n--- 4. Reference copy coverage: {len(found)}/{len(ref_copy)} ({pct:.1f}%) ---")
    if missing_copy:
        print("Missing reference strings:")
        for s in missing_copy[:15]:
            print(f"  - {s!r}")
    if missing_native:
        print(f"WARN: reference SwiftUI primitives missing from Stebe port: {', '.join(missing_native)}")
PY

echo "--- 5. Compiled flow states, alerts, and checked journeys ---"
"$STEBE_BIN" map "$APP_DIR" | awk '/^FLOWS & FINITE STATES/,0' | head -n 55
echo "AUDIT COMPLETE."
