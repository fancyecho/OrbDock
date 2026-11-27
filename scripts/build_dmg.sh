#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="OrbDock"
APP_BUNDLE="${PROJECT_DIR}/${APP_NAME}.app"
DIST_DIR="${PROJECT_DIR}/dist"
STAGING_DIR="${PROJECT_DIR}/.build/dmg_staging"

# 1. Build fresh release .app bundle (includes icon generation + ad-hoc signing)
"${PROJECT_DIR}/build_app.sh"

VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "${APP_BUNDLE}/Contents/Info.plist")"
DMG_NAME="${APP_NAME}-${VERSION}.dmg"
FINAL_DMG="${DIST_DIR}/${DMG_NAME}"
RW_DMG="${PROJECT_DIR}/.build/${APP_NAME}-rw.dmg"

mkdir -p "${DIST_DIR}"
rm -rf "${STAGING_DIR}" "${RW_DMG}" "${FINAL_DMG}"
mkdir -p "${STAGING_DIR}"

# 2. Stage OrbDock.app and /Applications drag-install symlink
cp -R "${APP_BUNDLE}" "${STAGING_DIR}/${APP_NAME}.app"
ln -s /Applications "${STAGING_DIR}/Applications"

# 3. Create writable DMG first so we can polish window layout cleanly
hdiutil create \
    -volname "${APP_NAME}" \
    -srcfolder "${STAGING_DIR}" \
    -ov \
    -format UDRW \
    "${RW_DMG}" >/dev/null

MOUNT_DIR="/Volumes/${APP_NAME}"
# Detach any leftover volume with the same name
if [ -d "${MOUNT_DIR}" ]; then
    hdiutil detach "${MOUNT_DIR}" -force >/dev/null 2>&1 || true
fi

hdiutil attach "${RW_DMG}" -mountpoint "${MOUNT_DIR}" -noverify -noautoopen >/dev/null

# Best-effort Finder window layout (skipped silently if Finder automation isn't available)
osascript << EOF >/dev/null 2>&1 || true
tell application "Finder"
    tell disk "${APP_NAME}"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {360, 220, 920, 560}
        set viewOptions to the icon view options of container window
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to 96
        set position of item "${APP_NAME}.app" of container window to {155, 165}
        set position of item "Applications" of container window to {405, 165}
        update without registering applications
        delay 0.6
        close
    end tell
end tell
EOF

sync
hdiutil detach "${MOUNT_DIR}" -quiet || hdiutil detach "${MOUNT_DIR}" -force >/dev/null 2>&1

# 4. Compress to final read-only UDZO DMG
hdiutil convert "${RW_DMG}" -format UDZO -imagekey zlib-level=9 -o "${FINAL_DMG}" >/dev/null
rm -rf "${STAGING_DIR}" "${RW_DMG}"

echo "DMG created successfully: ${FINAL_DMG}"
ls -lh "${FINAL_DMG}"
