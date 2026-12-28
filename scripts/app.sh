#!/bin/bash
# Builds dist/Oh My Midi.app. Pass "install" to copy it to /Applications as well.
set -euo pipefail
source "$(dirname "$0")/env.sh"
cd "$ROOT"
"$ROOT/scripts/build.sh" release
"$ROOT/scripts/denoiser.sh"
BIN="$ROOT/.build/release"
APP="$ROOT/dist/Oh My Midi.app"
VERSION="$(git describe --tags --abbrev=0 2>/dev/null | sed 's/^v//' || true)"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/OhMyMidi" "$APP/Contents/MacOS/OhMyMidi"
cp -R "$BIN/OhMyMidi_OMMRender.bundle" "$APP/Contents/Resources/"
cp -R "$ROOT"/Sources/OMMCore/Languages/*.lproj "$APP/Contents/Resources/"
cp -R "$ROOT/.build/denoiser" "$APP/Contents/Resources/Denoiser"

ICONSET="$ROOT/.build/AppIcon.iconset"
"$BIN/OhMyMidi" icon "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Oh My Midi</string>
  <key>CFBundleDisplayName</key><string>Oh My Midi</string>
  <key>CFBundleIdentifier</key><string>io.github.nytsai1029.ohmymidi</string>
  <key>CFBundleExecutable</key><string>OhMyMidi</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION:-1.0}</string>
  <key>CFBundleVersion</key><string>$(git rev-list --count HEAD 2>/dev/null || echo 1)</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticTermination</key><false/>
  <key>CFBundleDocumentTypes</key><array>
    <dict><key>CFBundleTypeName</key><string>MIDI File</string><key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key><array><string>public.midi-audio</string></array></dict>
    <dict><key>CFBundleTypeName</key><string>Oh My Midi Look</string><key>CFBundleTypeRole</key><string>Editor</string>
      <key>LSHandlerRank</key><string>Owner</string>
      <key>LSItemContentTypes</key><array><string>io.github.nytsai1029.ohmymidi.look</string></array></dict>
  </array>
  <key>UTExportedTypeDeclarations</key><array>
    <dict><key>UTTypeIdentifier</key><string>io.github.nytsai1029.ohmymidi.look</string>
      <key>UTTypeDescription</key><string>Oh My Midi Look</string>
      <key>UTTypeConformsTo</key><array><string>public.json</string></array>
      <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>ommlook</string></array></dict></dict>
  </array>
</dict></plist>
PLIST
codesign --force --sign - "$APP" 2>/dev/null
echo "Built $APP"
if [[ "${1:-}" == install ]]; then ditto "$APP" "/Applications/Oh My Midi.app"; echo "Installed to /Applications"; fi
