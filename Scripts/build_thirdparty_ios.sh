#!/bin/bash
#
# build_thirdparty_ios.sh
#
# Cross-compiles OpenColorIO / OpenImageIO / OpenEXR / Imath and their
# transitive dependencies from source via vcpkg, statically, for iOS device
# (arm64) and iOS Simulator (arm64), then packages both slices into
# TristimulatorThirdParty.xcframework.
#
# Each triplet uses its own vcpkg --x-install-root so manifest mode never
# evicts the macOS prefix or the sibling iOS slice.
#
# Idempotent: re-running with unchanged manifest + iOS triplets is a cache hit.
#
# Environment:
#   THIRDPARTY_ROOT  (optional) location of vcpkg clone + install prefixes
#                    default: $HOME/Library/Caches/Tristimulator/ThirdParty
#   SRCROOT          (optional) repo root. Default: parent of Scripts/
#   VCPKG_BASELINE   (optional) override vcpkg baseline SHA from vcpkg.json
#   FORCE_REBUILD    (optional) set to 1 to ignore cache hash

set -euo pipefail

# -----------------------------------------------------------------------------
# Toolchain
#
# Use Xcode's developer dir, and clear any macOS-specific SDK/CC overrides so
# vcpkg cleanly uses macosx for host build tools and iphoneos/iphonesimulator
# (from the triplets) for target libraries.
# -----------------------------------------------------------------------------

if [ -d /Applications/Xcode.app/Contents/Developer ]; then
    export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
fi
unset SDKROOT CC CXX MACOSX_DEPLOYMENT_TARGET IPHONEOS_DEPLOYMENT_TARGET

case ":$PATH:" in
    *":/opt/homebrew/bin:"*) ;;
    *) [ -d /opt/homebrew/bin ] && export PATH="/opt/homebrew/bin:$PATH" ;;
esac
case ":$PATH:" in
    *":/usr/local/bin:"*) ;;
    *) [ -d /usr/local/bin ] && export PATH="/usr/local/bin:$PATH" ;;
esac

# -----------------------------------------------------------------------------
# Paths
# -----------------------------------------------------------------------------

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${SRCROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}"
THIRDPARTY_ROOT="${THIRDPARTY_ROOT:-$HOME/Library/Caches/Tristimulator/ThirdParty}"

VCPKG_DIR="$THIRDPARTY_ROOT/vcpkg"
IOS_INSTALL_ROOT="$THIRDPARTY_ROOT/installed-ios"
SIM_INSTALL_ROOT="$THIRDPARTY_ROOT/installed-ios-simulator"
XCFRAMEWORKS_DIR="$THIRDPARTY_ROOT/xcframeworks"
XCFRAMEWORK_PATH="$XCFRAMEWORKS_DIR/TristimulatorThirdParty.xcframework"

IOS_TRIPLET="arm64-ios-tristimulator"
SIM_TRIPLET="arm64-ios-simulator-tristimulator"

MANIFEST="$REPO_ROOT/vcpkg.json"
CONFIGURATION="$REPO_ROOT/vcpkg-configuration.json"
TRIPLETS_DIR="$REPO_ROOT/Triplets"
HASH_FILE="$XCFRAMEWORKS_DIR/.tristimulator-ios-hash"

log() { printf "[build_thirdparty_ios] %s\n" "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }

[ -f "$MANIFEST" ] || die "Missing vcpkg.json at $MANIFEST"
[ -f "$CONFIGURATION" ] || die "Missing vcpkg-configuration.json at $CONFIGURATION"
[ -f "$TRIPLETS_DIR/$IOS_TRIPLET.cmake" ] || die "Missing $TRIPLETS_DIR/$IOS_TRIPLET.cmake"
[ -f "$TRIPLETS_DIR/$SIM_TRIPLET.cmake" ] || die "Missing $TRIPLETS_DIR/$SIM_TRIPLET.cmake"

# -----------------------------------------------------------------------------
# Cache check
# -----------------------------------------------------------------------------

MANIFEST_HASH=$(
    {
        cat "$MANIFEST"
        cat "$CONFIGURATION"
        cat "$TRIPLETS_DIR/$IOS_TRIPLET.cmake"
        cat "$TRIPLETS_DIR/$SIM_TRIPLET.cmake"
    } | shasum -a 256 | awk '{print $1}'
)

if [ "${FORCE_REBUILD:-0}" != "1" ] && [ -f "$HASH_FILE" ] && [ -d "$XCFRAMEWORK_PATH" ]; then
    STORED_HASH=$(cat "$HASH_FILE" 2>/dev/null || true)
    if [ "$STORED_HASH" = "$MANIFEST_HASH" ]; then
        log "cache hit ($MANIFEST_HASH) -- nothing to do"
        exit 0
    fi
fi

log "manifest hash $MANIFEST_HASH -- building iOS third-party libs + XCFramework"

# -----------------------------------------------------------------------------
# Bootstrap or update vcpkg
# -----------------------------------------------------------------------------

mkdir -p "$THIRDPARTY_ROOT"

if [ ! -d "$VCPKG_DIR/.git" ]; then
    log "cloning vcpkg into $VCPKG_DIR"
    git clone --filter=blob:none https://github.com/microsoft/vcpkg "$VCPKG_DIR"
fi

BASELINE_FROM_MANIFEST=$(
    /usr/bin/python3 -c '
import json, sys
try:
    with open(sys.argv[1]) as f:
        m = json.load(f)
    print(m.get("builtin-baseline", "") or "")
except Exception:
    pass
' "$MANIFEST"
)

VCPKG_REF="${VCPKG_BASELINE:-$BASELINE_FROM_MANIFEST}"
[ -n "$VCPKG_REF" ] || die "No builtin-baseline in vcpkg.json and no VCPKG_BASELINE set"

(
    cd "$VCPKG_DIR"
    git fetch --quiet origin || true
    git checkout --quiet --detach "origin/$VCPKG_REF" 2>/dev/null \
        || git checkout --quiet --detach "$VCPKG_REF"
)

if [ ! -x "$VCPKG_DIR/vcpkg" ]; then
    log "bootstrapping vcpkg"
    "$VCPKG_DIR/bootstrap-vcpkg.sh" -disableMetrics
fi

if ! command -v pkg-config >/dev/null 2>&1; then
    log "no system pkg-config -- installing pkgconf via vcpkg"
    ( cd "$VCPKG_DIR" && ./vcpkg install pkgconf --disable-metrics )
    PKGCONF_BIN="$VCPKG_DIR/installed/arm64-osx/tools/pkgconf"
    if [ -x "$PKGCONF_BIN/pkgconf" ] && [ ! -e "$PKGCONF_BIN/pkg-config" ]; then
        ln -sf pkgconf "$PKGCONF_BIN/pkg-config"
    fi
    [ -d "$PKGCONF_BIN" ] && export PATH="$PKGCONF_BIN:$PATH"
fi

command -v pkg-config >/dev/null 2>&1 || die "pkg-config not found on PATH"

# -----------------------------------------------------------------------------
# Build both iOS triplets into isolated install roots
# -----------------------------------------------------------------------------

install_triplet() {
    local triplet="$1"
    local install_root="$2"
    log "running vcpkg install for $triplet -> $install_root"
    "$VCPKG_DIR/vcpkg" install \
        --triplet="$triplet" \
        --overlay-triplets="$TRIPLETS_DIR" \
        --x-install-root="$install_root" \
        --x-manifest-root="$REPO_ROOT" \
        --clean-after-build \
        --disable-metrics

    [ -d "$install_root/$triplet/lib" ] || die "vcpkg install completed but $install_root/$triplet/lib is missing"
}

install_triplet "$IOS_TRIPLET" "$IOS_INSTALL_ROOT"
install_triplet "$SIM_TRIPLET" "$SIM_INSTALL_ROOT"

# -----------------------------------------------------------------------------
# Merge static libraries per slice and create XCFramework
# -----------------------------------------------------------------------------

STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/tristimulator-xcfw.XXXXXX")"
trap 'rm -rf "$STAGE_DIR"' EXIT

merge_slice() {
    local triplet="$1"
    local install_root="$2"
    local lib_dir="$install_root/$triplet/lib"
    local out_lib="$STAGE_DIR/$triplet/libTristimulatorThirdParty.a"
    mkdir -p "$STAGE_DIR/$triplet"

    # Collect unique real .a files (skip symlinks like libpng.a -> libpng16.a).
    local libs=()
    while IFS= read -r path; do
        [ -n "$path" ] && libs+=("$path")
    done < <(
        /usr/bin/python3 - "$lib_dir" <<'PY'
import os, sys
lib_dir = sys.argv[1]
seen = set()
for name in sorted(os.listdir(lib_dir)):
    if not name.endswith(".a"):
        continue
    full = os.path.join(lib_dir, name)
    real = os.path.realpath(full)
    if real not in seen and os.path.isfile(real):
        seen.add(real)
        print(real)
PY
    )

    [ "${#libs[@]}" -gt 0 ] || die "No static libraries found in $lib_dir"
    log "merging ${#libs[@]} static libs for $triplet -> $out_lib"
    xcrun libtool -static -o "$out_lib" "${libs[@]}"
}

merge_slice "$IOS_TRIPLET" "$IOS_INSTALL_ROOT"
merge_slice "$SIM_TRIPLET" "$SIM_INSTALL_ROOT"

mkdir -p "$XCFRAMEWORKS_DIR"
rm -rf "$XCFRAMEWORK_PATH"

log "creating $XCFRAMEWORK_PATH"
xcodebuild -create-xcframework \
    -library "$STAGE_DIR/$IOS_TRIPLET/libTristimulatorThirdParty.a" \
    -headers "$IOS_INSTALL_ROOT/$IOS_TRIPLET/include" \
    -library "$STAGE_DIR/$SIM_TRIPLET/libTristimulatorThirdParty.a" \
    -headers "$SIM_INSTALL_ROOT/$SIM_TRIPLET/include" \
    -output "$XCFRAMEWORK_PATH"

echo "$MANIFEST_HASH" > "$HASH_FILE"
log "done. XCFramework: $XCFRAMEWORK_PATH"
