#!/usr/bin/env bash
# Retags an arm64 iOS Mach-O binary or dylib to Mac Catalyst (platform 6) in-place
# or to a destination path, then ad-hoc codesigns it so it runs invisibly on macOS
# with zero Simulator overhead.
#
# Usage:
#   retag_ios_macho_to_catalyst.sh <source_ios_macho> <dest_catalyst_macho>

set -euo pipefail

if [[ $# -ne 2 ]]; then
    echo "Usage: $0 <source_ios_macho> <dest_catalyst_macho>" >&2
    exit 1
fi

SRC_PATH="$1"
DST_PATH="$2"

mkdir -p "$(dirname "$DST_PATH")"

python3 - "$SRC_PATH" "$DST_PATH" <<'PY'
import pathlib
import struct
import sys

src_path = pathlib.Path(sys.argv[1])
dst_path = pathlib.Path(sys.argv[2])

data = bytearray(src_path.read_bytes())
if len(data) < 32:
    raise SystemExit(f"Input file too small to be Mach-O: {src_path}")

magic = struct.unpack_from("<I", data, 0)[0]
if magic != 0xFEEDFACF:
    raise SystemExit(f"Unsupported Mach-O magic 0x{magic:08x} in {src_path} (expected 64-bit little-endian arm64)")

ncmds = struct.unpack_from("<I", data, 16)[0]
offset = 32
patched = False

LC_BUILD_VERSION = 0x32
PLATFORM_MACCATALYST = 6

for _ in range(ncmds):
    cmd, cmdsize = struct.unpack_from("<II", data, offset)
    if cmd == LC_BUILD_VERSION:
        struct.pack_into("<I", data, offset + 8, PLATFORM_MACCATALYST)
        patched = True
        break
    offset += cmdsize

if not patched:
    raise SystemExit(f"LC_BUILD_VERSION load command not found in {src_path}")

dst_path.write_bytes(data)
dst_path.chmod(0o755)
PY

codesign -s - --force "$DST_PATH" >/dev/null 2>&1
