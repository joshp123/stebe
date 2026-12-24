#!/usr/bin/env python3
# Single-source Xcode target (.xcodeproj/project.pbxproj + Xcode 27 project.xcproj)
# and SwiftPM package resolver for Stebe.
# Accepts:
#   - `/path/to/App.xcodeproj` (containing classic `project.pbxproj` or Xcode 27 `project.xcproj`)
#   - `/path/to/App.xcodeproj/project.xcproj` or `/path/to/App.xcodeproj/project.pbxproj`
#   - `/path/to/App.xcproj` or `/path/to/project.xcproj`
#   - A directory containing an `.xcodeproj` or `.xcproj`
#   - A directory containing `stebe_target.json` (which may set `"xcodeProject": "..."` to inherit
#     modules, Swift settings, asset catalogs, and bundle resources directly from the Xcode project)
#   - A standalone directory of SwiftUI `.swift` files.

import fnmatch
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

    remote_versions = {}
    for dep in pkg.get("dependencies", []):
        for sc in dep.get("sourceControl", []):
            ident = sc.get("identity", "")
            exact = sc.get("requirement", {}).get("exact", [])
            if ident and exact:
                remote_versions[ident.lower()] = (ident, exact[0])

    product_targets = {}
    for prod in pkg.get("products", []):
        product_targets[prod["name"]] = prod.get("targets", [])

    targets_by_name = {t["name"]: t for t in pkg.get("targets", []) if t.get("type") == "regular"}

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

    seed_products = [p for p in wanted_products if p in product_targets or p in targets_by_name]
    if not wanted_products:
        seed_products = list(product_targets.keys())
    for pname in seed_products:
        for tname in product_targets.get(pname, [pname]):
            visit_target(tname)

    return pkg_name, list(external_modules.values()) + ordered_local


def clean_product_and_bundle_id(merged_settings: dict, target_name: str, fallback_stem: str) -> tuple[str, str]:
    raw_product = str(merged_settings.get("PRODUCT_NAME", target_name or fallback_stem))
    product_name = raw_product.replace("$(TARGET_NAME)", target_name).replace("${TARGET_NAME}", target_name).strip()
    if not product_name or "$(" in product_name or "${" in product_name:
        product_name = target_name or fallback_stem

    safe_ident = re.sub(r"[^A-Za-z0-9-]+", "-", product_name).strip("-").lower() or "app"
    raw_unique = str(merged_settings.get("PROJECT_UNIQUE_VALUE", "app"))
    safe_unique = re.sub(r"[^A-Za-z0-9-]+", "-", raw_unique).strip("-").lower() or "app"
    raw_bundle = str(merged_settings.get("PRODUCT_BUNDLE_IDENTIFIER", f"com.stebe.{safe_ident}"))
    bundle_id = raw_bundle
    bundle_id = re.sub(r"\$\((?:TARGET_NAME|PRODUCT_NAME)(?::[^)]+)?\)", safe_ident, bundle_id)
    bundle_id = re.sub(r"\$\{(?:TARGET_NAME|PRODUCT_NAME)(?::[^}]+)?\}", safe_ident, bundle_id)
    bundle_id = re.sub(r"\$\(PROJECT_UNIQUE_VALUE(?::[^)]+)?\)", safe_unique, bundle_id)
    bundle_id = re.sub(r"\$\{PROJECT_UNIQUE_VALUE(?::[^}]+)?\}", safe_unique, bundle_id)
    if not bundle_id or "$(" in bundle_id or "${" in bundle_id:
        bundle_id = f"com.stebe.{safe_ident}"

    return product_name, bundle_id


def derive_swift_version_and_flags(merged_settings: dict) -> tuple[str, list[str]]:
    swift_ver_raw = str(merged_settings.get("SWIFT_VERSION", "6.0")).strip()
    swift_ver = "6" if swift_ver_raw.startswith("6") else "5"

    host_flags = []
    if merged_settings.get("SWIFT_DEFAULT_ACTOR_ISOLATION") == "MainActor":
        host_flags.extend(["-default-isolation", "MainActor"])

    approachable = str(merged_settings.get("SWIFT_APPROACHABLE_CONCURRENCY", "")).strip().upper()
    if approachable in ("YES", "TRUE", "1"):
        if swift_ver == "5":
            host_flags.extend([
                "-enable-bare-slash-regex",
                "-enable-upcoming-feature", "DisableOutwardActorInference",
                "-enable-upcoming-feature", "InferSendableFromCaptures",
                "-enable-upcoming-feature", "GlobalActorIsolatedTypesUsability",
                "-enable-upcoming-feature", "InferIsolatedConformances",
                "-enable-upcoming-feature", "NonisolatedNonsendingByDefault",
            ])
        else:
            host_flags.extend([
                "-enable-upcoming-feature", "InferIsolatedConformances",
                "-enable-upcoming-feature", "NonisolatedNonsendingByDefault",
            ])

    return swift_ver, host_flags


def extract_script_phase_bundle_resources(scripts: list[str], srcroot: pathlib.Path) -> list[dict]:
    bundle_resources = []
    for script in scripts:
        if not script:
            continue
        src_m = re.search(r"\$SRCROOT/([A-Za-z0-9_./-]+)", script)
        dst_m = re.search(r'UNLOCALIZED_RESOURCES_FOLDER_PATH\}?/([A-Za-z0-9_./-]+?)/?["\s]', script)
        if src_m and dst_m:
            cand_src = (srcroot / src_m.group(1)).resolve()
            cand_dst = dst_m.group(1).strip("/")
            if cand_src.exists() and cand_dst:
                bundle_resources.append({
                    "sourcePath": str(cand_src),
                    "bundleRelativePath": cand_dst,
                })
    return bundle_resources


def compute_common_base_dir(srcroot: pathlib.Path, pkg_dirs: list[pathlib.Path]) -> pathlib.Path:
    base_dir = srcroot
    for pkg_dir in pkg_dirs:
        common = pathlib.Path(os.path.commonpath([str(base_dir), str(pkg_dir)]))
        if common.name == "app" and common.parent != common:
            base_dir = common.parent
        elif common.parent != common:
            base_dir = common
    if base_dir == srcroot and srcroot.name == "app" and srcroot.parent != srcroot:
        base_dir = srcroot.parent
    return base_dir


def parse_pbxproj(xcodeproj_path: pathlib.Path, pbxproj_file: pathlib.Path, requested_products_override=None) -> dict:
    raw = subprocess.check_output(["/usr/bin/plutil", "-convert", "json", "-o", "-", str(pbxproj_file)], text=True)
    proj_json = json.loads(raw)
    objects = proj_json.get("objects", {})
    srcroot = xcodeproj_path.parent.resolve() if xcodeproj_path.suffix == ".xcodeproj" else pbxproj_file.parent.resolve()

    app_target = None
    for obj in objects.values():
        if obj.get("isa") == "PBXNativeTarget" and obj.get("productType") == "com.apple.product-type.application":
            app_target = obj
            break
    if not app_target:
        raise RuntimeError(f"No com.apple.product-type.application target found in {pbxproj_file}")

    merged_settings = {}
    root_obj = objects.get(proj_json.get("rootObject", ""), {})
    for cfg_list_id in [root_obj.get("buildConfigurationList"), app_target.get("buildConfigurationList")]:
        if not cfg_list_id or cfg_list_id not in objects:
            continue
        cfgs = [objects[cid] for cid in objects[cfg_list_id].get("buildConfigurations", []) if cid in objects]
        chosen = next((c for c in cfgs if c.get("name") == "Debug"), cfgs[0] if cfgs else None)
        if chosen:
            merged_settings.update(chosen.get("buildSettings", {}))

    target_name = app_target.get("name", xcodeproj_path.stem)
    product_name, bundle_id = clean_product_and_bundle_id(merged_settings, target_name, xcodeproj_path.stem)
    swift_ver, host_flags = derive_swift_version_and_flags(merged_settings)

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

    scripts = []
    for pid in app_target.get("buildPhases", []):
        phase = objects.get(pid, {})
        if phase.get("isa") == "PBXShellScriptBuildPhase":
            scripts.append(phase.get("shellScript", ""))
    bundle_resources = extract_script_phase_bundle_resources(scripts, srcroot)

    wanted_products = list(requested_products_override or [])
    if not wanted_products:
        for dep_id in app_target.get("packageProductDependencies", []):
            dep_obj = objects.get(dep_id, {})
            pname = dep_obj.get("productName")
            if pname:
                wanted_products.append(pname)

    modules = []
    resolved_pkg_dirs = []
    for pkg_ref_id in root_obj.get("packageReferences", []):
        pkg_ref = objects.get(pkg_ref_id, {})
        if pkg_ref.get("isa") == "XCLocalSwiftPackageReference" and pkg_ref.get("relativePath"):
            pkg_dir = (srcroot / pkg_ref["relativePath"]).resolve()
            if (pkg_dir / "Package.swift").is_file():
                _, resolved_mods = resolve_local_swift_package(pkg_dir, wanted_products)
                modules.extend(resolved_mods)
                resolved_pkg_dirs.append(pkg_dir)

    base_dir = compute_common_base_dir(srcroot, resolved_pkg_dirs)

    return {
        "xcodeProjectPath": str(xcodeproj_path.resolve()),
        "xcodeProjectFilePath": str(pbxproj_file.resolve()),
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


def strip_xcjson_comments_and_trailing_commas(raw: str) -> str:
    # Phase 1: strip `//...` and `/*...*/` comments outside double-quoted JSON strings.
    chars = []
    i = 0
    n = len(raw)
    in_str = False
    while i < n:
        ch = raw[i]
        if in_str:
            chars.append(ch)
            if ch == "\\" and i + 1 < n:
                chars.append(raw[i + 1])
                i += 2
                continue
            if ch == '"':
                in_str = False
            i += 1
            continue

        if ch == '"':
            in_str = True
            chars.append(ch)
            i += 1
            continue

        if ch == "/" and i + 1 < n:
            nxt = raw[i + 1]
            if nxt == "/":
                i += 2
                while i < n and raw[i] not in ("\n", "\r"):
                    i += 1
                continue
            if nxt == "*":
                i += 2
                while i + 1 < n and not (raw[i] == "*" and raw[i + 1] == "/"):
                    if raw[i] in ("\n", "\r"):
                        chars.append(raw[i])
                    i += 1
                i += 2
                continue

        chars.append(ch)
        i += 1

    no_comments = "".join(chars)

    # Phase 2: strip trailing commas immediately preceding `}` or `]` outside strings.
    out = []
    i = 0
    m = len(no_comments)
    in_str = False
    while i < m:
        ch = no_comments[i]
        if in_str:
            out.append(ch)
            if ch == "\\" and i + 1 < m:
                out.append(no_comments[i + 1])
                i += 2
                continue
            if ch == '"':
                in_str = False
            i += 1
            continue

        if ch == '"':
            in_str = True
            out.append(ch)
            i += 1
            continue

        if ch == ",":
            j = i + 1
            while j < m and no_comments[j] in (" ", "\t", "\n", "\r"):
                j += 1
            if j < m and no_comments[j] in ("}", "]"):
                i += 1
                continue

        out.append(ch)
        i += 1

    return "".join(out)


def load_xcproj_json(xcproj_file: pathlib.Path) -> dict:
    raw_text = xcproj_file.read_text(encoding="utf-8")
    cleaned = strip_xcjson_comments_and_trailing_commas(raw_text)
    try:
        return json.loads(cleaned)
    except json.JSONDecodeError:
        plutil = pathlib.Path("/usr/bin/plutil")
        if plutil.is_file():
            converted = subprocess.check_output(
                [str(plutil), "-convert", "json", "-o", "-", str(xcproj_file)],
                text=True,
            )
            return json.loads(converted)
        raise


def xcproj_setting_matches_debug_ios(cond_exprs: list[str]) -> bool:
    for expr in cond_exprs:
        if "=" not in expr:
            continue
        key, pat = expr.split("=", 1)
        key = key.strip().lower()
        pat = pat.strip()
        if key == "config":
            if not fnmatch.fnmatchcase("Debug", pat):
                return False
        elif key == "sdk":
            if not (
                pat == "auto"
                or fnmatch.fnmatchcase("iphoneos", pat)
                or fnmatch.fnmatchcase("iphoneos27.0", pat)
                or fnmatch.fnmatchcase("iphonesimulator", pat)
                or fnmatch.fnmatchcase("iphonesimulator27.0", pat)
            ):
                return False
        elif key == "arch":
            if not fnmatch.fnmatchcase("arm64", pat):
                return False
    return True


def merge_xcproj_build_settings(settings_dicts: list[dict]) -> dict:
    merged = {}
    for sdict in settings_dicts:
        if not isinstance(sdict, dict):
            continue
        for k, v in sdict.items():
            if "[" not in k:
                merged[k] = v
        for k, v in sdict.items():
            if "[" in k:
                base_key = k.split("[", 1)[0].strip()
                conds = re.findall(r"\[([^\]]+)\]", k)
                if base_key and xcproj_setting_matches_debug_ios(conds):
                    merged[base_key] = v
    return merged


def resolve_xcproj_node_path(raw_path: str, current_dir: pathlib.Path, srcroot: pathlib.Path):
    if not raw_path:
        return current_dir
    if raw_path.startswith("<"):
        if ">/" not in raw_path:
            return None
        anchor, rest = raw_path[1:].split(">/", 1)
        anchor_up = anchor.upper()
        if anchor_up in ("PROJECT", "SOURCE_ROOT", "SRCROOT"):
            return (srcroot / rest).resolve()
        # Non-source anchors (<PRODUCTS>, <SDKROOT>, <DEVELOPER_DIR>, etc.)
        return None
    p = pathlib.Path(raw_path)
    if p.is_absolute():
        return p.resolve()
    return (current_dir / p).resolve()


def extract_xcproj_membership_targets(raw_memberships) -> set[str]:
    targets = set()
    if not isinstance(raw_memberships, list):
        return targets
    for item in raw_memberships:
        ref = ""
        if isinstance(item, str):
            ref = item
        elif isinstance(item, dict):
            if isinstance(item.get("target"), str):
                targets.add(item["target"])
                continue
            bp = item.get("build-phase")
            if isinstance(bp, str):
                ref = bp
            elif isinstance(bp, dict) and isinstance(bp.get("build-phase"), str):
                ref = bp["build-phase"]
        if ref:
            # Formats: `"MyApp"` (on folders) or `"MyApp/compile-sources"` (on file references).
            targets.add(ref.split("/", 1)[0])
    return targets


def parse_xcproj(xcodeproj_path: pathlib.Path, xcproj_file: pathlib.Path, requested_products_override=None) -> dict:
    proj_json = load_xcproj_json(xcproj_file)
    if xcodeproj_path.is_dir() and xcodeproj_path.suffix == ".xcodeproj":
        srcroot = xcodeproj_path.parent.resolve()
        fallback_stem = xcodeproj_path.stem
    else:
        srcroot = xcproj_file.parent.resolve()
        fallback_stem = xcproj_file.stem if xcproj_file.stem != "project" else srcroot.name

    app_target = None
    for t in proj_json.get("targets", []):
        if not isinstance(t, dict):
            continue
        ptype = t.get("product-type", "")
        full_ptype = t.get("full-product-type", "")
        if ptype in ("application", "com.apple.product-type.application") or full_ptype == "com.apple.product-type.application":
            app_target = t
            break
    if not app_target:
        raise RuntimeError(f"No application target found in {xcproj_file}")

    target_name = app_target.get("name") or fallback_stem

    settings_layers = [proj_json.get("build-settings", {}), app_target.get("build-settings", {})]
    for spec_cfg in app_target.get("specialized-configurations", []):
        if isinstance(spec_cfg, dict) and spec_cfg.get("name") == "Debug":
            settings_layers.append(spec_cfg.get("build-settings", {}))
    merged_settings = merge_xcproj_build_settings(settings_layers)

    product_name, bundle_id = clean_product_and_bundle_id(merged_settings, target_name, fallback_stem)
    swift_ver, host_flags = derive_swift_version_and_flags(merged_settings)

    host_source_dirs = []
    fallback_folders = []
    member_swift_dirs = []
    unassigned_swift_dirs = []
    asset_catalogs = []
    exclude_substrings = ["/Mac/"]

    def add_unique(lst: list[str], val: str):
        if val and val not in lst:
            lst.append(val)

    def walk_files(nodes, current_dir: pathlib.Path):
        if not isinstance(nodes, list):
            return
        for node in nodes:
            if not isinstance(node, dict):
                continue
            kind = node.get("kind", "")
            raw_path = node.get("path", "")
            has_children = isinstance(node.get("children"), list)

            if kind == "folder":
                fdir = resolve_xcproj_node_path(raw_path, current_dir, srcroot)
                if fdir is None or not fdir.is_dir():
                    continue
                members = extract_xcproj_membership_targets(node.get("target-membership"))
                if target_name in members:
                    add_unique(host_source_dirs, str(fdir))
                elif not members:
                    add_unique(fallback_folders, str(fdir))
                else:
                    continue

                for xc in sorted(fdir.rglob("*.xcassets")):
                    add_unique(asset_catalogs, str(xc.resolve()))

                for exc in node.get("membership-exceptions", []):
                    if not isinstance(exc, dict):
                        continue
                    exc_target = exc.get("target")
                    if exc_target and exc_target != target_name:
                        continue
                    for ex_rel in exc.get("exclusions", []):
                        if isinstance(ex_rel, str) and ex_rel.strip("/"):
                            ex_abs = (fdir / ex_rel).resolve()
                            add_unique(exclude_substrings, str(ex_abs))
                continue

            if kind in ("group", "variant-group", "version-group") or has_children:
                next_dir = resolve_xcproj_node_path(raw_path, current_dir, srcroot) if raw_path else current_dir
                if next_dir is None:
                    continue
                if next_dir.suffix == ".xcassets" and next_dir.is_dir():
                    add_unique(asset_catalogs, str(next_dir))
                walk_files(node.get("children", []), next_dir)
                continue

            # Leaf file reference (`kind == "file-reference"` or `kind` omitted)
            fpath = resolve_xcproj_node_path(raw_path, current_dir, srcroot)
            if fpath is None:
                continue
            members = extract_xcproj_membership_targets(node.get("target-membership"))
            belongs = target_name in members
            unassigned = len(members) == 0
            if not belongs and not unassigned:
                continue

            if fpath.suffix == ".xcassets" and fpath.exists():
                add_unique(asset_catalogs, str(fpath))
            elif fpath.suffix == ".swift" and fpath.parent.is_dir():
                if belongs:
                    add_unique(member_swift_dirs, str(fpath.parent))
                else:
                    add_unique(unassigned_swift_dirs, str(fpath.parent))

    walk_files(proj_json.get("files", []), srcroot)

    for mdir in member_swift_dirs:
        add_unique(host_source_dirs, mdir)

    if not host_source_dirs:
        if fallback_folders:
            host_source_dirs.extend(fallback_folders)
        elif unassigned_swift_dirs:
            host_source_dirs.extend(unassigned_swift_dirs)
        elif any(srcroot.rglob("*.swift")):
            host_source_dirs.append(str(srcroot))

    if not asset_catalogs:
        for xc in sorted(srcroot.rglob("*.xcassets")):
            add_unique(asset_catalogs, str(xc.resolve()))

    scripts = []
    for phase in app_target.get("build-phases", []):
        if isinstance(phase, dict) and phase.get("kind") == "script":
            scripts.append(phase.get("script", ""))
    bundle_resources = extract_script_phase_bundle_resources(scripts, srcroot)

    wanted_products = list(requested_products_override or [])
    referenced_packages = set()
    for ppm in app_target.get("package-product-members", []):
        if not isinstance(ppm, dict):
            continue
        pname = ppm.get("product-name")
        if pname and not requested_products_override and pname not in wanted_products:
            wanted_products.append(pname)
        pkg_key = ppm.get("package")
        if isinstance(pkg_key, str) and pkg_key:
            referenced_packages.add(pkg_key)

    modules = []
    resolved_pkg_dirs = []
    local_pkg_entries = []
    for pkg in proj_json.get("packages", []):
        if not isinstance(pkg, dict):
            continue
        if pkg.get("kind") == "local" or ("path" in pkg and "repository" not in pkg):
            rel_path = pkg.get("path", "")
            if rel_path:
                pkg_dir = (srcroot / rel_path).resolve()
                if (pkg_dir / "Package.swift").is_file():
                    local_pkg_entries.append((pkg, rel_path, pkg_dir))

    for pkg, rel_path, pkg_dir in local_pkg_entries:
        if referenced_packages:
            candidates = {
                pkg.get("name", ""),
                pkg.get("id", ""),
                rel_path,
                pkg_dir.name,
            }
            if len(local_pkg_entries) > 1 and not (candidates & referenced_packages):
                continue
        _, resolved_mods = resolve_local_swift_package(pkg_dir, wanted_products)
        modules.extend(resolved_mods)
        resolved_pkg_dirs.append(pkg_dir)

    base_dir = compute_common_base_dir(srcroot, resolved_pkg_dirs)

    return {
        "xcodeProjectPath": str(xcodeproj_path.resolve()),
        "xcodeProjectFilePath": str(xcproj_file.resolve()),
        "productName": product_name,
        "bundleIdentifier": bundle_id,
        "baseSourceDirectory": str(base_dir),
        "hostSwiftVersion": swift_ver,
        "hostPackageName": "",
        "hostSwiftFlags": host_flags,
        "excludeSubstrings": exclude_substrings,
        "hostSourceDirectories": host_source_dirs,
        "modules": modules,
        "assetCatalogs": asset_catalogs,
        "bundleResources": bundle_resources,
    }


def parse_xcodeproj(xcodeproj_or_file: pathlib.Path, requested_products_override=None) -> dict:
    p = xcodeproj_or_file.resolve()
    if p.is_file():
        if p.name == "project.pbxproj":
            outer = p.parent if p.parent.suffix == ".xcodeproj" else p
            return parse_pbxproj(outer, p, requested_products_override)
        if p.name == "project.xcproj" or p.suffix == ".xcproj":
            outer = p.parent if p.parent.suffix == ".xcodeproj" else p
            return parse_xcproj(outer, p, requested_products_override)
        raise RuntimeError(f"Unsupported Xcode project file: {p}")

    xcproj_file = p / "project.xcproj"
    pbxproj_file = p / "project.pbxproj"
    if xcproj_file.is_file():
        return parse_xcproj(p, xcproj_file, requested_products_override)
    if pbxproj_file.is_file():
        return parse_pbxproj(p, pbxproj_file, requested_products_override)
    raise RuntimeError(f"Neither project.pbxproj nor project.xcproj found in {p}")


def resolve_target(raw_input_path: str) -> dict:
    in_path = pathlib.Path(os.path.expanduser(raw_input_path)).resolve()
    app_dir = in_path
    explicit_xcodeproj = None

    if in_path.is_file() and (in_path.name in ("project.xcproj", "project.pbxproj") or in_path.suffix == ".xcproj"):
        explicit_xcodeproj = in_path
        if in_path.parent.suffix == ".xcodeproj":
            app_dir = in_path.parent.parent
        else:
            app_dir = in_path.parent
    elif in_path.suffix == ".xcodeproj" and in_path.is_dir():
        explicit_xcodeproj = in_path
        app_dir = in_path.parent
    elif in_path.is_dir():
        if not (in_path / "stebe_target.json").is_file():
            proj_matches = sorted(in_path.glob("*.xcodeproj"))
            if proj_matches:
                explicit_xcodeproj = proj_matches[0]
            else:
                xcproj_matches = sorted(in_path.glob("*.xcproj"))
                if xcproj_matches:
                    explicit_xcodeproj = xcproj_matches[0]

    cfg_path = app_dir / "stebe_target.json"
    cfg = json.loads(cfg_path.read_text(encoding="utf-8")) if cfg_path.is_file() else {}

    if not explicit_xcodeproj and cfg.get("xcodeProject"):
        explicit_xcodeproj = expand_path(cfg["xcodeProject"], app_dir)

    base_plan = {
        "appDirectory": str(app_dir),
        "configPath": str(cfg_path) if cfg_path.is_file() else "",
        "xcodeProjectPath": "",
        "xcodeProjectFilePath": "",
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
