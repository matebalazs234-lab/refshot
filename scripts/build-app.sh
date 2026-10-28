#!/bin/bash
# Builds dist/Refshot.app (release). Pass --open to launch it afterwards.
#
# Signing: if a code-signing certificate called "Refshot Dev" exists in your keychain, it is used,
# and macOS keeps Screen Recording / Accessibility across rebuilds. Otherwise the app is signed
# ad hoc and those permissions have to be switched off and on again after each build.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release

APP="dist/Refshot.app"
pkill -x Refshot 2>/dev/null || true
rm -rf "$APP" .build/AppIcon.iconset
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Refshot "$APP/Contents/MacOS/Refshot"
cp Resources/Info.plist "$APP/Contents/Info.plist"

.build/release/Refshot --render-icon .build/AppIcon.iconset
iconutil -c icns .build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"

IDENTITY="-"
if security find-identity -p codesigning 2>/dev/null | grep -q '"Refshot Dev"'; then IDENTITY="Refshot Dev"; fi
codesign --force --sign "$IDENTITY" --identifier hu.matebalazs.refshot "$APP"
echo "Built $APP (signed with: $([[ "$IDENTITY" == "-" ]] && echo "ad hoc" || echo "$IDENTITY"))"

if [[ "${1:-}" == "--open" ]]; then open "$APP"; fi
