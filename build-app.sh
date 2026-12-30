#!/bin/zsh
# Builds one of the two versions of BrickSpot. Both bring along everything they need, so they run on any Mac with an Apple chip and macOS 26 or later.
#
#   ./build-app.sh            the Debug version, BrickSpot.app in this folder: with everything that helps to make the search better
#   ./build-app.sh release    the Release, Releases/<version>/BrickSpot.app: to use and to pass on. It only saves where the last manual is and
#                             which page was open. The code that collects, uploads or serves anything is not even in it.
set -e
cd "${0:A:h}"
case "$1" in
  "") kind=Debug;;
  release) kind=Release;;
  *) echo "\"./build-app.sh\" builds the Debug version, \"./build-app.sh release\" the Release." >&2; exit 1;;
esac
# The parts library is too large for the repository.
for file in Library/LDraw/complete.zip Library/Rebrickable/elements.csv.gz; do
  [[ -f "$file" ]] || { echo "$file is missing. The README says under \"Sources and licences\" where to get it." >&2; exit 1; }
done
build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT
# Every build gets a number of its own, which "About BrickSpot" shows: how many commits there are, with ".1" if something has changed since.
number=$(git rev-list --count HEAD 2>/dev/null || echo 1)
[[ -z "$(git status --porcelain -- App Packages Config BrickSpot.xcodeproj 2>/dev/null)" ]] || number="$number.1"
# Only what is said here also counts for the packages. The Debug version has to be as fast as the Release, or the search would take many times as long.
if [[ $kind == Debug ]]; then
  extra=(SWIFT_OPTIMIZATION_LEVEL=-O SWIFT_COMPILATION_MODE=wholemodule ENABLE_TESTABILITY=NO ENABLE_DEBUG_DYLIB=NO)
else
  extra=(SWIFT_ACTIVE_COMPILATION_CONDITIONS=RELEASE)
fi
xcodebuild -project BrickSpot.xcodeproj -scheme BrickSpot -configuration $kind -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$build" -quiet ONLY_ACTIVE_ARCH=YES CURRENT_PROJECT_VERSION="$number" $extra build
app="$build/Build/Products/$kind/BrickSpot.app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
place=BrickSpot.app
[[ $kind == Debug ]] || place="Releases/$version/BrickSpot.app"
# On this disk, the library in the app and the one in this folder share their space.
cp -cf Library/LDraw/complete.zip "$app/Contents/Resources/Library/LDraw/complete.zip"

# Always signed with the same certificate, the app keeps its permissions in macOS. Without the file it works too, but macOS asks again.
keys="$PWD/Config/signing.keychain-db"
if [[ -f "$keys" ]]; then
  security unlock-keychain -p "" "$keys"
  codesign --force --deep --sign "BrickSpot on this Mac" --keychain "$keys" "$app"
fi

rm -rf "$place"
mkdir -p "${place:h}"
mv "$app" "$place"
echo "$place is ready: version $version, build $number, $kind."
