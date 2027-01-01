#!/bin/zsh
# Builds the Coffee edition (Apple silicon, macOS 14 or later) into build/.
# Usage: scripts/bundle-coffee.sh [--release-id] [--run]
# By default the app has its own ID, name and data folder, so it lives next to the real app and never
# touches its history. --release-id builds the one to ship, which shares both with the AppKit edition.
# Signing: EXPOSURE_SIGN_IDENTITY, as in bundle.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$HOME/.cargo/bin:$PATH"

ship=0
run=0
for arg in "$@"; do
  case $arg in
    --release-id) ship=1 ;;
    --run) run=1 ;;
    *) echo "unknown option $arg"; exit 1 ;;
  esac
done

# Panic messages would otherwise carry the builder's home folder into the app.
export RUSTFLAGS="--remap-path-prefix=$HOME=~"
(cd coffee && cargo build --release --locked)

name="Exposure Coffee Dev"
(( ship )) && name="Exposure"
dir=build/coffee
app="$dir/$name.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp coffee/target/release/exposure-coffee "$app/Contents/MacOS/Exposure"
cp Resources/AppIcon.icns "$app/Contents/Resources/"
plist="$app/Contents/Info.plist"
cp Resources/Info.plist "$plist"
if (( ! ship )); then
  buddy=/usr/libexec/PlistBuddy
  id=$($buddy -c "Print :CFBundleIdentifier" "$plist")
  $buddy -c "Set :CFBundleIdentifier $id.coffee-dev" "$plist"
  $buddy -c "Set :CFBundleName $name" "$plist"
  $buddy -c "Add :ExposureDataFolder string $name" "$plist"
  # The real app keeps exposure:// links and .sxcu files.
  $buddy -c "Delete :CFBundleURLTypes" "$plist" 2>/dev/null || true
  $buddy -c "Delete :CFBundleDocumentTypes" "$plist" 2>/dev/null || true
fi

# Coffee's licence asks for this line to stay in the app.
grep -aq "Made with Coffee" "$app/Contents/MacOS/Exposure" || { echo "the Coffee credit line is missing"; exit 1; }

codesign --force --options runtime --entitlements Resources/Exposure.entitlements --sign "${EXPOSURE_SIGN_IDENTITY:--}" "$app"
echo "Built $app"
(( run )) && open "$app"
exit 0
