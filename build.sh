#!/bin/zsh
# ./build.sh          build into build/
# ./build.sh install  build, copy to ~/Applications and (re)launch
set -euo pipefail
cd "$(dirname "$0")"
APP=build/Nook.app
rm -rf build
mkdir -p "$APP/Contents/MacOS"
swiftc -O -swift-version 5 Sources/*.swift -o "$APP/Contents/MacOS/Nook" \
  -framework Cocoa -framework CoreAudio -framework AudioToolbox -framework ServiceManagement
cp Info.plist "$APP/Contents/Info.plist"
# App icon: drop a 1024×1024 PNG at assets/AppIcon.png and it becomes the Finder/Dock icon.
if [[ -f assets/AppIcon.png ]]; then
  ICONSET=build/AppIcon.iconset
  mkdir -p "$ICONSET" "$APP/Contents/Resources"
  for s in 16 32 128 256 512; do
    sips -z $s $s assets/AppIcon.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) assets/AppIcon.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
fi
# Sign with a local self-signed cert if present (see make-cert.sh), so Accessibility access survives rebuilds.
SIGN_ID=$(security find-identity -p codesigning | awk '/"Nook Local Signing"|"Trackpad Corners Local Signing"/ {print $2; exit}')
codesign --force --sign "${SIGN_ID:--}" "$APP"
echo "built $APP"
if [[ "${1:-}" == "install" ]]; then
  pkill -x Nook || true
  pkill -x TrackpadCorners || true          # the app's old name
  mkdir -p ~/Applications
  rm -rf ~/Applications/Nook.app ~/Applications/TrackpadCorners.app
  cp -R "$APP" ~/Applications/
  open ~/Applications/Nook.app
  echo "installed ~/Applications/Nook.app"
fi
