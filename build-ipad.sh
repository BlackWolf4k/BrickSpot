#!/bin/zsh
# Builds BrickSpot for the iPad and puts it into "Versions/iPad".
#
#   ./build-ipad.sh              the app without a signature, for whoever wants to sign it later
#   ./build-ipad.sh ABCDE12345   the app signed for TestFlight by the developer team with this number, whose account Xcode has to know
#
# An iPad only starts apps that Apple knows the signature of. With a paid developer account they come through TestFlight, without turning on the
# developer mode. Without such an account, use BrickSpot in the iPad's browser instead, see the README.
set -e
cd "${0:A:h}"
# The parts library is too large for the repository.
for file in Library/LDraw/complete.zip Library/Rebrickable/elements.csv.gz; do
  [[ -f "$file" ]] || { echo "$file is missing. The README says under \"Sources and licences\" where to get it." >&2; exit 1; }
done
team=$1
build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT
number=$(git rev-list --count HEAD 2>/dev/null || echo 1)
[[ -z "$(git status --porcelain -- App Packages Config BrickSpot.xcodeproj 2>/dev/null)" ]] || number="$number.1"
common=(-project BrickSpot.xcodeproj -scheme "BrickSpot iPad" -configuration Release -destination "generic/platform=iOS" -derivedDataPath "$build/work" -archivePath "$build/BrickSpot.xcarchive" -quiet CURRENT_PROJECT_VERSION="$number")

if [[ -z "$team" ]]; then
  xcodebuild archive $common CODE_SIGNING_ALLOWED=NO
  # What an .ipa file is: a folder of this name, zipped.
  mkdir "$build/Payload"
  ditto "$build/BrickSpot.xcarchive/Products/Applications/BrickSpot.app" "$build/Payload/BrickSpot.app"
  name="BrickSpot (not signed).ipa"
  (cd "$build" && zip -qry "$name" Payload)
else
  xcodebuild archive $common DEVELOPMENT_TEAM="$team" -allowProvisioningUpdates
  cat > "$build/options.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
	<key>method</key><string>app-store-connect</string>
	<key>destination</key><string>export</string>
	<key>signingStyle</key><string>automatic</string>
	<key>teamID</key><string>$team</string>
	<key>testFlightInternalTestingOnly</key><true/>
	<key>manageAppVersionAndBuildNumber</key><false/>
</dict></plist>
EOF
  xcodebuild -exportArchive -archivePath "$build/BrickSpot.xcarchive" -exportOptionsPlist "$build/options.plist" -exportPath "$build/export" -allowProvisioningUpdates -quiet
  name="BrickSpot.ipa"
  mv "$build"/export/*.ipa "$build/$name"
fi

mkdir -p Versions/iPad
mv -f "$build/$name" "Versions/iPad/$name"
echo "Versions/iPad/$name is ready: build $number, $(du -h "Versions/iPad/$name" | cut -f1 | tr -d ' ')."
[[ -z "$team" ]] || echo "Upload it to App Store Connect with Apple's app Transporter. After that, TestFlight on the iPad offers it."
