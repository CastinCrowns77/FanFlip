#!/bin/bash
# Builds build/FanFlip.app; with --install, moves it to /Applications instead.
# Signs with SIGN_ID, from the environment or an untracked .signing file. Without
# one it signs ad hoc, and macOS asks for the app's permissions after every rebuild.
set -euo pipefail
cd "$(dirname "$0")"
# UNIVERSAL=1 builds for Intel as well as Apple silicon.
FLAGS=(-c release)
if [ -n "${UNIVERSAL:-}" ]; then FLAGS+=(--arch arm64 --arch x86_64); fi
swift build "${FLAGS[@]}"
APP=build/FanFlip.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp AppIcon.icns "$APP/Contents/Resources/"
cp "$(swift build "${FLAGS[@]}" --show-bin-path)/FanFlip" "$APP/Contents/MacOS/FanFlip"
strip -S "$APP/Contents/MacOS/FanFlip"   # debug info would include local folder paths
cp Info.plist "$APP/Contents/Info.plist"
if [ -z "${SIGN_ID:-}" ] && [ -f .signing ]; then source ./.signing; fi
codesign --force --sign "${SIGN_ID:--}" "$APP"
if [ "${1:-}" = "--install" ]; then
  # Moved, not copied: two apps with one bundle ID confuse privacy permissions.
  rm -rf /Applications/FanFlip.app
  mv "$APP" /Applications/FanFlip.app
  APP=/Applications/FanFlip.app
fi
echo "Built $APP"
