#!/usr/bin/env bash
# Zero-wrapper headless Mac Catalyst compiler, compile-time SwiftSyntax instrumenter, and renderer:
#   1. Resolves `.xcodeproj` or `<appDir>/stebe_target.json` via `resolve_xcode_target.py`.
#   2. Runs `SwiftSyntaxAnalyzer --instrument-src` on a staged copy of SwiftUI modules and host sources
#      (leaving the application's source tree untouched on disk).
#   3. Compiles modules + StebeFramework + SimlessTouchInjector.m + StebeLayerExporter against
#      the active iPhoneOS SDK, retags Mach-O platform 2 -> 6 (Mac Catalyst, ~35 MB RAM, zero Simulator),
#      and symlinks read-only bundle resource directories without extra disk copies.
#   4. Runs MountedGraphExplorer + LiveLayerToHtmlFragmentExporter (honouring root `.preferredColorScheme` locks).

set -euo pipefail

if [[ $# -lt 2 ]]; then
    echo "Usage: $0 <appDirOrXcodeproj> <outDir>" >&2
    exit 2
fi

INPUT_TARGET="$1"
OUT_DIR="$2"
mkdir -p "$OUT_DIR/renders"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
FRAMEWORK_DIR="$REPO_ROOT/swift/StebeFramework"
ANALYZER_SCRIPT="$REPO_ROOT/swift/SwiftSyntaxAnalyzer/run_analyzer.sh"
RESOLVER_SCRIPT="$SCRIPT_DIR/resolve_xcode_target.py"

CACHE_ROOT="${TMPDIR:-/tmp}/stebe-exporter-cache-v4"
mkdir -p "$CACHE_ROOT/modules" "$CACHE_ROOT/git-extracts"

SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path)"
IOS_SDK_VERSION="${STEBE_IOS_SDK_VERSION:-$(xcrun --sdk iphoneos --show-sdk-version)}"
TARGET_TRIPLE="arm64-apple-ios${IOS_SDK_VERSION}"

PLAN_JSON="$CACHE_ROOT/plan-$$.json"
trap 'python3 -c "import pathlib,sys; pathlib.Path(sys.argv[1]).unlink(missing_ok=True)" "$PLAN_JSON"' EXIT

AST_PATH="${STEBE_AST_REPORT_PATH:-$OUT_DIR/ast_analysis.json}"

python3 - "$RESOLVER_SCRIPT" "$FRAMEWORK_DIR" "$SCRIPT_DIR" "$REPO_ROOT/swift/SwiftSyntaxAnalyzer/main.swift" "$INPUT_TARGET" "$AST_PATH" "$CACHE_ROOT" "$PLAN_JSON" <<'PY'
import hashlib, importlib.util, json, os, pathlib, re, subprocess, sys

resolver_path = pathlib.Path(sys.argv[1])
fw_dir = pathlib.Path(sys.argv[2])
exp_dir = pathlib.Path(sys.argv[3])
analyzer_main = pathlib.Path(sys.argv[4])
input_target = sys.argv[5]
ast_path = pathlib.Path(sys.argv[6])
cache_root = pathlib.Path(sys.argv[7])
plan_out = pathlib.Path(sys.argv[8])

spec = importlib.util.spec_from_file_location("resolve_xcode_target", str(resolver_path))
mod_resolver = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod_resolver)
target_cfg = mod_resolver.resolve_target(input_target)

app_dir = pathlib.Path(target_cfg["appDirectory"])
base_dir = target_cfg["baseSourceDirectory"]
excludes = list(target_cfg.get("excludeSubstrings", []))
host_swift_version = str(target_cfg.get("hostSwiftVersion", "6"))
host_package_name = target_cfg.get("hostPackageName", "")
host_swift_flags = list(target_cfg.get("hostSwiftFlags", []))

def should_exclude(path_str: str, extra_excludes=None) -> bool:
    if "/.build/" in path_str or "/.stebe" in path_str or "/SelfTest/" in path_str or "/Tests/" in path_str:
        return True
    for ex in excludes + (extra_excludes or []):
        if ex and ex in path_str:
            return True
    return False

def collect_swift_files(dirs, extra_excludes=None):
    files = []
    for d in dirs:
        dp = pathlib.Path(os.path.expanduser(d))
        if dp.is_file() and dp.suffix == ".swift":
            if not should_exclude(str(dp), extra_excludes):
                files.append(str(dp))
        elif dp.is_dir():
            for p in sorted(dp.rglob("*.swift")):
                if not should_exclude(str(p), extra_excludes):
                    files.append(str(p))
    return sorted(set(files))

def hash_files(tag: str, paths):
    h = hashlib.sha256()
    h.update(tag.encode())
    for p_str in paths:
        p = pathlib.Path(p_str)
        if not p.is_file():
            continue
        h.update(p_str.encode())
        h.update(b"\0")
        h.update(p.read_bytes())
        h.update(b"\0")
    return h.hexdigest()[:20]

analyzer_sig = hash_files("analyzer:", [str(analyzer_main)])

def prune_nested_directories(dirs):
    resolved = []
    for d in dirs:
        p = pathlib.Path(d).resolve()
        if p.exists() and p not in resolved:
            resolved.append(p)
    pruned = []
    for p in resolved:
        if any(other != p and other in p.parents for other in resolved):
            continue
        pruned.append(str(p))
    return pruned

explicit_host_dirs = prune_nested_directories(target_cfg.get("hostSourceDirectories", []))
if explicit_host_dirs:
    host_source_dirs = explicit_host_dirs
    extra_root_swift_files = sorted(
        str(p.resolve())
        for p in app_dir.glob("*.swift")
        if p.is_file() and not should_exclude(str(p.resolve()))
    )
else:
    host_source_dirs = [str(app_dir.resolve())]
    extra_root_swift_files = []

# Discover optional StebeApplicationScenarios conformer in host sources or top-level app_dir
pat = re.compile(r'\b(?:struct|class|enum)\s+([A-Za-z_][A-Za-z0-9_]*)\s*:\s*[^{]*\bStebeApplicationScenarios\b')
app_type = ""
for p_str in collect_swift_files(host_source_dirs) + extra_root_swift_files:
    txt = pathlib.Path(p_str).read_text(encoding="utf-8", errors="ignore")
    m = pat.search(txt)
    if m:
        app_type = m.group(1)
        break

locked_scheme = ""
if ast_path.is_file():
    try:
        ast_data = json.loads(ast_path.read_text(encoding="utf-8"))
        locked_scheme = ast_data.get("lockedColorScheme", "") or ""
    except Exception:
        pass

modules_plan = []
running_dep_hashes = {}

for mod in target_cfg.get("modules", []):
    name = mod["name"]
    pkg_name = mod.get("packageName", "")
    swift_ver = str(mod.get("swiftVersion", "6"))
    deps = mod.get("dependencies", [])
    mod_excludes = mod.get("excludeSubstrings", [])
    instrument = bool(mod.get("instrument", False))

    src_dirs = list(mod.get("sourceDirectories", []))
    git_arch = mod.get("gitArchive")
    if git_arch:
        repo_path = os.path.expanduser(git_arch["repoPath"])
        ref = git_arch["ref"]
        subpath = git_arch["subpath"]
        arch_key = hashlib.sha256(f"{repo_path}|{ref}|{subpath}".encode()).hexdigest()[:16]
        extract_dir = cache_root / "git-extracts" / f"{name}-{arch_key}"
        target_subdir = extract_dir / subpath
        if not target_subdir.exists():
            extract_dir.mkdir(parents=True, exist_ok=True)
            cmd = f'git -C "{repo_path}" archive "{ref}" "{subpath}" | tar -xf - -C "{extract_dir}"'
            subprocess.run(cmd, shell=True, check=True)
        src_dirs.append(str(target_subdir))

    mod_files = collect_swift_files(src_dirs, mod_excludes)
    dep_sig = "|".join(f"{d}:{running_dep_hashes.get(d, '')}" for d in deps)
    mod_hash = hash_files(
        f"mod-v4:{analyzer_sig}:{instrument}:{base_dir}:{name}:{pkg_name}:{swift_ver}:{dep_sig}:",
        mod_files,
    )
    running_dep_hashes[name] = mod_hash
    modules_plan.append({
        "name": name,
        "packageName": pkg_name,
        "swiftVersion": swift_ver,
        "instrument": instrument,
        "sourceDirectories": src_dirs,
        "excludeSubstrings": excludes + mod_excludes,
        "files": mod_files,
        "hash": mod_hash,
    })

fw_files = collect_swift_files([str(fw_dir)])
raw_app_files = sorted(set(collect_swift_files(host_source_dirs) + extra_root_swift_files))

exp_files = [
    str(exp_dir / "InvisibleCatalystHost.swift"),
    str(exp_dir / "IphoneSystemColourPalette.swift"),
    str(exp_dir / "LiveLayerToHtmlFragmentExporter.swift"),
    str(exp_dir / "StebeExporterHarnessMain.swift"),
]
c_and_plist = [
    str(exp_dir / "IosCoreTextDynamicTypeInterposer.c"),
    str(exp_dir / "SimlessTouchInjector.m"),
    str(exp_dir / "Info.plist"),
]
if target_cfg.get("configPath"):
    c_and_plist.append(target_cfg["configPath"])
if target_cfg.get("xcodeProjectFilePath"):
    c_and_plist.append(target_cfg["xcodeProjectFilePath"])

res_sig = "|".join(f"{r['bundleRelativePath']}=>{r['sourcePath']}" for r in target_cfg.get("bundleResources", []))
all_mod_sig = "|".join(f"{m['name']}:{m['hash']}" for m in modules_plan)
host_hash = hash_files(
    f"host-v4:{analyzer_sig}:{app_type}:{locked_scheme}:{target_cfg['bundleIdentifier']}:{target_cfg['productName']}:{host_swift_version}:{host_package_name}:{' '.join(host_swift_flags)}:{all_mod_sig}:{res_sig}:",
    fw_files + raw_app_files + exp_files + c_and_plist,
)

plan_out.write_text(json.dumps({
    "appDirectory": str(app_dir),
    "baseSourceDirectory": base_dir,
    "productName": target_cfg["productName"],
    "bundleIdentifier": target_cfg["bundleIdentifier"],
    "appType": app_type,
    "lockedColorScheme": locked_scheme,
    "hostHash": host_hash,
    "hostSwiftVersion": host_swift_version,
    "hostPackageName": host_package_name,
    "hostSwiftFlags": host_swift_flags,
    "excludeSubstrings": excludes,
    "hostSourceDirectories": host_source_dirs,
    "extraRootSwiftFiles": extra_root_swift_files,
    "modules": modules_plan,
    "frameworkFiles": fw_files,
    "rawAppFiles": raw_app_files,
    "exporterFiles": exp_files,
    "assetCatalogs": target_cfg.get("assetCatalogs", []),
    "bundleResources": target_cfg.get("bundleResources", []),
}, indent=2))
PY

APP_DIR="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["appDirectory"])' "$PLAN_JSON")"
SOURCE_HASH="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["hostHash"])' "$PLAN_JSON")"
CACHE_DIR="$CACHE_ROOT/hosts/$SOURCE_HASH"
APP_BUNDLE="$CACHE_DIR/StebeAppExportHost.app"
HOST_BIN="$APP_BUNDLE/Contents/MacOS/StebeLayerExporterHost"
DYLIB_PATH="$CACHE_DIR/DynamicTypeAndCoreText.dylib"

if [[ ! -x "$HOST_BIN" || ! -f "$DYLIB_PATH" ]]; then
    BUILD_TMP="$(mktemp -d "${TMPDIR:-/tmp}/stebe-exporter-build.XXXXXX")"
    trap 'python3 -c "import pathlib,shutil,sys; shutil.rmtree(sys.argv[1], ignore_errors=True); pathlib.Path(sys.argv[2]).unlink(missing_ok=True)" "$BUILD_TMP" "$PLAN_JSON"' EXIT

    # 1. Build & cache external and local package modules (instrumenting SwiftUI UI modules on a staged copy)
    mkdir -p "$BUILD_TMP/mod_inc" "$BUILD_TMP/instrumented"
    python3 - "$PLAN_JSON" "$CACHE_ROOT/modules" "$BUILD_TMP/mod_inc" "$BUILD_TMP/instrumented" "$ANALYZER_SCRIPT" "$SDK_PATH" "$TARGET_TRIPLE" <<'PY'
import json, pathlib, shutil, subprocess, sys

plan = json.loads(pathlib.Path(sys.argv[1]).read_text())
mod_cache_root = pathlib.Path(sys.argv[2])
mod_inc = pathlib.Path(sys.argv[3])
inst_root = pathlib.Path(sys.argv[4])
analyzer_script = sys.argv[5]
sdk_path = sys.argv[6]
target = sys.argv[7]
base_dir = plan["baseSourceDirectory"]

for mod in plan["modules"]:
    name = mod["name"]
    h = mod["hash"]
    cdir = mod_cache_root / f"{name}-{h}"
    obj_file = cdir / f"{name}.o"
    swiftmod = cdir / f"{name}.swiftmodule"

    if not (obj_file.exists() and swiftmod.exists()):
        cdir.mkdir(parents=True, exist_ok=True)
        compile_files = list(mod["files"])

        if mod.get("instrument") and mod.get("sourceDirectories"):
            mod_stage = inst_root / name
            mod_stage.mkdir(parents=True, exist_ok=True)
            for idx, sdir in enumerate(mod["sourceDirectories"]):
                sub_dst = mod_stage / f"src_{idx}"
                inst_cmd = [
                    analyzer_script,
                    "--base", base_dir,
                    "--instrument-src", sdir,
                    "--instrument-dst", str(sub_dst),
                ]
                if idx == 0:
                    inst_cmd.append("--emit-probe-runtime")
                for ex in mod.get("excludeSubstrings", []):
                    if ex:
                        inst_cmd.extend(["--exclude", ex])
                subprocess.run(inst_cmd, check=True)
            compile_files = sorted(str(p) for p in mod_stage.rglob("*.swift"))

        cmd = [
            "xcrun", "--sdk", "iphoneos", "swiftc",
            "-sdk", sdk_path,
            "-target", target,
            "-swift-version", mod["swiftVersion"],
            "-parse-as-library",
            "-whole-module-optimization",
            "-Onone",
            "-I", str(mod_inc),
            "-module-name", name,
            "-emit-module",
            "-emit-module-path", str(swiftmod),
            "-emit-object",
            "-o", str(obj_file),
        ]
        if mod["packageName"]:
            cmd.extend(["-package-name", mod["packageName"]])
        cmd.extend(compile_files)
        subprocess.run(cmd, check=True)

    shutil.copy2(obj_file, mod_inc / f"{name}.o")
    shutil.copy2(swiftmod, mod_inc / f"{name}.swiftmodule")
    swiftdoc = cdir / f"{name}.swiftdoc"
    if swiftdoc.exists():
        shutil.copy2(swiftdoc, mod_inc / f"{name}.swiftdoc")
PY

    # 2. Instrument staged copy of host Swift sources (`--rewrite-app-main` + `--emit-probe-runtime`)
    python3 - "$PLAN_JSON" "$BUILD_TMP/instrumented/host" "$ANALYZER_SCRIPT" <<'PY'
import json, pathlib, shutil, subprocess, sys

plan = json.loads(pathlib.Path(sys.argv[1]).read_text())
host_stage = pathlib.Path(sys.argv[2])
analyzer_script = sys.argv[3]
base_dir = plan["baseSourceDirectory"]

host_stage.mkdir(parents=True, exist_ok=True)
for idx, sdir in enumerate(plan["hostSourceDirectories"]):
    sub_dst = host_stage / f"dir_{idx}"
    cmd = [
        analyzer_script,
        "--base", base_dir,
        "--instrument-src", sdir,
        "--instrument-dst", str(sub_dst),
        "--rewrite-app-main",
    ]
    if idx == 0:
        cmd.append("--emit-probe-runtime")
    for ex in plan.get("excludeSubstrings", []):
        if ex:
            cmd.extend(["--exclude", ex])
    subprocess.run(cmd, check=True)

extra_files = plan.get("extraRootSwiftFiles", [])
if extra_files:
    extra_dst = host_stage / "extra_root"
    extra_dst.mkdir(parents=True, exist_ok=True)
    for fpath in extra_files:
        fp = pathlib.Path(fpath)
        if fp.is_file():
            shutil.copy2(fp, extra_dst / fp.name)
PY

    # 3. Generate StebeAppExportEntrypoint.swift (supporting both StebeApplicationScenarios AND zero-config @main App)
    python3 - "$BUILD_TMP/StebeAppExportEntrypoint.swift" "$PLAN_JSON" "$BUILD_TMP/instrumented/host" <<'PY'
import json, pathlib, sys

out_file = pathlib.Path(sys.argv[1])
plan = json.loads(pathlib.Path(sys.argv[2]).read_text())
host_stage = pathlib.Path(sys.argv[3])

app_type = plan.get("appType", "")
locked_scheme = plan.get("lockedColorScheme", "")
bundle_id = plan.get("bundleIdentifier", "com.stebe.app")
product_name = plan.get("productName", "App")

has_autodiscovered_root = any(
    "_stebeMakeAutodiscoveredAppRootView" in p.read_text(encoding="utf-8", errors="ignore")
    for p in host_stage.rglob("*.swift")
)

if not app_type:
    if not has_autodiscovered_root:
        sys.exit(f"run_exporter.sh: neither StebeApplicationScenarios nor @main App WindowGroup found in {plan['appDirectory']}")
    auto_conformer = f"""
struct _StebeAutodiscoveredAppScenarios: StebeApplicationScenarios {{
    var applicationIdentifier: String {{ {json.dumps(bundle_id)} }}
    var applicationDisplayName: String {{ {json.dumps(product_name)} }}
    var defaultScenarioIdentifier: String {{ "default" }}
    var scenarios: [StebeScenario] {{
        [
            StebeScenario(
                id: "default",
                title: "Default Launch",
                description: "Mounted directly from @main App WindowGroup."
            ) {{
                StebeScenarioSession(rootView: {{ _stebeMakeAutodiscoveredAppRootView() }})
            }}
        ]
    }}
}}
"""
    app_type = "_StebeAutodiscoveredAppScenarios"
else:
    auto_conformer = ""

if locked_scheme == "light":
    appearances_expr = "[.light]"
elif locked_scheme == "dark":
    appearances_expr = "[.dark]"
else:
    appearances_expr = "[.light, .dark]"

code = f"""import Foundation
import SwiftUI
import UIKit
{auto_conformer}
@main
struct StebeAppExportEntrypoint {{
    @MainActor
    private static func buildPlan(in window: UIWindow) -> ExporterSessionPlan {{
        let app = {app_type}()
        let explorer = MountedGraphExplorer(app: app)
        let exploration = explorer.explore(in: window)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let manifestData = try? encoder.encode(exploration.manifest)

        var jobs: [ScreenRenderJob] = []
        var seenJobKey = Set<String>()

        let devices: [RenderDeviceProfile] = [.iphone17Pro, .iphone12Mini]
        let appearances: [RenderAppearanceMode] = {appearances_expr}
        let dynamicTypes: [RenderDynamicTypePreset] = [.default, .accessibilityLarge]

        let primarySpec = exploration.renderSpecs.first

        for spec in exploration.renderSpecs {{
            let scenario = spec.scenario
            let steps = spec.replaySteps
            let isEntryScreen = (spec.screenSiteId == primarySpec?.screenSiteId
                && spec.stateId == primarySpec?.stateId
                && scenario.scenarioIdentifier == primarySpec?.scenario.scenarioIdentifier)
            for device in devices {{
                for appearance in appearances {{
                    for dynType in dynamicTypes {{
                        let key = [
                            spec.screenSiteId,
                            spec.stateId,
                            scenario.scenarioIdentifier,
                            device.profileId,
                            appearance.rawValue,
                            dynType.rawValue,
                        ].joined(separator: "|")
                        if !seenJobKey.insert(key).inserted {{ continue }}

                        let seedFiles = scenario.applicationSupportSeedFiles
                        let hook: (@MainActor (UIWindow) -> Void)? = {{ @MainActor win in
                            if !steps.isEmpty {{
                                MountedGraphExplorer.replaySteps(steps, in: win)
                            }} else {{
                                MountedGraphExplorer.settleInitialAsyncMount(in: win)
                            }}
                        }}
                        let needsRefPng = (device.profileId == "iphone-17-pro" && appearance == appearances.first && dynType == .default)
                            || isEntryScreen
                        jobs.append(
                            ScreenRenderJob(
                                screenSiteId: spec.screenSiteId,
                                stateId: spec.stateId,
                                scenarioId: scenario.scenarioIdentifier,
                                deviceProfile: device,
                                appearance: appearance,
                                dynamicTypePreset: dynType,
                                settleDelaySeconds: 0.03,
                                captureReferencePng: needsRefPng,
                                viewBuilder: {{
                                    InvisibleCatalystHost.setApplicationSupportSeedFiles(seedFiles)
                                    return scenario.makeSession().rootView
                                }},
                                afterMountHook: hook
                            )
                        )
                    }}
                }}
            }}
        }}

        return ExporterSessionPlan(
            compiledManifestData: manifestData,
            renderJobs: jobs
        )
    }}

    static func main() {{
        StebeExporterLauncher.runHeadlessSession {{ window in
            Self.buildPlan(in: window)
        }}
    }}
}}
"""
out_file.write_text(code)
PY

    # 4. Compile CoreText interposer dylib & SimlessTouchInjector.o
    xcrun --sdk iphoneos clang \
        -isysroot "$SDK_PATH" \
        -target "$TARGET_TRIPLE" \
        -dynamiclib \
        "$SCRIPT_DIR/IosCoreTextDynamicTypeInterposer.c" \
        -framework CoreText \
        -framework CoreGraphics \
        -framework CoreFoundation \
        -Wl,-undefined,dynamic_lookup \
        -o "$BUILD_TMP/IosDynamicTypeRaw.dylib"

    "$SCRIPT_DIR/retag_ios_macho_to_catalyst.sh" \
        "$BUILD_TMP/IosDynamicTypeRaw.dylib" \
        "$BUILD_TMP/DynamicTypeAndCoreText.dylib"
    codesign -s - --force "$BUILD_TMP/DynamicTypeAndCoreText.dylib" >/dev/null 2>&1

    xcrun --sdk iphoneos clang \
        -isysroot "$SDK_PATH" \
        -target "$TARGET_TRIPLE" \
        -fobjc-arc -O2 -c \
        "$SCRIPT_DIR/SimlessTouchInjector.m" \
        -o "$BUILD_TMP/SimlessTouchInjector.o"

    # 5. Build StebeAppExportHost.app, compile Assets.car, codesign, and symlink read-only bundleResources (zero SSD copy)
    mkdir -p "$BUILD_TMP/StebeAppExportHost.app/Contents/MacOS" "$BUILD_TMP/StebeAppExportHost.app/Contents/Resources"
    cp "$SCRIPT_DIR/Info.plist" "$BUILD_TMP/StebeAppExportHost.app/Contents/Info.plist"

    python3 - "$PLAN_JSON" "$BUILD_TMP" "$SDK_PATH" "$TARGET_TRIPLE" "$IOS_SDK_VERSION" "$SCRIPT_DIR/retag_ios_macho_to_catalyst.sh" <<'PY'
import json, os, pathlib, shutil, subprocess, sys

plan = json.loads(pathlib.Path(sys.argv[1]).read_text())
build_tmp = pathlib.Path(sys.argv[2])
sdk_path = sys.argv[3]
target = sys.argv[4]
ios_sdk_version = sys.argv[5]
retag_script = sys.argv[6]

app_bundle = build_tmp / "StebeAppExportHost.app"
resources_dir = app_bundle / "Contents" / "Resources"

if plan["assetCatalogs"]:
    cmd = [
        "xcrun", "actool",
        "--output-format", "human-readable-text",
        "--notices", "--warnings",
        "--platform", "iphoneos",
        "--minimum-deployment-target", ios_sdk_version,
        "--target-device", "iphone",
        "--compress-pngs",
        "--compile", str(resources_dir),
    ] + plan["assetCatalogs"]
    subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL)

staged_host_files = sorted(
    str(p) for p in (build_tmp / "instrumented" / "host").rglob("*.swift")
    if "/SelfTest/" not in str(p)
)
mod_objs = sorted(str(p) for p in (build_tmp / "mod_inc").glob("*.o"))

swift_cmd = [
    "xcrun", "--sdk", "iphoneos", "swiftc",
    "-sdk", sdk_path,
    "-target", target,
    "-swift-version", plan["hostSwiftVersion"],
    "-parse-as-library",
    "-Onone",
    "-D", "STEBE_EXPORT_HOST",
    "-I", str(build_tmp / "mod_inc"),
    "-Xlinker", "-stack_size", "-Xlinker", "0x800000",
    "-framework", "IOKit",
    "-module-name", "StebeAppExportHost",
]
if plan["hostPackageName"]:
    swift_cmd.extend(["-package-name", plan["hostPackageName"]])
if plan.get("hostSwiftFlags"):
    swift_cmd.extend(plan["hostSwiftFlags"])

swift_cmd.extend(plan["frameworkFiles"])
swift_cmd.extend(staged_host_files)
swift_cmd.extend(plan["exporterFiles"])
swift_cmd.append(str(build_tmp / "StebeAppExportEntrypoint.swift"))
swift_cmd.append(str(build_tmp / "SimlessTouchInjector.o"))
swift_cmd.extend(mod_objs)
swift_cmd.extend(["-o", str(build_tmp / "StebeLayerExporterHostRaw")])

subprocess.run(swift_cmd, check=True)
subprocess.run([
    retag_script,
    str(build_tmp / "StebeLayerExporterHostRaw"),
    str(app_bundle / "Contents" / "MacOS" / "StebeLayerExporterHost"),
], check=True)
subprocess.run(["codesign", "-s", "-", "--force", str(app_bundle)], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

# Attach bundleResources AFTER codesign using symlinks for directories (zero gigabyte SSD writes!)
for res in plan["bundleResources"]:
    src = pathlib.Path(res["sourcePath"]).resolve()
    if not src.exists():
        continue
    for base in (resources_dir, app_bundle):
        dst = base / res["bundleRelativePath"]
        dst.parent.mkdir(parents=True, exist_ok=True)
        if dst.is_symlink() or dst.is_file():
            dst.unlink()
        elif dst.is_dir():
            shutil.rmtree(dst)
        if src.is_dir():
            os.symlink(src, dst)
        else:
            shutil.copy2(src, dst)
PY

    mkdir -p "$CACHE_DIR"
    cp "$BUILD_TMP/DynamicTypeAndCoreText.dylib" "$DYLIB_PATH"
    if [[ -d "$APP_BUNDLE" ]]; then
        rm -r "$APP_BUNDLE"
    fi
    mv "$BUILD_TMP/StebeAppExportHost.app" "$APP_BUNDLE"
    if [[ -d "$BUILD_TMP" ]]; then
        rm -r "$BUILD_TMP"
    fi
fi

# Run headless Mac Catalyst explorer + exporter (zero Simulator, ~35 MB RAM).
STEBE_APP_DIR="$APP_DIR" \
STEBE_AST_REPORT_PATH="$AST_PATH" \
STEBE_EXPORT_OUTPUT_DIR="$OUT_DIR/renders" \
DYLD_INSERT_LIBRARIES="$DYLIB_PATH" \
    "$HOST_BIN"

if [[ -f "$OUT_DIR/renders/derived_runtime_manifest.json" ]]; then
    mv "$OUT_DIR/renders/derived_runtime_manifest.json" "$OUT_DIR/derived_runtime_manifest.json"
fi

if [[ "${STEBE_SKIP_VISUAL_PROOF:-0}" != "1" ]] && command -v go >/dev/null 2>&1; then
    PROOF_BIN="$CACHE_ROOT/stebe-visual-proof"
    if [[ ! -x "$PROOF_BIN" || "$REPO_ROOT/internal/visualproof/visual_proof_renderer.go" -nt "$PROOF_BIN" || "$REPO_ROOT/cmd/stebe-visual-proof/main.go" -nt "$PROOF_BIN" ]]; then
        (cd "$REPO_ROOT" && go build -o "$PROOF_BIN" ./cmd/stebe-visual-proof)
    fi
    "$PROOF_BIN" --renders-dir "$OUT_DIR/renders"
fi
