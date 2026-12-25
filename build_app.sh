#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="OrbDock"
APP_BUNDLE="${PROJECT_DIR}/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"
ICONSET_DIR="${PROJECT_DIR}/.build/AppIcon.iconset"

# Single-source version from VERSION file
APP_VERSION="$(tr -d '[:space:]' < "${PROJECT_DIR}/VERSION")"
# Derive numeric build version (e.g. 1.0.0 -> 10000, 1.2.3 -> 10203)
IFS='.' read -r VER_MAJOR VER_MINOR VER_PATCH <<< "${APP_VERSION}"
BUILD_NUMBER="$(( ${VER_MAJOR:-1} * 10000 + ${VER_MINOR:-0} * 100 + ${VER_PATCH:-0} ))"

echo "Building ${APP_NAME} v${APP_VERSION} (build ${BUILD_NUMBER}, release)..."
cd "${PROJECT_DIR}"

# SwiftPM records the oldest macOS the app runs on as the SDK it was built with, too. macOS goes by
# that record, and gives the app the controls of that older system. Tell it the SDK really used.
MIN_MACOS="14.0"
MACOS_SDK="$(xcrun --sdk macosx --show-sdk-version)"
LINK_FLAGS=(-Xlinker -platform_version -Xlinker macos -Xlinker "${MIN_MACOS}" -Xlinker "${MACOS_SDK}")
swift build -c release "${LINK_FLAGS[@]}"

BIN_PATH="$(swift build -c release "${LINK_FLAGS[@]}" --show-bin-path)/${APP_NAME}"
if ! xcrun vtool -show-build "${BIN_PATH}" | grep -qE "sdk ${MACOS_SDK//./\\.}$"; then
    echo "error: ${APP_NAME} is not marked as built with the macOS ${MACOS_SDK} SDK." >&2
    exit 1
fi

echo "Generating AppIcon.icns..."
rm -rf "${ICONSET_DIR}"
ICON_GEN_BIN="${PROJECT_DIR}/.build/generate_icon"
swiftc -O "${PROJECT_DIR}/scripts/generate_icon.swift" -o "${ICON_GEN_BIN}"
"${ICON_GEN_BIN}" "${ICONSET_DIR}"

echo "Assembling ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"
cp "${BIN_PATH}" "${MACOS_DIR}/${APP_NAME}"
# Drop debug references: they hold absolute build paths, user name included. Function names stay,
# so crash reports remain readable.
strip -S "${MACOS_DIR}/${APP_NAME}"
chmod +x "${MACOS_DIR}/${APP_NAME}"
iconutil -c icns "${ICONSET_DIR}" -o "${RESOURCES_DIR}/AppIcon.icns"

# The lake reflection's ripple shader. Without the Metal toolchain the app still builds and the
# lake simply settles into a still mirror.
echo "Compiling shaders..."
SHADER_AIR="${PROJECT_DIR}/.build/OrbDockShaders.air"
if xcrun metal -mmacosx-version-min=14.0 -c "${PROJECT_DIR}/Shaders/OrbDockShaders.metal" -o "${SHADER_AIR}" \
    && xcrun metallib "${SHADER_AIR}" -o "${RESOURCES_DIR}/OrbDockShaders.metallib"; then
    echo "Shaders compiled."
else
    echo "warning: Metal toolchain unavailable (xcodebuild -downloadComponent MetalToolchain); the lake reflection will be a still mirror." >&2
fi

# macOS 26+ draws the layered Liquid Glass icon from Assets.car; older systems keep
# the full-resolution AppIcon.icns above (actool's own fallback stops at 256 px).
ICON_COMPOSER_SRC="${PROJECT_DIR}/Resources/AppIcon.icon"
ICON_NAME_PLIST=""
ACTOOL_OUT="${PROJECT_DIR}/.build/actool"
rm -rf "${ACTOOL_OUT}"
mkdir -p "${ACTOOL_OUT}"
if [ -d "${ICON_COMPOSER_SRC}" ] && xcrun actool "${ICON_COMPOSER_SRC}" \
        --compile "${ACTOOL_OUT}" \
        --platform macosx \
        --minimum-deployment-target 14.0 \
        --app-icon AppIcon \
        --output-partial-info-plist "${ACTOOL_OUT}/partial.plist" > /dev/null 2>&1 \
    && [ -f "${ACTOOL_OUT}/Assets.car" ]; then
    echo "Compiled Liquid Glass icon (Assets.car)."
    cp "${ACTOOL_OUT}/Assets.car" "${RESOURCES_DIR}/Assets.car"
    ICON_NAME_PLIST="    <key>CFBundleIconName</key>
    <string>AppIcon</string>"
else
    echo "warning: could not compile Resources/AppIcon.icon (needs Xcode 26+); using AppIcon.icns only." >&2
fi

cat > "${CONTENTS_DIR}/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
${ICON_NAME_PLIST}
    <key>CFBundleIdentifier</key>
    <string>com.orbdock.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSMinimumSystemVersion</key>
    <string>${MIN_MACOS}</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAppleEventsUsageDescription</key>
    <string>OrbDock 需要请访达清倒废纸篓。</string>
    <key>NSDownloadsFolderUsageDescription</key>
    <string>OrbDock 会在 Dock 中显示“下载”堆栈，需要读取“下载”文件夹里最近的文件。</string>
</dict>
</plist>
EOF

# Sign the bundle. macOS remembers the permissions an app is granted by the certificate it is signed
# with (see docs/signing.md); SIGN_IDENTITY names one, or gives its SHA-1. The default, "-", is an
# ad-hoc signature: fine for trying things out, but every build is a new app to macOS.
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
ENTITLEMENTS="${PROJECT_DIR}/OrbDock.entitlements"
if [ "${SIGN_IDENTITY}" = "-" ]; then
    codesign --force --deep --entitlements "${ENTITLEMENTS}" --sign - "${APP_BUNDLE}"
else
    codesign --force --deep --options runtime --timestamp --entitlements "${ENTITLEMENTS}" --sign "${SIGN_IDENTITY}" "${APP_BUNDLE}"
fi
codesign --verify --deep --strict "${APP_BUNDLE}"

echo "Built successfully: ${APP_BUNDLE} (v${APP_VERSION})"
if [ "${SIGN_IDENTITY}" = "-" ]; then
    echo "warning: ad-hoc signature. The permissions granted to this build end with the next one; don't release it." >&2
fi
