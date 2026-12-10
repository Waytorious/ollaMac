#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="OllaMac"
APP_BUNDLE="${ROOT_DIR}/dist/${APP_NAME}.app"
DMG_PATH="${ROOT_DIR}/dist/${APP_NAME}.dmg"

if [[ ! -d "${APP_BUNDLE}" ]]; then
    echo "error: ${APP_BUNDLE} not found. Run 'make universal' first." >&2
    exit 1
fi

STAGING_DIR="$(mktemp -d "${TMPDIR:-/tmp}/ollamac_dmg.XXXXXX")"
trap 'rm -rf "${STAGING_DIR}"' EXIT

echo "==> Staging ${APP_NAME}.app for DMG"
ditto "${APP_BUNDLE}" "${STAGING_DIR}/${APP_NAME}.app"
ln -s /Applications "${STAGING_DIR}/Applications"

rm -f "${DMG_PATH}"
echo "==> Creating compressed disk image at ${DMG_PATH}"
hdiutil create \
    -volname "${APP_NAME}" \
    -srcfolder "${STAGING_DIR}" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "${DMG_PATH}"

echo "==> Verifying ${DMG_PATH}"
hdiutil verify "${DMG_PATH}"
echo "==> Built ${DMG_PATH}"
