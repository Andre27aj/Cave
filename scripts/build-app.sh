#!/bin/sh
# Construit Cave.app (release) dans ./dist à partir du paquet Swift.
# Usage : scripts/build-app.sh [--install]   (--install copie dans ~/Applications)
# Signature : définir CODESIGN_IDENTITY="Developer ID Application: …" pour signer (sinon signature ad hoc).
set -eu
cd "$(dirname "$0")/.."

VERSION="${VERSION:-0.1.0}"
swift build -c release --product CaveApp
swift build -c release --product cave
BIN="$(swift build -c release --show-bin-path)"

APP="dist/Cave.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Helpers"
cp "$BIN/CaveApp" "$APP/Contents/MacOS/Cave"
# La CLI va dans Helpers : "cave" et "Cave" se confondent sur un disque insensible à la casse.
cp "$BIN/cave" "$APP/Contents/Helpers/cave"
cp Sources/CaveCore/Resources/recipes.json "$APP/Contents/Resources/recipes.json"
if [ -f Resources/AppIcon.icns ]; then cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"; fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Cave</string>
  <key>CFBundleDisplayName</key><string>Cave</string>
  <key>CFBundleIdentifier</key><string>app.cave.launcher</string>
  <key>CFBundleExecutable</key><string>Cave</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>Programme Windows</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Default</string>
      <key>LSItemContentTypes</key>
      <array><string>com.microsoft.windows-executable</string><string>com.microsoft.msi-installer</string><string>com.microsoft.windows-batch</string></array>
    </dict>
    <dict>
      <key>CFBundleTypeName</key><string>Archive</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key><array><string>public.zip-archive</string></array>
    </dict>
  </array>
  <key>UTImportedTypeDeclarations</key>
  <array>
    <dict>
      <key>UTTypeIdentifier</key><string>com.microsoft.windows-executable</string>
      <key>UTTypeDescription</key><string>Programme Windows</string>
      <key>UTTypeConformsTo</key><array><string>public.data</string><string>public.executable</string></array>
      <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>exe</string></array></dict>
    </dict>
    <dict>
      <key>UTTypeIdentifier</key><string>com.microsoft.msi-installer</string>
      <key>UTTypeDescription</key><string>Installeur Windows</string>
      <key>UTTypeConformsTo</key><array><string>public.data</string></array>
      <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>msi</string></array></dict>
    </dict>
    <dict>
      <key>UTTypeIdentifier</key><string>com.microsoft.windows-batch</string>
      <key>UTTypeDescription</key><string>Script Windows</string>
      <key>UTTypeConformsTo</key><array><string>public.data</string></array>
      <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>bat</string><string>cmd</string></array></dict>
    </dict>
  </array>
</dict>
</plist>
PLIST

IDENTITY="${CODESIGN_IDENTITY:--}"
codesign --force --deep --options runtime --sign "$IDENTITY" "$APP"
echo "✓ $APP"

if [ "${1:-}" = "--install" ]; then
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/Cave.app"
  cp -R "$APP" "$HOME/Applications/Cave.app"
  echo "✓ installé dans ~/Applications/Cave.app"
fi
