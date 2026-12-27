#!/bin/zsh
# Builds dist/TomeDrop.app and dist/TomeDrop.dmg. Add --install to also copy the app to ~/Applications (quit TomeDrop first).
# To sign for public release: SIGN_ID="Developer ID Application: …" ./build.sh, then notarize the DMG.
set -e
cd "${0:A:h}"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
A="$T/dmg/TomeDrop.app"; OUT="${PWD:h}/dist"; SRC=(Zip.swift Epub.swift Position.swift Progress.swift Library.swift Server.swift main.swift)
mkdir -p "$A/Contents/MacOS" "$A/Contents/Resources" "$T/i.iconset" "$OUT"
for arch in arm64 x86_64; do swiftc -swift-version 5 -O -target $arch-apple-macos13.0 -o "$T/$arch" $SRC & P+=($!); done
swiftc -o "$T/icon" icon.swift && "$T/icon" "$T/i.iconset" && iconutil -c icns -o "$A/Contents/Resources/TomeDrop.icns" "$T/i.iconset"
for p in $P; do wait $p; done
lipo -create -output "$A/Contents/MacOS/TomeDrop" "$T/arm64" "$T/x86_64"
strip -x "$A/Contents/MacOS/TomeDrop"
cp ../gui.html "$A/Contents/Resources/"
cat > "$A/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>io.github.jmshai.TomeDrop</string>
<key>CFBundleName</key><string>TomeDrop</string>
<key>CFBundleExecutable</key><string>TomeDrop</string>
<key>CFBundleIconFile</key><string>TomeDrop</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.books</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSDownloadsFolderUsageDescription</key><string>TomeDrop watches this folder for new books.</string>
<key>NSDocumentsFolderUsageDescription</key><string>TomeDrop watches the folder you choose for new books.</string>
<key>NSDesktopFolderUsageDescription</key><string>TomeDrop watches the folder you choose for new books.</string>
<key>NSLocalNetworkUsageDescription</key><string>TomeDrop shares your books with your e-reader over your network.</string>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict></plist>
P
plutil -lint -s "$A/Contents/Info.plist"
if [[ -n "$SIGN_ID" ]]; then codesign --force --options runtime --timestamp --sign "$SIGN_ID" "$A"; else codesign --force --sign - "$A" 2>/dev/null; fi
codesign --verify --strict "$A"
ln -s /Applications "$T/dmg/Applications"
hdiutil create -quiet -ov -volname TomeDrop -srcfolder "$T/dmg" -format UDZO "$OUT/TomeDrop.dmg"
rm -rf "$OUT/TomeDrop.app"; ditto "$A" "$OUT/TomeDrop.app"
if [[ "$1" == --install ]]; then
  mkdir -p "$HOME/Applications"; rm -rf "$HOME/Applications/TomeDrop.app"; ditto "$A" "$HOME/Applications/TomeDrop.app"
fi
echo "Built $OUT/TomeDrop.dmg"
