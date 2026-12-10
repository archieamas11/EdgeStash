#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
# shortcut: SwiftBuild in Swift 6.4 links with the deployment target as its SDK version; remove this override when corrected upstream.
EDGESTASH_MACOS_SDK="$(xcrun --show-sdk-path)"
swift build --build-system native --sdk "$EDGESTASH_MACOS_SDK" -c release --product EdgeStash
BIN_DIR="$(swift build --build-system native --sdk "$EDGESTASH_MACOS_SDK" -c release --show-bin-path)"
xcrun vtool -show-build "$BIN_DIR/EdgeStash" | awk -v expected="$(xcrun --show-sdk-version)" '
  $1 == "sdk" { found = 1; if ($2 != expected) exit 1 }
  END { if (!found) exit 1 }
' || { printf '%s\n' 'Build failed: linked SDK does not match the selected macOS SDK.' >&2; exit 1; }
ICON_BUILD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/edgestash-icon.XXXXXX")"
trap 'rm -rf "$ICON_BUILD_DIR"' EXIT HUP INT TERM
mkdir "$ICON_BUILD_DIR/AppIcon.iconset"
# Use the Composer export with the standard inset for a standalone macOS icon.
sips -z 824 824 Design/AppIcon.png --out "$ICON_BUILD_DIR/inset.png" >/dev/null
sips -p 1024 1024 "$ICON_BUILD_DIR/inset.png" --out "$ICON_BUILD_DIR/padded.png" >/dev/null
for size in 16 32 128 256 512; do
  retina=$((size * 2))
  sips -z "$size" "$size" "$ICON_BUILD_DIR/padded.png" --out "$ICON_BUILD_DIR/AppIcon.iconset/icon_${size}x${size}.png" >/dev/null
  sips -z "$retina" "$retina" "$ICON_BUILD_DIR/padded.png" --out "$ICON_BUILD_DIR/AppIcon.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICON_BUILD_DIR/AppIcon.iconset" -o "$ICON_BUILD_DIR/AppIcon.icns"

APP_DIR="${EDGESTASH_OUTPUT_APP:-$PWD/dist/EdgeStash.app}"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$ICON_BUILD_DIR/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
cp "$BIN_DIR/EdgeStash" "$APP_DIR/Contents/MacOS/EdgeStash.next"
chmod 755 "$APP_DIR/Contents/MacOS/EdgeStash.next"
mv -f "$APP_DIR/Contents/MacOS/EdgeStash.next" "$APP_DIR/Contents/MacOS/EdgeStash"

VERSION_FILE="$PWD/VERSION"
if [ -f "$VERSION_FILE" ]; then
  SHORT_VERSION="$(sed -n '1p' "$VERSION_FILE")"
  BUILD_VERSION="$(sed -n '2p' "$VERSION_FILE")"
else
  SHORT_VERSION="1.21"
  BUILD_VERSION="22"
fi
if [ "${EDGESTASH_SKIP_VERSION_BUMP:-0}" != "1" ]; then
  SHORT_PREFIX="${SHORT_VERSION%.*}"
  SHORT_LAST="${SHORT_VERSION##*.}"
  if [ "$SHORT_PREFIX" != "$SHORT_VERSION" ]; then
    SHORT_VERSION="${SHORT_PREFIX}.$((SHORT_LAST + 1))"
  else
    SHORT_VERSION="$((SHORT_VERSION + 1))"
  fi
  BUILD_VERSION="$((BUILD_VERSION + 1))"
  printf '%s\n%s\n' "$SHORT_VERSION" "$BUILD_VERSION" > "$VERSION_FILE.next"
  mv -f "$VERSION_FILE.next" "$VERSION_FILE"
fi

cat > "$APP_DIR/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>EdgeStash</string>
<key>CFBundleIdentifier</key><string>local.edgestash.app</string>
<key>CFBundleName</key><string>EdgeStash</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>AppIcon.icns</string>
<key>CFBundleShortVersionString</key><string>${SHORT_VERSION}</string>
<key>CFBundleVersion</key><string>${BUILD_VERSION}</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$APP_DIR"
codesign --verify --strict "$APP_DIR"
printf 'Built %s (Version %s, build %s)\n' "$APP_DIR" "$SHORT_VERSION" "$BUILD_VERSION"
