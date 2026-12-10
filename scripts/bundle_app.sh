#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG_FILE="$ROOT_DIR/Config/AppConfig.mk"

read_config() {
    local key="$1"
    grep -E "^${key}[[:space:]]*:=" "$CONFIG_FILE" | head -n 1 | sed -E 's/^[^:=]+:=[[:space:]]*//' | tr -d '\r'
}

APP_NAME="${APP_NAME:-$(read_config APP_NAME)}"
BUNDLE_ID="${BUNDLE_ID:-$(read_config BUNDLE_ID)}"
APP_VERSION="${APP_VERSION:-$(read_config APP_VERSION)}"
BUILD_NUMBER="${BUILD_NUMBER:-$(read_config BUILD_NUMBER)}"
MIN_MACOS="${MIN_MACOS:-$(read_config MIN_MACOS)}"

MODE="release"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --mode)
            MODE="${2:-}"
            shift 2
            ;;
        *)
            echo "Unknown argument: $1" >&2
            exit 2
            ;;
    esac
done

if [[ "$MODE" != "debug" && "$MODE" != "release" && "$MODE" != "universal" ]]; then
    echo "Invalid mode '$MODE'. Expected debug | release | universal." >&2
    exit 2
fi

BUILD_DIR="$ROOT_DIR/build"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/${APP_NAME}.app"
ICON_PATH="$BUILD_DIR/AppIcon.icns"

mkdir -p "$BUILD_DIR" "$DIST_DIR"

if [[ ! -f "$ICON_PATH" || "$ROOT_DIR/scripts/generate_icon.swift" -nt "$ICON_PATH" ]]; then
    echo "==> Generating AppIcon.icns"
    swift "$ROOT_DIR/scripts/generate_icon.swift" "$ICON_PATH"
fi

echo "==> Building ${APP_NAME} (${MODE}, minOS ${MIN_MACOS})"

MAIN_BIN=""
WATCHDOG_BIN=""

if [[ "$MODE" == "universal" ]]; then
    ARM_BUILD_PATH="$ROOT_DIR/.build/universal-arm64"
    X86_BUILD_PATH="$ROOT_DIR/.build/universal-x86_64"

    COMMON_FLAGS=(
        -c release
        -Xcc "-mmacosx-version-min=${MIN_MACOS}"
        -Xcxx "-mmacosx-version-min=${MIN_MACOS}"
        -Xswiftc "-target"
    )

    echo "    -> Building arm64 slice (arm64-apple-macosx${MIN_MACOS})"
    swift build \
        --package-path "$ROOT_DIR" \
        --build-path "$ARM_BUILD_PATH" \
        -c release \
        --arch arm64 \
        -Xcc "-mmacosx-version-min=${MIN_MACOS}" \
        -Xcxx "-mmacosx-version-min=${MIN_MACOS}" \
        -Xlinker -rpath -Xlinker "@executable_path/../Frameworks" \
        -Xswiftc "-target" -Xswiftc "arm64-apple-macosx${MIN_MACOS}"

    echo "    -> Building x86_64 slice (x86_64-apple-macosx${MIN_MACOS})"
    swift build \
        --package-path "$ROOT_DIR" \
        --build-path "$X86_BUILD_PATH" \
        -c release \
        --arch x86_64 \
        -Xcc "-mmacosx-version-min=${MIN_MACOS}" \
        -Xcxx "-mmacosx-version-min=${MIN_MACOS}" \
        -Xlinker -rpath -Xlinker "@executable_path/../Frameworks" \
        -Xswiftc "-target" -Xswiftc "x86_64-apple-macosx${MIN_MACOS}"

    ARM_BIN_DIR="$(swift build --package-path "$ROOT_DIR" --build-path "$ARM_BUILD_PATH" -c release --arch arm64 --show-bin-path)"
    X86_BIN_DIR="$(swift build --package-path "$ROOT_DIR" --build-path "$X86_BUILD_PATH" -c release --arch x86_64 --show-bin-path)"

    MAIN_BIN="$BUILD_DIR/${APP_NAME}-universal"
    WATCHDOG_BIN="$BUILD_DIR/ollama-watchdog-universal"

    lipo -create \
        "$ARM_BIN_DIR/$APP_NAME" \
        "$X86_BIN_DIR/$APP_NAME" \
        -output "$MAIN_BIN"

    lipo -create \
        "$ARM_BIN_DIR/OllamaWatchdog" \
        "$X86_BIN_DIR/OllamaWatchdog" \
        -output "$WATCHDOG_BIN"
else
    HOST_ARCH="$(uname -m)"
    swift build \
        --package-path "$ROOT_DIR" \
        -c "$MODE" \
        -Xcc "-mmacosx-version-min=${MIN_MACOS}" \
        -Xcxx "-mmacosx-version-min=${MIN_MACOS}" \
        -Xlinker -rpath -Xlinker "@executable_path/../Frameworks" \
        -Xswiftc "-target" -Xswiftc "${HOST_ARCH}-apple-macosx${MIN_MACOS}"

    BIN_DIR="$(swift build --package-path "$ROOT_DIR" -c "$MODE" --show-bin-path)"
    MAIN_BIN="$BIN_DIR/$APP_NAME"
    WATCHDOG_BIN="$BIN_DIR/OllamaWatchdog"
fi

echo "==> Assembling $APP_BUNDLE"
rm -rf "$APP_BUNDLE"
mkdir -p \
    "$APP_BUNDLE/Contents/MacOS" \
    "$APP_BUNDLE/Contents/Frameworks" \
    "$APP_BUNDLE/Contents/Helpers" \
    "$APP_BUNDLE/Contents/Resources"

cp "$MAIN_BIN" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
cp "$WATCHDOG_BIN" "$APP_BUNDLE/Contents/Helpers/ollama-watchdog"
cp "$ICON_PATH" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

DEV_DIR="$(xcode-select -p 2>/dev/null || true)"
CONCURRENCY_DYLIB=""
for candidate in \
    "${DEV_DIR}/usr/lib/swift-5.5/macosx/libswift_Concurrency.dylib" \
    "${DEV_DIR}/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift-5.5/macosx/libswift_Concurrency.dylib" \
    "/Library/Developer/CommandLineTools/usr/lib/swift-5.5/macosx/libswift_Concurrency.dylib"; do
    if [[ -f "$candidate" ]]; then
        CONCURRENCY_DYLIB="$candidate"
        break
    fi
done

if [[ -z "$CONCURRENCY_DYLIB" ]]; then
    echo "ERROR: Could not locate back-deployed libswift_Concurrency.dylib for macOS 11 support" >&2
    exit 1
fi

cp -f "$CONCURRENCY_DYLIB" "$APP_BUNDLE/Contents/Frameworks/libswift_Concurrency.dylib"
chmod 755 "$APP_BUNDLE/Contents/Frameworks/libswift_Concurrency.dylib"

chmod +x "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
chmod +x "$APP_BUNDLE/Contents/Helpers/ollama-watchdog"

printf "APPL????" > "$APP_BUNDLE/Contents/PkgInfo"

cat > "$APP_BUNDLE/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.productivity</string>
    <key>LSMinimumSystemVersion</key>
    <string>${MIN_MACOS}</string>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsLocalNetworking</key>
        <true/>
    </dict>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

echo "==> Ad-hoc codesigning $APP_BUNDLE"
codesign --force --sign - "$APP_BUNDLE/Contents/Frameworks/libswift_Concurrency.dylib"
codesign --force --sign - "$APP_BUNDLE/Contents/Helpers/ollama-watchdog"
codesign --force --deep --sign - "$APP_BUNDLE"

echo "==> Built $APP_BUNDLE"
