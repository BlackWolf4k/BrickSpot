#!/bin/zsh
# Builds BrickSpot and puts it into this folder, ready to be started with a double-click. The app brings along everything it needs, so it also runs
# on any other Mac with an Apple chip and macOS 26 or later.
#
# With a number, as in "./build-app.sh 0.1", it builds a version to keep or to pass on, which gets a folder of its own in "Versions". That one has
# no storage: the code that sends reports and pictures to another computer is not even in it.
set -e
cd "${0:A:h}"
# The parts library is too large for the repository.
for file in Library/LDraw/complete.zip Library/Rebrickable/elements.csv.gz; do
  [[ -f "$file" ]] || { echo "$file is missing. The README says under \"Sources and licences\" where to get it." >&2; exit 1; }
done
build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT
# Every build gets a number of its own, which "About BrickSpot" shows: how many commits there are, with ".1" if something has changed since.
number=$(git rev-list --count HEAD 2>/dev/null || echo 1)
[[ -z "$(git status --porcelain -- App Packages Config BrickSpot.xcodeproj 2>/dev/null)" ]] || number="$number.1"
place=BrickSpot.app
extra=()
if [[ -n "$1" ]]; then
  place="Versions/$1/BrickSpot.app"
  extra=(MARKETING_VERSION="$1" SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) WITHOUT_STORAGE')
fi
xcodebuild -project BrickSpot.xcodeproj -scheme BrickSpot -configuration Release -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$build" -quiet ONLY_ACTIVE_ARCH=YES CURRENT_PROJECT_VERSION="$number" $extra build
app="$build/Build/Products/Release/BrickSpot.app"
# On this disk, the library in the app and the one in this folder share their space.
cp -cf Library/LDraw/complete.zip "$app/Contents/Resources/Library/LDraw/complete.zip"
# It has no reason to ask for the local network.
[[ -z "$1" ]] || plutil -remove NSLocalNetworkUsageDescription "$app/Contents/Info.plist"

# Always signed with the same certificate, the app keeps its permissions in macOS. Without the file it works too, but macOS asks again.
keys="$PWD/Config/signing.keychain-db"
if [[ -f "$keys" ]]; then
  security unlock-keychain -p "" "$keys"
  codesign --force --deep --sign "BrickSpot on this Mac" --keychain "$keys" "$app"
fi

rm -rf "$place"
mkdir -p "${place:h}"
mv "$app" "$place"
echo "$place is ready: version $(defaults read "$PWD/$place/Contents/Info.plist" CFBundleShortVersionString), build $number."
