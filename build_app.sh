#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_NAME="LiteProxy"
APP_BUNDLE="${ROOT_DIR}/build/${APP_NAME}.app"

cd "${ROOT_DIR}"
echo "[1/3] Compiling ${APP_NAME} (release via swiftc)..."
mkdir -p "${ROOT_DIR}/build"
BIN_PATH="${ROOT_DIR}/build/${APP_NAME}"
ARCH="$(uname -m)"
swiftc -O -parse-as-library \
  -target "${ARCH}-apple-macosx13.0" \
  -framework SwiftUI -framework AppKit -framework UniformTypeIdentifiers -framework ServiceManagement \
  "${ROOT_DIR}"/Sources/LiteProxy/*.swift \
  -o "${BIN_PATH}"
echo "[2/3] Packaging ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources"
cp "${BIN_PATH}" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"

cat > "${APP_BUNDLE}/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleExecutable</key>
  <string>LiteProxy</string>
  <key>CFBundleIdentifier</key>
  <string>io.liteproxy.app</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>LiteProxy</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.2.0</string>
  <key>CFBundleVersion</key>
  <string>2</string>
  <key>LSMinimumSystemVersion</key>
  <string>13.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
PLIST

echo "[3/3] Ad-hoc signing ${APP_BUNDLE}..."
codesign --force --deep --sign - "${APP_BUNDLE}"

echo "Done! App bundle ready at:"
echo "  ${APP_BUNDLE}"
