#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
app="$PWD/dist/Jev.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp .build/release/Jev "$app/Contents/MacOS/Jev"
cp Resources/Info.plist "$app/Contents/Info.plist"
codesign --force --sign - --identifier local.jev.voice "$app"
echo "Built $app"
