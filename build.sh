#!/bin/zsh
# ./build.sh          build into build/
# ./build.sh install  build, copy to ~/Applications and (re)launch
set -euo pipefail
cd "$(dirname "$0")"
APP=build/TrackpadCorners.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
swiftc -O -swift-version 5 Sources/*.swift -o "$APP/Contents/MacOS/TrackpadCorners" \
  -framework Cocoa -framework CoreAudio -framework AudioToolbox -framework ServiceManagement
cp Info.plist "$APP/Contents/Info.plist"
# Sign with the local self-signed cert if present, so Accessibility access survives rebuilds.
SIGN_ID=$(security find-identity -p codesigning | awk '/"Trackpad Corners Local Signing"/ {print $2; exit}')
codesign --force --sign "${SIGN_ID:--}" "$APP"
echo "built $APP"
if [[ "${1:-}" == "install" ]]; then
  pkill -x TrackpadCorners || true
  mkdir -p ~/Applications
  rm -rf ~/Applications/TrackpadCorners.app
  cp -R "$APP" ~/Applications/
  open ~/Applications/TrackpadCorners.app
  echo "installed ~/Applications/TrackpadCorners.app"
fi
