#!/bin/zsh
# Builds eqo.app into ./build.
#   ./build.sh            build only
#   ./build.sh --install  also copy to /Applications and launch it
#
# Signing: ad-hoc by default. macOS ties the audio-capture permission to the signature,
# so an ad-hoc build asks for permission again after every rebuild. To avoid that, sign
# with a stable identity:  SIGN_IDENTITY="Apple Development: …" ./build.sh
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release --product eqo

APP=build/eqo.app
rm -rf "$APP" build/Equaliser.app
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/eqo" "$APP/Contents/MacOS/eqo"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/autoeq.json Resources/AutoEQ-LICENSE.txt "$APP/Contents/Resources/"
codesign --force --sign "${SIGN_IDENTITY:--}" "$APP"

echo "Built $PWD/$APP"

if [[ "${1:-}" == "--install" ]]; then
  pkill -x eqo 2>/dev/null || true
  pkill -x Equaliser 2>/dev/null || true   # the app's old name
  rm -rf /Applications/eqo.app /Applications/Equaliser.app
  cp -R "$APP" /Applications/
  open /Applications/eqo.app
  echo "Installed and launched /Applications/eqo.app"
fi
