#!/bin/zsh
# Builds Exposure.app into build/. Usage: scripts/bundle.sh [--debug] [--install] [--run]
# Signing: set EXPOSURE_SIGN_IDENTITY to a certificate name to keep the Screen Recording
# permission across rebuilds. Without it the app is signed ad hoc and macOS asks again after each build.
set -euo pipefail
cd "$(dirname "$0")/.."

config=release
install=0
run=0
for arg in "$@"; do
  case $arg in
    --debug) config=debug ;;
    --install) install=1 ;;
    --run) run=1 ;;
    *) echo "unknown option $arg"; exit 1 ;;
  esac
done

swift build -c $config --product Exposure
bin=$(swift build -c $config --show-bin-path)/Exposure

app=build/Exposure.app
rm -rf $app
mkdir -p $app/Contents/MacOS $app/Contents/Resources
cp $bin $app/Contents/MacOS/Exposure
cp Resources/Info.plist $app/Contents/Info.plist
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns $app/Contents/Resources/

identity=${EXPOSURE_SIGN_IDENTITY:--}
codesign --force --options runtime --entitlements Resources/Exposure.entitlements --sign "$identity" $app
echo "Built $app"

if (( install )); then
  pkill -x Exposure 2>/dev/null || true
  rm -rf /Applications/Exposure.app
  cp -R $app /Applications/
  app=/Applications/Exposure.app
  echo "Installed to /Applications"
fi
(( run )) && open $app
exit 0
