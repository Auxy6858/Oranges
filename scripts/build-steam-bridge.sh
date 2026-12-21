#!/usr/bin/env bash
set -euo pipefail

# Builds Oranges' macOS Steam bridge (`lsteamclient` + `steam.exe`) for x86-64 Wine
# and installs it into ~/Library/Application Support/Oranges/steam-bridge/.
#
# Prerequisites on macOS:
#   brew install mingw-w64 git python3
#   WINE_SRC=/path/to/wine-source ./scripts/build-steam-bridge.sh

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BRIDGE_SRC_DIR="$SCRIPT_DIR/steam-bridge"
INSTALL_ROOT="${ORANGES_BRIDGE_DIR:-$HOME/Library/Application Support/Oranges/steam-bridge}"
PROTON_REPO="${PROTON_REPO:-https://github.com/ValveSoftware/Proton.git}"
PROTON_BRANCH="${PROTON_BRANCH:-proton_9.0}"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/oranges-steam-bridge.XXXXXX")"

cleanup() {
    rm -rf "$WORK_DIR"
}
trap cleanup EXIT

require_cmd() {
    if ! command -v "$1" >/dev/null 2>&1; then
        echo "Missing required tool: $1" >&2
        exit 1
    fi
}

require_cmd clang
require_cmd git
require_cmd python3
require_cmd x86_64-w64-mingw32-gcc

mkdir -p \
    "$INSTALL_ROOT/wine/x86_64-unix" \
    "$INSTALL_ROOT/wine/x86_64-windows" \
    "$INSTALL_ROOT/wine/i386-windows"

echo "==> Building steam.exe helper..."
x86_64-w64-mingw32-gcc -O2 -municode -Wall -Wextra \
    "$BRIDGE_SRC_DIR/steam_helper.c" \
    -o "$INSTALL_ROOT/wine/x86_64-windows/steam.exe" \
    -ladvapi32

ARTIFACTS=("wine/x86_64-windows/steam.exe")

if [[ -z "${WINE_SRC:-}" ]]; then
    echo ""
    echo "Built steam.exe, but WINE_SRC is not set so lsteamclient.dll / lsteamclient.so were skipped."
    echo "To build the full lsteamclient bridge (required for Steam DRM titles like Mirror's Edge):"
    echo "  1. Check out or locate your Wine build tree (matching your installed x86-64 Wine)."
    echo "  2. Re-run: WINE_SRC=/path/to/wine-source $0"
    exit 0
fi

if [[ ! -d "$WINE_SRC/dlls" ]]; then
    echo "WINE_SRC does not look like a Wine source tree (missing dlls/): $WINE_SRC" >&2
    exit 1
fi

echo "==> Fetching ValveSoftware/Proton ($PROTON_BRANCH) lsteamclient..."
git clone --depth 1 --filter=blob:none --sparse --branch "$PROTON_BRANCH" \
    "$PROTON_REPO" "$WORK_DIR/proton"
git -C "$WORK_DIR/proton" sparse-checkout set lsteamclient
PROTON_COMMIT="$(git -C "$WORK_DIR/proton" rev-parse HEAD)"

echo "==> Adapting lsteamclient for macOS steamclient.dylib..."
python3 - "$WORK_DIR/proton/lsteamclient" <<'PY'
import pathlib, sys

root = pathlib.Path(sys.argv[1])
for path in root.rglob("*"):
    if path.suffix not in {".c", ".cpp", ".h"}:
        continue
    text = path.read_text(encoding="utf-8", errors="ignore")
    updated = text.replace("steamclient.so", "steamclient.dylib")
    if updated != text:
        path.write_text(updated, encoding="utf-8")
PY

echo "==> Staging lsteamclient into Wine source tree ($WINE_SRC/dlls/lsteamclient)..."
rm -rf "$WINE_SRC/dlls/lsteamclient"
cp -R "$WORK_DIR/proton/lsteamclient" "$WINE_SRC/dlls/lsteamclient"

echo "==> Building lsteamclient inside Wine tree..."
if [[ -f "$WINE_SRC/dlls/lsteamclient/Makefile" ]]; then
    make -C "$WINE_SRC/dlls/lsteamclient" -j"$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
else
    echo "Note: Run ./configure in $WINE_SRC with lsteamclient enabled, then build dlls/lsteamclient."
    echo "Once built, copy:"
    echo "  x86_64-unix/lsteamclient.so   -> $INSTALL_ROOT/wine/x86_64-unix/"
    echo "  x86_64-windows/lsteamclient.dll -> $INSTALL_ROOT/wine/x86_64-windows/"
    echo "  i386-windows/lsteamclient.dll -> $INSTALL_ROOT/wine/i386-windows/"
    exit 0
fi

for rel in \
    "x86_64-unix/lsteamclient.so" \
    "x86_64-windows/lsteamclient.dll" \
    "i386-windows/lsteamclient.dll"; do
    src="$WINE_SRC/dlls/lsteamclient/$rel"
    if [[ -f "$src" ]]; then
        cp "$src" "$INSTALL_ROOT/wine/$rel"
        ARTIFACTS+=("wine/$rel")
    fi
done

python3 - "$INSTALL_ROOT/bridge-meta.json" "$PROTON_COMMIT" "${ARTIFACTS[@]}" <<'PY'
import datetime, json, pathlib, sys

out = pathlib.Path(sys.argv[1])
commit = sys.argv[2]
artifacts = sys.argv[3:]
payload = {
    "protonCommit": commit,
    "builtAt": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "artifacts": artifacts,
}
out.write_text(json.dumps(payload, indent=2, sort_keys=True) + "\n", encoding="utf-8")
PY

echo "==> Steam bridge installed to: $INSTALL_ROOT"
