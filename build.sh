#!/bin/zsh
# Builds Barback.
#   ./build.sh           build, install to ~/Applications and start it
#   ./build.sh release   build a signed, notarized Barback.zip for a GitHub release (maintainers)
# Needs Xcode's command line tools (swiftc). The app icon needs full Xcode 26+ (actool); without it the build skips the icon.
set -euo pipefail
cd "${0:A:h}"
MODE=${1:-install}

# Build outside iCloud-synced folders: iCloud adds file attributes that codesign rejects.
BUILD=~/Library/Caches/barback-build
APP=$BUILD/Barback.app
rm -rf "$BUILD" && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O Barback.swift -o "$APP/Contents/MacOS/Barback"
cp -X Info.plist "$APP/Contents/Info.plist"
if xcrun --find actool >/dev/null 2>&1; then
  xcrun actool AppIcon.icon --compile "$APP/Contents/Resources" --platform macosx --minimum-deployment-target 26.0 \
    --app-icon AppIcon --output-partial-info-plist "$BUILD/icon.plist" >/dev/null
fi

# Sign with the best certificate you have: a stable one keeps the one-time grants (file, Accessibility)
# valid across rebuilds. Without one it signs ad hoc, and macOS asks again after every rebuild.
ids=$(security find-identity -v -p codesigning)
if [[ -n ${BARBACK_SIGN_ID:-} ]]; then SIGN_ID=$BARBACK_SIGN_ID
elif [[ $ids == *"Developer ID Application"* ]]; then SIGN_ID="Developer ID Application"
elif [[ $ids == *"Apple Development"* ]]; then SIGN_ID="Apple Development"
else SIGN_ID="-"
fi

if [[ $MODE == release ]]; then
  : ${BARBACK_NOTARY_PROFILE:?set it to your notarytool keychain profile (xcrun notarytool store-credentials)}
  [[ $SIGN_ID == "Developer ID Application"* ]] || { echo "A release needs a Developer ID Application certificate." >&2; exit 1; }
  codesign --force --options runtime --timestamp --sign "$SIGN_ID" "$APP"
  ditto -c -k --keepParent "$APP" "$BUILD/upload.zip"
  xcrun notarytool submit "$BUILD/upload.zip" --keychain-profile "$BARBACK_NOTARY_PROFILE" --wait
  xcrun stapler staple "$APP"
  ditto -c -k --keepParent "$APP" "$BUILD/Barback.zip"
  spctl --assess --type execute -vv "$APP"
  echo "Release: $BUILD/Barback.zip (app: $APP)"
  exit 0
fi

codesign --force --options runtime --sign "$SIGN_ID" "$APP"
# Stop the running copy; on SIGTERM it switches its hidden icons back on first.
if pgrep -x Barback >/dev/null; then
  pkill -TERM -x Barback
  for _ in {1..20}; do pgrep -x Barback >/dev/null || break; /bin/sleep 0.2; done
fi
rm -rf ~/Applications/Barback.app
mkdir -p ~/Applications
ditto "$APP" ~/Applications/Barback.app
open ~/Applications/Barback.app
echo "Barback installed to ~/Applications and started."
