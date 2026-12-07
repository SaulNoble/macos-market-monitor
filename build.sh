#!/usr/bin/env bash
set -euo pipefail

APP_NAME="行情监控"
APP_DIR="${APP_NAME}.app"
INSTALL_DESKTOP="${1:-}"

mkdir -p "${APP_DIR}/Contents/MacOS" "${APP_DIR}/Contents/Resources"

cat > "${APP_DIR}/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key>
    <string>com.local.marketmonitor</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
</dict>
</plist>
EOF

echo "正在编译 ${APP_NAME}.app ..."
swiftc -O Engines.swift MainApp.swift \
  -o "${APP_DIR}/Contents/MacOS/${APP_NAME}" \
  -framework Cocoa -framework WebKit -framework Carbon

cp ui.html ui.js "${APP_DIR}/Contents/Resources/"
echo "编译完成：$(pwd)/${APP_DIR}"

if [[ "${INSTALL_DESKTOP}" == "--install" ]]; then
  rm -rf "$HOME/Desktop/${APP_DIR}"
  cp -R "${APP_DIR}" "$HOME/Desktop/${APP_DIR}"
  echo "已安装到桌面：$HOME/Desktop/${APP_DIR}"
fi
