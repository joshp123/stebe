#!/usr/bin/env python3
# Single-source Xcode target + SwiftPM package resolver for Stebe Primitives 1 & 2.
# Accepts:
#   - `/path/to/App.xcodeproj`
#   - A directory containing an `.xcodeproj`
#   - A directory containing `stebe_target.json` (which may set `"xcodeProject": "..."` to inherit
#     modules, Swift settings, asset catalogs, and bundle resources directly from the real `.xcodeproj`
#     without duplicating target configuration)
#   - A standalone directory of SwiftUI `.swift` files.

import json
import os
import pathlib
import re
import subprocess
import sys


def expand_path(raw: str, relative_to: pathlib.Path) -> pathlib.Path:
    expanded = os.path.expanduser(raw)
    p = pathlib.Path(expanded)
    if not p.is_absolute():
        p = (relative_to / p).resolve()
    return p.resolve()


def find_swiftpm_cached_repo(identity: str, version: str):
    cache_dir = pathlib.Path.home() / "Library" / "Caches" / "org.swift.swiftpm" / "repositories"
    if not cache_dir.is_dir():
        return None
    candidates = sorted(cache_dir.glob(f"{identity}-*"))
    if not candidates:
        candidates = [p for p in sorted(cache_dir.iterdir()) if p.name.lower().startswith(identity.lower() + "-")]
    for repo in candidates:
        tags_out = subprocess.run(
            ["git", "-C", str(repo), "tag", "-l"],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
        ).stdout.splitlines()
        tag_set = set(t.strip() for t in tags_out if t.strip())
        ref = version if version in tag_set else (f"v{version}" if f"v{version}" in tag_set else None)
        if ref:
            return {"repoPath": str(repo), "ref": ref}
    return None


def resolve_local_swift_package(pkg_dir: pathlib.Path, wanted_products: list[str]):
    raw = subprocess.check_output(
        ["xcrun", "swift", "package", "--package-path", str(pkg_dir), "dump-package"],
        text=True,
    )
    pkg = json.loads(raw)
    pkg_name = pkg.get("name", pkg_dir.name)

    # Map external remote dependencies (e.g. swift-protobuf 1.39.0, swift-fsrs 6.0.0)
    remote_versions = {}
    for dep in pkg.get("dependencies", []):
        for sc in dep.get("sourceControl", []):
            ident = sc.get("identity", "")
            exact = sc.get("requirement", {}).get("exact", [])
            if ident and exact:
                remote_versions[ident.lower()] = (ident, exact[0])

    # Map product name -> target names
    product_targets = {}
    for prod in pkg.get("products", []):
        product_targets[prod["name"]] = prod.get("targets", [])

    targets_by_name = {t["name"]: t for t in pkg.get("targets", []) if t.get("type") == "regular"}

    # Walk transitive closure of wanted products
    external_modules = {}
    ordered_local = []
    visited_local = set()

    def visit_target(tname: str):
        if tname in visited_local or tname not in targets_by_name:
            return
        visited_local.add(tname)
        t = targets_by_name[tname]
        dep_names = []
        for d in t.get("dependencies", []):
            if "byName" in d and d["byName"] and d["byName"][0]:
                child = d["byName"][0]
                visit_target(child)
                dep_names.append(child)
            elif "target" in d and d["target"] and d["target"][0]:
                child = d["target"][0]
                visit_target(child)
                dep_names.append(child)
            elif "product" in d and d["product"]:
                prod_info = d["product"]
                prod_name = prod_info[0]
                dep_pkg_ident = (prod_info[1] or prod_name).lower()
                if prod_name not in external_modules and dep_pkg_ident in remote_versions:
                    orig_ident, ver = remote_versions[dep_pkg_ident]
                    cached = find_swiftpm_cached_repo(orig_ident, ver)
                    if cached:
                        norm_ident = orig_ident.replace("-", "").replace("_", "").lower()
                        pkg_flag = prod_name if norm_ident == prod_name.lower() else orig_ident
                        external_modules[prod_name] = {
                            "name": prod_name,
                            "packageName": pkg_flag,
                            "swiftVersion": "5",
                            "dependencies": [],
                            "sourceDirectories": [],
                            "instrument": False,
                            "gitArchive": {
                                "repoPath": cached["repoPath"],
                                "ref": cached["ref"],
                                "subpath": f"Sources/{prod_name}",
                            },
                        }
                if prod_name in external_modules:
                    dep_names.append(prod_name)

        src_sub = t.get("path") or f"Sources/{tname}"
        src_dir = (pkg_dir / src_sub).resolve()
        # Instrument local SwiftUI UI targets so view & branch probes fire across package UI modules too!
        uses_swiftui = False
        if src_dir.is_dir():
            for sp in src_dir.rglob("*.swift"):
                txt = sp.read_text(encoding="utf-8", errors="ignore")
                if "import SwiftUI" in txt:
                    uses_swiftui = True
                    break

        ordered_local.append({
            "name": tname,
            "packageName": pkg_name,
            "swiftVersion": "6",
            "dependencies": dep_names,
            "sourceDirectories": [str(src_dir)],
            "instrument": uses_swiftui,
        })

    seed_products = wanted_products or list(product_targets.keys())
    for pname in seed_products:
        for tname in product_targets.get(pname, [pname]):
            visit_target(tname)

    return pkg_name, list(external_modules.values()) + ordered_local


def parse_xcodeproj(xcodeproj_path: pathlib.Path, requested_products_override=None):
    pbxproj = xcodeproj_path / "project.pbxproj"
    raw = subprocess.check_output(["/usr/bin/plutil", "-convert", "json", "-o", "-", str(pbxproj)], text=True)
    proj_json = json.loads(raw)
    objects = proj_json.get("objects", {})
    srcroot = xcodeproj_path.parent.resolve()

    # Locate primary iOS application native target
    app_target = None
    for obj in objects.values():
        if obj.get("isa") == "PBXNativeTarget" and obj.get("productType") == "com.apple.product-type.application":
            app_target = obj
            break
    if not app_target:
        raise RuntimeError(f"No com.apple.product-type.application target found in {xcodeproj_path}")

    # Merge project-level and target-level Debug build settings
    merged_settings = {}
    root_obj = objects.get(proj_json.get("rootObject", ""), {})
    for cfg_list_id in [root_obj.get("buildConfigurationList"), app_target.get("buildConfigurationList")]:
        if not cfg_list_id or cfg_list_id not in objects:
            continue
        cfgs = [objects[cid] for cid in objects[cfg_list_id].get("buildConfigurations", []) if cid in objects]
        chosen = next((c for c in cfgs if c.get("name") == "Debug"), cfgs[0] if cfgs else None)
        if chosen:
            merged_settings.update(chosen.get("buildSettings", {}))

    product_name = merged_settings.get("PRODUCT_NAME", app_target.get("name", xcodeproj_path.stem))
    if "$(" in product_name:
        product_name = app_target.get("name", xcodeproj_path.stem)
    bundle_id = merged_settings.get("PRODUCT_BUNDLE_IDENTIFIER", f"com.stebe.{product_name.lower()}")
    swift_ver_raw = str(merged_settings.get("SWIFT_VERSION", "6.0"))
    swift_ver = "6" if swift_ver_raw.startswith("6") else "5"

    host_flags = []
    if merged_settings.get("SWIFT_DEFAULT_ACTOR_ISOLATION") == "MainActor":
        host_flags.extend(["-default-isolation", "MainActor"])

    # Synchronized root source groups (Xcode 16+) with fallback to classic PBXFileReference Swift sources
    host_source_dirs = []
    asset_catalogs = []
    for gid in app_target.get("fileSystemSynchronizedGroups", []):
        g = objects.get(gid, {})
        rel = g.get("path", "")
        if rel:
            gdir = (srcroot / rel).resolve()
            if gdir.is_dir():
                host_source_dirs.append(str(gdir))
                for xc in sorted(gdir.rglob("*.xcassets")):
                    asset_catalogs.append(str(xc.resolve()))

    if not host_source_dirs:
        seen_dirs = set()
        for obj in objects.values():
            if obj.get("isa") == "PBXFileReference":
                path_val = obj.get("path", "")
                if path_val.endswith(".swift"):
                    cand = (srcroot / path_val).resolve().parent
                    if cand.is_dir() and str(cand) not in seen_dirs:
                        seen_dirs.add(str(cand))
        if seen_dirs:
            host_source_dirs.extend(sorted(seen_dirs))
        elif any(srcroot.rglob("*.swift")):
            host_source_dirs.append(str(srcroot))
        for xc in sorted(srcroot.rglob("*.xcassets")):
            if str(xc.resolve()) not in asset_catalogs:
                asset_catalogs.append(str(xc.resolve()))

    # Discover shell-script resource copy phases (e.g. `$SRCROOT/Resources` -> `Resources/`)
    bundle_resources = []
    for pid in app_target.get("buildPhases", []):
        phase = objects.get(pid, {})
        if phase.get("isa") == "PBXShellScriptBuildPhase":
            script = phase.get("shellScript", "")
            src_m = re.search(r'\$SRCROOT/([A-Za-z0-9_./-]+)', script)
            dst_m = re.search(r'UNLOCALIZED_RESOURCES_FOLDER_PATH\}?/([A-Za-z0-9_./-]+?)/?["\s]', script)
            if src_m and dst_m:
                cand_src = (srcroot / src_m.group(1)).resolve()
                cand_dst = dst_m.group(1).strip("/")
                if cand_src.exists() and cand_dst:
                    bundle_resources.append({
                        "sourcePath": str(cand_src),
                        "bundleRelativePath": cand_dst,
                    })

    # Local SwiftPM package references & product dependencies
    wanted_products = list(requested_products_override or [])
    if not wanted_products:
        for dep_id in app_target.get("packageProductDependencies", []):
            dep_obj = objects.get(dep_id, {})
            pname = dep_obj.get("productName")
            if pname:
                wanted_products.append(pname)

    modules = []
    base_dir = srcroot
    for pkg_ref_id in root_obj.get("packageReferences", []):
        pkg_ref = objects.get(pkg_ref_id, {})
        if pkg_ref.get("isa") == "XCLocalSwiftPackageReference" and pkg_ref.get("relativePath"):
            pkg_dir = (srcroot / pkg_ref["relativePath"]).resolve()
            if (pkg_dir / "Package.swift").is_file():
                _, resolved_mods = resolve_local_swift_package(pkg_dir, wanted_products)
                modules.extend(resolved_mods)
                # Common ancestor directory for clean relative file paths in AST reports
                common = pathlib.Path(os.path.commonpath([str(srcroot), str(pkg_dir)]))
                if common.name == "app" and common.parent != common:
                    base_dir = common.parent
                elif common.parent != common:
                    base_dir = common

    if base_dir == srcroot and srcroot.name == "app" and srcroot.parent != srcroot:
        base_dir = srcroot.parent

    return {
        "xcodeProjectPath": str(xcodeproj_path.resolve()),
        "productName": product_name,
        "bundleIdentifier": bundle_id,
        "baseSourceDirectory": str(base_dir),
        "hostSwiftVersion": swift_ver,
        "hostPackageName": "",
        "hostSwiftFlags": host_flags,
        "excludeSubstrings": ["/Mac/"],
        "hostSourceDirectories": host_source_dirs,
        "modules": modules,
        "assetCatalogs": asset_catalogs,
        "bundleResources": bundle_resources,
    }


def resolve_target(raw_input_path: str) -> dict:
    in_path = pathlib.Path(os.path.expanduser(raw_input_path)).resolve()
    app_dir = in_path
    explicit_xcodeproj = None

    if in_path.suffix == ".xcodeproj" and in_path.is_dir():
        explicit_xcodeproj = in_path
        app_dir = in_path.parent
    elif in_path.is_dir():
        proj_matches = sorted(in_path.glob("*.xcodeproj"))
        if proj_matches and not (in_path / "stebe_target.json").is_file():
            explicit_xcodeproj = proj_matches[0]

    cfg_path = app_dir / "stebe_target.json"
    cfg = json.loads(cfg_path.read_text(encoding="utf-8")) if cfg_path.is_file() else {}

    if not explicit_xcodeproj and cfg.get("xcodeProject"):
        explicit_xcodeproj = expand_path(cfg["xcodeProject"], app_dir)

    base_plan = {
        "appDirectory": str(app_dir),
        "configPath": str(cfg_path) if cfg_path.is_file() else "",
        "xcodeProjectPath": "",
        "productName": app_dir.name,
        "bundleIdentifier": f"com.stebe.{app_dir.name.lower()}",
        "baseSourceDirectory": str(app_dir),
        "hostSwiftVersion": "5",
        "hostPackageName": "",
        "hostSwiftFlags": [],
        "excludeSubstrings": [],
        "hostSourceDirectories": [],
        "astSourceDirectories": [],
        "modules": [],
        "assetCatalogs": [],
        "bundleResources": [],
    }

    if explicit_xcodeproj:
        xc = parse_xcodeproj(explicit_xcodeproj, cfg.get("packageProducts"))
        base_plan.update(xc)
        base_plan["astSourceDirectories"] = list(xc.get("hostSourceDirectories", []))
        base_plan["appDirectory"] = str(app_dir)

    # Apply any overrides or additions from stebe_target.json
    if cfg.get("baseSourceDirectory"):
        base_plan["baseSourceDirectory"] = str(expand_path(cfg["baseSourceDirectory"], app_dir))
    if cfg.get("productName"):
        base_plan["productName"] = cfg["productName"]
    if cfg.get("bundleIdentifier"):
        base_plan["bundleIdentifier"] = cfg["bundleIdentifier"]
    if cfg.get("hostSwiftVersion"):
        base_plan["hostSwiftVersion"] = str(cfg["hostSwiftVersion"])
    if "hostPackageName" in cfg:
        base_plan["hostPackageName"] = cfg["hostPackageName"]
    if cfg.get("hostSwiftFlags"):
        for fl in cfg["hostSwiftFlags"]:
            if fl not in base_plan["hostSwiftFlags"]:
                base_plan["hostSwiftFlags"].append(fl)
    if cfg.get("excludeSubstrings"):
        for ex in cfg["excludeSubstrings"]:
            if ex not in base_plan["excludeSubstrings"]:
                base_plan["excludeSubstrings"].append(ex)
    if "hostSourceDirectories" in cfg:
        base_plan["hostSourceDirectories"] = [
            str(expand_path(d, app_dir)) for d in cfg["hostSourceDirectories"]
        ]
    if cfg.get("modules"):
        resolved_mods = []
        for m in cfg["modules"]:
            mc = dict(m)
            mc["sourceDirectories"] = [str(expand_path(d, app_dir)) for d in m.get("sourceDirectories", [])]
            if "instrument" not in mc:
                uses_swiftui = False
                for sd in mc["sourceDirectories"]:
                    sdp = pathlib.Path(sd)
                    if sdp.is_dir():
                        for sp in sdp.rglob("*.swift"):
                            if "import SwiftUI" in sp.read_text(encoding="utf-8", errors="ignore"):
                                uses_swiftui = True
                                break
                mc["instrument"] = uses_swiftui
            resolved_mods.append(mc)
        base_plan["modules"] = resolved_mods
    if cfg.get("assetCatalogs"):
        for ac in cfg["assetCatalogs"]:
            acp = str(expand_path(ac, app_dir))
            if acp not in base_plan["assetCatalogs"]:
                base_plan["assetCatalogs"].append(acp)
    if cfg.get("bundleResources"):
        by_rel = {r["bundleRelativePath"]: r for r in base_plan["bundleResources"]}
        for r in cfg["bundleResources"]:
            by_rel[r["bundleRelativePath"]] = {
                "sourcePath": str(expand_path(r["sourcePath"], app_dir)),
                "bundleRelativePath": r["bundleRelativePath"],
            }
        base_plan["bundleResources"] = list(by_rel.values())

    return base_plan


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit("Usage: resolve_xcode_target.py <appDirOrXcodeproj>")
    print(json.dumps(resolve_target(sys.argv[1]), indent=2))
