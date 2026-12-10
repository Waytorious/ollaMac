#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG_FILE="$ROOT_DIR/Config/AppConfig.mk"

read_config() {
    local key="$1"
    grep -E "^${key}[[:space:]]*:=" "$CONFIG_FILE" | head -n 1 | sed -E 's/^[^:=]+:=[[:space:]]*//' | tr -d '\r'
}

APP_NAME="${APP_NAME:-$(read_config APP_NAME)}"
MIN_MACOS="${MIN_MACOS:-$(read_config MIN_MACOS)}"

REQUIRE_UNIVERSAL=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --universal)
            REQUIRE_UNIVERSAL=1
            shift
            ;;
        *)
            echo "Unknown argument: $1" >&2
            exit 2
            ;;
    esac
done

APP_BUNDLE="$ROOT_DIR/dist/${APP_NAME}.app"
MAIN_BIN="$APP_BUNDLE/Contents/MacOS/${APP_NAME}"
WATCHDOG_BIN="$APP_BUNDLE/Contents/Helpers/ollama-watchdog"
CONCURRENCY_DYLIB="$APP_BUNDLE/Contents/Frameworks/libswift_Concurrency.dylib"
INFO_PLIST="$APP_BUNDLE/Contents/Info.plist"
ICON_FILE="$APP_BUNDLE/Contents/Resources/AppIcon.icns"

for required in "$MAIN_BIN" "$WATCHDOG_BIN" "$CONCURRENCY_DYLIB" "$INFO_PLIST" "$ICON_FILE"; do
    if [[ ! -f "$required" ]]; then
        echo "ERROR: Missing required bundle file: $required" >&2
        exit 1
    fi
done

if [[ ! -s "$ICON_FILE" ]]; then
    echo "ERROR: AppIcon.icns is empty" >&2
    exit 1
fi

echo "==> Validating Info.plist"
plutil -lint "$INFO_PLIST"

check_minos_for_arch() {
    local bin="$1"
    local arch="$2"
    local minos
    minos="$(otool -l -arch "$arch" "$bin" | awk '/LC_BUILD_VERSION/{found=1} found && /minos/{print $2; exit}')"
    if [[ -z "$minos" ]]; then
        echo "ERROR: Could not find LC_BUILD_VERSION minos for $bin ($arch)" >&2
        exit 1
    fi
    if [[ "$minos" != "$MIN_MACOS" ]]; then
        echo "ERROR: $bin ($arch) has minos=$minos, expected $MIN_MACOS" >&2
        exit 1
    fi
    echo "    OK: $(basename "$bin") [$arch] minos=$minos"
}

verify_binary() {
    local bin="$1"
    local archs
    archs="$(lipo -archs "$bin")"
    echo "==> Verifying $(basename "$bin") (archs: $archs)"

    if [[ "$REQUIRE_UNIVERSAL" -eq 1 ]]; then
        if [[ "$archs" != *"arm64"* || "$archs" != *"x86_64"* ]]; then
            echo "ERROR: $bin is not a universal arm64 + x86_64 binary (found: $archs)" >&2
            exit 1
        fi
        check_minos_for_arch "$bin" "arm64"
        check_minos_for_arch "$bin" "x86_64"
    else
        local host_arch
        host_arch="$(uname -m)"
        check_minos_for_arch "$bin" "$host_arch"
    fi
}

verify_binary "$MAIN_BIN"
verify_binary "$WATCHDOG_BIN"

echo "==> Verifying @executable_path/../Frameworks LC_RPATH on $(basename "$MAIN_BIN")"
if [[ "$REQUIRE_UNIVERSAL" -eq 1 ]]; then
    for arch in arm64 x86_64; do
        if [[ "$(otool -l -arch "$arch" "$MAIN_BIN" | grep -F -c "@executable_path/../Frameworks")" -eq 0 ]]; then
            echo "ERROR: Missing @executable_path/../Frameworks LC_RPATH on $MAIN_BIN ($arch)" >&2
            exit 1
        fi
    done
else
    if [[ "$(otool -l "$MAIN_BIN" | grep -F -c "@executable_path/../Frameworks")" -eq 0 ]]; then
        echo "ERROR: Missing @executable_path/../Frameworks LC_RPATH on $MAIN_BIN" >&2
        exit 1
    fi
fi
echo "    OK: LC_RPATH contains @executable_path/../Frameworks"

DYLIB_ARCHS="$(lipo -archs "$CONCURRENCY_DYLIB")"
echo "==> Verifying libswift_Concurrency.dylib (archs: $DYLIB_ARCHS)"
if [[ "$REQUIRE_UNIVERSAL" -eq 1 ]]; then
    if [[ "$DYLIB_ARCHS" != *"arm64"* || "$DYLIB_ARCHS" != *"x86_64"* ]]; then
        echo "ERROR: libswift_Concurrency.dylib is not universal (found: $DYLIB_ARCHS)" >&2
        exit 1
    fi
fi

echo "==> Verifying code signature"
codesign --verify --deep --strict "$APP_BUNDLE"

echo "==> All bundle & binary checks passed for $APP_BUNDLE"
