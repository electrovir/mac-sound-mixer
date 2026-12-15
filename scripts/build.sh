#!/bin/bash
# Builds and ad-hoc signs dist/Mac Sound Mixer.app. Set VERSION to stamp the app's version.
#
# An ad-hoc signature changes with every build, and macOS ties the System Audio Recording
# permission to it, so after a rebuild macOS may ask for that permission again. Until it is
# granted, taps record silence without reporting an error.
set -euo pipefail
cd "$(dirname "$0")/.."

configuration="${1:-release}"
# Universal, so the same download runs on Apple silicon and Intel Macs.
arches=(--arch arm64 --arch x86_64)
swift build -c "$configuration" "${arches[@]}"
binary="$(swift build -c "$configuration" "${arches[@]}" --show-bin-path)/MacSoundMixer"

app="dist/Mac Sound Mixer.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$binary" "$app/Contents/MacOS/MacSoundMixer"
cp Resources/Info.plist "$app/Contents/Info.plist"
if [[ -n "${VERSION:-}" ]]; then
    plutil -replace CFBundleShortVersionString -string "$VERSION" "$app/Contents/Info.plist"
fi

codesign --force --sign - "$app"
echo "Built $app"
