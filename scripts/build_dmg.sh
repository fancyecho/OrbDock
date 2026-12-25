#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="OrbDock"
APP_BUNDLE="${PROJECT_DIR}/${APP_NAME}.app"
DIST_DIR="${PROJECT_DIR}/dist"
STAGING_DIR="${PROJECT_DIR}/.build/dmg_staging"

# 0. Every release is signed with the same certificate, whose SHA-1 is kept in the repository. With
# any other, or none, everyone who updates would lose the permissions they granted to OrbDock.
fail() {
    echo "error: $1" >&2
    exit 1
}
CERTIFICATE_FILE="${PROJECT_DIR}/scripts/release-certificate.sha1"
[ -f "${CERTIFICATE_FILE}" ] || fail "no release certificate yet (scripts/release-certificate.sha1). See docs/signing.md."
CERTIFICATE="$(tr -d '[:space:]:' < "${CERTIFICATE_FILE}" | tr 'A-F' 'a-f')"
[[ "${CERTIFICATE}" =~ ^[0-9a-f]{40}$ ]] || fail "scripts/release-certificate.sha1 doesn't hold a SHA-1 fingerprint."
export SIGN_IDENTITY="${SIGN_IDENTITY:-${CERTIFICATE}}"
[ "${SIGN_IDENTITY}" != "-" ] || fail "a release can't have an ad-hoc signature. See docs/signing.md."
if [ "${SIGN_IDENTITY}" = "${CERTIFICATE}" ]; then
    IDENTITIES="$(security find-identity -p codesigning)"
    grep -qi "${CERTIFICATE}" <<< "${IDENTITIES}" \
        || fail "the release certificate and its private key aren't in the keychain. Import the backup; don't make a new one (docs/signing.md)."
fi

# 1. Build fresh release .app bundle (includes icon generation + codesign verification)
"${PROJECT_DIR}/build_app.sh"
codesign --verify -R="identifier \"com.orbdock.app\" and certificate leaf = H\"${CERTIFICATE}\"" "${APP_BUNDLE}" \
    || fail "OrbDock.app isn't signed with the release certificate (scripts/release-certificate.sha1)."

VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "${APP_BUNDLE}/Contents/Info.plist")"
DMG_NAME="${APP_NAME}-${VERSION}.dmg"
FINAL_DMG="${DIST_DIR}/${DMG_NAME}"
SHA_FILE="${FINAL_DMG}.sha256"
RW_DMG="${PROJECT_DIR}/.build/${APP_NAME}-rw.dmg"
MOUNT_DIR="$(mktemp -d "${PROJECT_DIR}/.build/dmg_mount.XXXXXX")"

cleanup() {
    if mount | grep -q "on ${MOUNT_DIR} "; then
        hdiutil detach "${MOUNT_DIR}" -quiet || hdiutil detach "${MOUNT_DIR}" -force >/dev/null 2>&1 || true
    fi
    rm -rf "${STAGING_DIR}" "${RW_DMG}" "${MOUNT_DIR}"
}
trap cleanup EXIT

mkdir -p "${DIST_DIR}"
rm -rf "${STAGING_DIR}" "${RW_DMG}" "${FINAL_DMG}" "${SHA_FILE}"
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

# Mount at a private temporary mountpoint so we never touch an existing user-mounted /Volumes/OrbDock
hdiutil attach "${RW_DMG}" -mountpoint "${MOUNT_DIR}" -noverify -noautoopen >/dev/null

# Best-effort Finder window layout (skipped silently if Finder automation isn't available)
osascript << EOF >/dev/null 2>&1 || true
tell application "Finder"
    tell (POSIX file "${MOUNT_DIR}" as alias)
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

# 4. Compress to final read-only UDZO DMG and write SHA-256 sidecar for verified auto-updates
hdiutil convert "${RW_DMG}" -format UDZO -imagekey zlib-level=9 -o "${FINAL_DMG}" >/dev/null
(cd "${DIST_DIR}" && shasum -a 256 "${DMG_NAME}" > "${DMG_NAME}.sha256")

echo "DMG created successfully: ${FINAL_DMG}"
ls -lh "${FINAL_DMG}" "${SHA_FILE}"
cat "${SHA_FILE}"
