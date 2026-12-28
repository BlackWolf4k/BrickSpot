#!/bin/zsh
# Builds BrickSpot and puts it into this folder, ready to be started with a double-click.
set -e
cd "${0:A:h}"
build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT
# Every build gets a number of its own, which "About BrickSpot" shows: how many commits there are, with ".1" if something has changed since.
number=$(git rev-list --count HEAD 2>/dev/null || echo 1)
[[ -z "$(git status --porcelain -- App Packages Config BrickSpot.xcodeproj 2>/dev/null)" ]] || number="$number.1"
xcodebuild -project BrickSpot.xcodeproj -scheme BrickSpot -configuration Release -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$build" -quiet ONLY_ACTIVE_ARCH=YES CURRENT_PROJECT_VERSION="$number" build
app="$build/Build/Products/Release/BrickSpot.app"

# Always signed with the same certificate, the app keeps its permissions in macOS. Without the file it works too, but macOS asks again.
keys="$PWD/Config/signing.keychain-db"
if [[ -f "$keys" ]]; then
  security unlock-keychain -p "" "$keys"
  codesign --force --deep --sign "BrickSpot on this Mac" --keychain "$keys" "$app"
fi

rm -rf BrickSpot.app
ditto "$app" BrickSpot.app
echo "BrickSpot.app is ready: version $(defaults read "$PWD/BrickSpot.app/Contents/Info.plist" CFBundleShortVersionString), build $number."
