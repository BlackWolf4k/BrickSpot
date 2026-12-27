#!/bin/zsh
# Builds BrickSpot and puts it into this folder, ready to be started with a double-click.
set -e
cd "${0:A:h}"
build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT
xcodebuild -project BrickSpot.xcodeproj -scheme BrickSpot -configuration Release -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$build" -quiet ONLY_ACTIVE_ARCH=YES build
app="$build/Build/Products/Release/BrickSpot.app"

# Always signed with the same certificate, the app keeps its permissions in macOS. Without the file it works too, but macOS asks again.
keys="$PWD/Config/signing.keychain-db"
if [[ -f "$keys" ]]; then
  security unlock-keychain -p "" "$keys"
  codesign --force --deep --sign "BrickSpot on this Mac" --keychain "$keys" "$app"
fi

rm -rf BrickSpot.app
ditto "$app" BrickSpot.app
echo "BrickSpot.app is ready."
