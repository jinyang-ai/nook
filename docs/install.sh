#!/bin/bash
# Installs Nook (https://github.com/jinyang-ai/nook), a free open-source Mac trackpad app.
# It downloads the latest release, puts Nook.app in Applications and opens it.
# Run it again any time to reinstall or update.
#
#   curl -fsSL https://trynook.abhishekj.xyz/install.sh | bash
#
# Set NOOK_DIR to install somewhere other than /Applications.
set -euo pipefail

URL="https://github.com/jinyang-ai/nook/releases/latest/download/Nook.zip"
TMP=""
cleanup() { [ -z "$TMP" ] || rm -rf "$TMP"; }
trap cleanup EXIT
fail() { echo "Nook: $1" >&2; exit 1; }

main() {
  [ "$(uname -s)" = "Darwin" ] || fail "this is a Mac app."
  local macos; macos=$(sw_vers -productVersion)
  [ "${macos%%.*}" -ge 14 ] || fail "needs macOS 14 or later (this Mac has $macos)."

  # Where it goes: /Applications, or your own Applications folder if you can't write there
  # or already keep Nook there.
  local dir="${NOOK_DIR:-/Applications}"
  if [ -z "${NOOK_DIR:-}" ]; then
    if [ ! -w "$dir" ] || { [ -d "$HOME/Applications/Nook.app" ] && [ ! -d "$dir/Nook.app" ]; }; then
      dir="$HOME/Applications"
    fi
  fi
  mkdir -p "$dir"

  echo "Downloading Nook..."
  TMP=$(mktemp -d)
  curl -fsSL -o "$TMP/Nook.zip" "$URL" || fail "the download failed. Check your connection and try again."
  ditto -x -k "$TMP/Nook.zip" "$TMP"   # not unzip: it breaks the app's signature
  [ -d "$TMP/Nook.app" ] || fail "the download had no Nook.app in it."
  codesign --verify --strict "$TMP/Nook.app" 2>/dev/null || fail "the download looks damaged. Try again."

  if pgrep -x Nook >/dev/null 2>&1; then
    pkill -x Nook || true
    sleep 1
  fi
  rm -rf "$dir/Nook.app"
  ditto "$TMP/Nook.app" "$dir/Nook.app"
  # Nook isn't notarized by Apple, so make sure macOS doesn't hold it at the door.
  xattr -dr com.apple.quarantine "$dir/Nook.app" 2>/dev/null || true

  local version; version=$(defaults read "$dir/Nook.app/Contents/Info" CFBundleShortVersionString)
  open "$dir/Nook.app"
  echo "Nook $version is in $dir and open."
  echo "Its panel drops down from the menu bar: click ALLOW there to finish."
}

main "$@"
