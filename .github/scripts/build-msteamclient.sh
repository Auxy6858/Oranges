#!/usr/bin/env bash
set -euo pipefail

# Builds Oranges' macOS Steam bridge (`steam.exe` + 64-bit/32-bit `msteamclient.dll` +
# x86-64 `msteamclient.so`) and installs it into ORANGES_BRIDGE_DIR
# (default: ~/Library/Application Support/Oranges/msteamclient).
#
# CI-only: run by .github/workflows/release.yml. End users never build the bridge;
# the compiled output ships inside the Oranges release bundle.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BRIDGE_SRC_DIR="$SCRIPT_DIR/../msteamclient"
INSTALL_ROOT="${ORANGES_BRIDGE_DIR:-$HOME/Library/Application Support/Oranges/msteamclient}"
PROTON_REPO="${PROTON_REPO:-https://github.com/ValveSoftware/Proton.git}"
PROTON_BRANCH="${PROTON_BRANCH:-proton_9.0}"
WINE_REPO="${WINE_REPO:-https://github.com/ValveSoftware/wine.git}"
WINE_BRANCH="${WINE_BRANCH:-proton_9.0}"
MACOS_MIN="${MACOSX_DEPLOYMENT_TARGET:-13.0}"
FETCH_WINE=0

for arg in "$@"; do
    case "$arg" in
        --fetch-wine) FETCH_WINE=1 ;;
        *)
            echo "Unknown option: $arg" >&2
            echo "Usage: $0 [--fetch-wine]" >&2
            exit 1
            ;;
    esac
done

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/oranges-msteamclient.XXXXXX")"
cleanup() {
    rm -rf "$WORK_DIR"
}
trap cleanup EXIT

if command -v brew >/dev/null 2>&1; then
    for formula in bison flex; do
        prefix="$(brew --prefix "$formula" 2>/dev/null || true)"
        if [[ -n "$prefix" && -d "$prefix/bin" ]]; then
            export PATH="$prefix/bin:$PATH"
        fi
    done
fi

require_cmd() {
    if ! command -v "$1" >/dev/null 2>&1; then
        echo "Missing required tool: $1" >&2
        exit 1
    fi
}

require_cmd clang
require_cmd clang++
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

if [[ -z "${WINE_SRC:-}" && "$FETCH_WINE" -eq 0 ]]; then
    echo ""
    echo "Built steam.exe only. Pass --fetch-wine (or set WINE_SRC=/path/to/wine) to also build msteamclient."
    exit 0
fi

require_cmd autoconf
require_cmd bison
require_cmd flex
require_cmd i686-w64-mingw32-gcc

if [[ -z "${WINE_SRC:-}" ]]; then
    echo "==> Fetching Wine source ($WINE_REPO @ $WINE_BRANCH)..."
    WINE_SRC="$WORK_DIR/wine-src"
    git clone --depth 1 --branch "$WINE_BRANCH" "$WINE_REPO" "$WINE_SRC"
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

echo "==> Patching msteamclient for macOS..."
python3 - "$WORK_DIR/proton/lsteamclient" <<'PY'
import pathlib, sys

root = pathlib.Path(sys.argv[1])

makefile_in = root / "Makefile.in"
mf = makefile_in.read_text(encoding="utf-8")
if "UNIX_LIBS" not in mf:
    updated = mf.replace(
        "UNIXLIB   = lsteamclient.so\n",
        "UNIXLIB   = lsteamclient.so\nUNIX_LIBS = -lc++\n",
        1,
    )
    assert updated != mf, "Could not locate UNIXLIB line in lsteamclient/Makefile.in"
    makefile_in.write_text(updated, encoding="utf-8")

unixlib = root / "unixlib.cpp"
ul = unixlib.read_text(encoding="utf-8")
old_apple_block = """#ifdef __APPLE__
    if (getenv( "STEAM_COMPAT_CLIENT_INSTALL_PATH" ))
        snprintf( path, PATH_MAX, "%s/steamclient.dylib", getenv( "STEAM_COMPAT_CLIENT_INSTALL_PATH" ) );
    else
    {
        WARN( "Old Steam client, falling back to DYLD environment to locate native steamclient "
              "library\\n" );
        strcpy( path, "steamclient.dylib" );
    }"""

new_apple_block = """#ifdef __APPLE__
    if (getenv( "ORANGES_STEAMCLIENT_DYLIB" ) && getenv( "ORANGES_STEAMCLIENT_DYLIB" )[0])
        snprintf( path, PATH_MAX, "%s", getenv( "ORANGES_STEAMCLIENT_DYLIB" ) );
    else if (getenv( "STEAM_CLIENT_DYLIB" ) && getenv( "STEAM_CLIENT_DYLIB" )[0])
        snprintf( path, PATH_MAX, "%s", getenv( "STEAM_CLIENT_DYLIB" ) );
    else if (getenv( "STEAM_COMPAT_CLIENT_INSTALL_PATH" ) && getenv( "STEAM_COMPAT_CLIENT_INSTALL_PATH" )[0])
        snprintf( path, PATH_MAX, "%s/steamclient.dylib", getenv( "STEAM_COMPAT_CLIENT_INSTALL_PATH" ) );
    else if (getenv( "HOME" ))
        snprintf( path, PATH_MAX, "%s/Library/Application Support/Steam/Steam.AppBundle/Steam/Contents/MacOS/steamclient.dylib", getenv( "HOME" ) );
    else
        strcpy( path, "/Applications/Steam.app/Contents/MacOS/steamclient.dylib" );"""

assert old_apple_block in ul, "Could not locate __APPLE__ block in lsteamclient/unixlib.cpp"
unixlib.write_text(ul.replace(old_apple_block, new_apple_block, 1), encoding="utf-8")
PY

echo "==> Staging msteamclient into Wine source tree..."
rm -rf "$WINE_SRC/dlls/msteamclient"
cp -R "$WORK_DIR/proton/lsteamclient" "$WINE_SRC/dlls/msteamclient"
# Rename Valve's lsteamclient module to msteamclient (files, specs, makefile, sources).
(
    cd "$WINE_SRC/dlls/msteamclient"
    for f in $(find . -name '*lsteamclient*'); do mv "$f" "$(dirname "$f")/$(basename "$f" | sed 's/lsteamclient/msteamclient/g')"; done
    grep -rIl lsteamclient . | xargs sed -i.bak 's/lsteamclient/msteamclient/g'
    find . -name '*.bak' -delete
)

python3 - "$WINE_SRC/configure.ac" <<'PY'
import pathlib, sys

ac_path = pathlib.Path(sys.argv[1])
text = ac_path.read_text(encoding="utf-8")
entry = "WINE_CONFIG_MAKEFILE(dlls/msteamclient)\n"
if entry not in text:
    anchor = "WINE_CONFIG_MAKEFILE(dlls/localui/tests)\n"
    assert anchor in text, "Could not locate dlls/localui/tests anchor in configure.ac"
    text = text.replace(anchor, anchor + entry, 1)
    ac_path.write_text(text, encoding="utf-8")
PY

echo "==> Generating Wine headers, syscall tables, and configure script..."
(
    cd "$WINE_SRC"
    if [[ -x dlls/winevulkan/make_vulkan && ! -f include/wine/vulkan.h ]]; then
        ./dlls/winevulkan/make_vulkan -x vk.xml
    fi
    if [[ -x tools/make_specfiles ]]; then
        ./tools/make_specfiles || true
    fi
    if [[ -x tools/make_requests ]]; then
        ./tools/make_requests
    fi
    autoheader
    autoconf
)

WINE_BUILD="$WORK_DIR/wine-build"
mkdir -p "$WINE_BUILD"
JOBS="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
export MACOSX_DEPLOYMENT_TARGET="$MACOS_MIN"

RUN_PREFIX=()
if [[ "$(uname -m)" == "arm64" ]]; then
    if arch -x86_64 /usr/bin/true 2>/dev/null; then
        RUN_PREFIX=(arch -x86_64)
    else
        echo "Error: Building x86-64 Wine msteamclient on Apple Silicon requires Rosetta 2 (install via softwareupdate --install-rosetta)." >&2
        exit 1
    fi
fi

echo "==> Configuring x86-64 Wine build for msteamclient (64-bit + 32-bit WoW64)..."
(
    cd "$WINE_BUILD"
    "${RUN_PREFIX[@]}" "$WINE_SRC/configure" \
        --enable-win64 \
        --enable-archs=i386,x86_64 \
        --disable-tests \
        --without-x \
        --without-freetype \
        --without-gnutls \
        --without-vulkan \
        --without-opengl \
        --without-coreaudio \
        --without-oss \
        --without-cups \
        --without-dbus \
        --without-fontconfig \
        --without-gstreamer \
        --without-krb5 \
        --without-ldap \
        --without-pcap \
        --without-pcsclite \
        --without-pulse \
        --without-sane \
        --without-sdl \
        --without-udev \
        --without-usb \
        --without-v4l2 \
        --without-wayland \
        CC="clang -arch x86_64 -mmacosx-version-min=$MACOS_MIN" \
        CXX="clang++ -arch x86_64 -mmacosx-version-min=$MACOS_MIN -std=gnu++17" \
        CROSSCC="x86_64-w64-mingw32-gcc" \
        i386_CC="i686-w64-mingw32-gcc" \
        x86_64_CC="x86_64-w64-mingw32-gcc"
)

UNIX_TARGET="dlls/msteamclient/msteamclient.so"
if grep -q '^dlls/msteamclient/x86_64-unix/msteamclient.so:' "$WINE_BUILD/Makefile"; then
    UNIX_TARGET="dlls/msteamclient/x86_64-unix/msteamclient.so"
fi

echo "==> Building msteamclient.dll (x86_64 & i386) and $UNIX_TARGET..."
(
    cd "$WINE_BUILD"
    "${RUN_PREFIX[@]}" make -j"$JOBS" \
        dlls/msteamclient/x86_64-windows/msteamclient.dll \
        dlls/msteamclient/i386-windows/msteamclient.dll \
        "$UNIX_TARGET"
)

cp "$WINE_BUILD/$UNIX_TARGET" "$INSTALL_ROOT/wine/x86_64-unix/msteamclient.so"
cp "$WINE_BUILD/dlls/msteamclient/x86_64-windows/msteamclient.dll" "$INSTALL_ROOT/wine/x86_64-windows/msteamclient.dll"
cp "$WINE_BUILD/dlls/msteamclient/i386-windows/msteamclient.dll" "$INSTALL_ROOT/wine/i386-windows/msteamclient.dll"

ARTIFACTS+=(
    "wine/x86_64-unix/msteamclient.so"
    "wine/x86_64-windows/msteamclient.dll"
    "wine/i386-windows/msteamclient.dll"
)

echo "==> Verifying built bridge artifacts..."
lipo -info "$INSTALL_ROOT/wine/x86_64-unix/msteamclient.so"
file "$INSTALL_ROOT/wine/x86_64-unix/msteamclient.so" \
     "$INSTALL_ROOT/wine/x86_64-windows/msteamclient.dll" \
     "$INSTALL_ROOT/wine/i386-windows/msteamclient.dll" \
     "$INSTALL_ROOT/wine/x86_64-windows/steam.exe"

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
