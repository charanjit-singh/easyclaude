#!/bin/zsh
# Build EasyClaude.app and install it to your Applications folder.
#   ./build.sh            build for this Mac and install
#   ./build.sh --release  build a universal, Developer ID signed zip in dist/
set -euo pipefail
cd "${0:A:h}"
VERSION=1.10.0
APP=dist/EasyClaude.app

rm -rf $APP
mkdir -p $APP/Contents/{MacOS,Resources}
if [[ ${1:-} == --release ]]; then
  # Built one at a time: a combined --arch build fails on SwiftTerm's build plugin.
  BINS=() KEEPERS=()
  for arch in arm64 x86_64; do
    swift build -c release --triple $arch-apple-macosx13.0
    BINS+=("$(swift build -c release --triple $arch-apple-macosx13.0 --show-bin-path)/EasyClaude")
    KEEPERS+=("${BINS[-1]:h}/keeper")
  done
  lipo -create $BINS -output $APP/Contents/MacOS/EasyClaude
  lipo -create $KEEPERS -output $APP/Contents/MacOS/keeper
else
  swift build -c release
  cp "$(swift build -c release --show-bin-path)"/{EasyClaude,keeper} $APP/Contents/MacOS/
fi
cp AppIcon.icns LICENSE THIRD_PARTY_LICENSES $APP/Contents/Resources/
cp -R extensions themes $APP/Contents/Resources/
cat > $APP/Contents/Info.plist <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.cjsingh.easyclaude</string>
<key>CFBundleName</key><string>EasyClaude</string>
<key>CFBundleExecutable</key><string>EasyClaude</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$VERSION</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P

if [[ ${1:-} == --release ]]; then
  codesign --force --options runtime --timestamp --sign "${SIGN_ID:-Developer ID Application}" $APP/Contents/MacOS/keeper $APP
  ZIP=dist/EasyClaude.zip   # no version, so the "latest" download link never changes
  rm -f $ZIP
  ditto -c -k --keepParent $APP $ZIP
  # One-time setup: xcrun notarytool store-credentials easyclaude
  if xcrun notarytool history --keychain-profile easyclaude >/dev/null 2>&1; then
    xcrun notarytool submit $ZIP --keychain-profile easyclaude --wait
    xcrun stapler staple $APP
    ditto -c -k --keepParent $APP $ZIP
  else
    echo "Not notarized: no 'easyclaude' notarytool profile in the keychain."
  fi
  echo "Built $ZIP"
  exit
fi

# Without a signing certificate, fall back to an ad-hoc signature.
ID=${SIGN_ID:-Apple Development}
security find-identity -v -p codesigning | grep -q "$ID" || ID=-
codesign --force --sign "$ID" $APP/Contents/MacOS/keeper $APP
DEST=/Applications
[[ -w $DEST ]] || { DEST=~/Applications; mkdir -p $DEST; } # not an administrator
# Replace rather than overwrite, so a running copy keeps its own files until reopened.
rm -rf $DEST/EasyClaude.app
ditto $APP $DEST/EasyClaude.app
echo "Installed $DEST/EasyClaude.app"
