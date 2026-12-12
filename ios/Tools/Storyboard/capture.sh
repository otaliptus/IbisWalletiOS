#!/usr/bin/env bash
# Build the isolated frame renderer. No credentials or running wallet are needed.
set -euo pipefail
cd "$(dirname "$0")/../.."
device="${1:?Pass the UUID of an iPhone Simulator. The reference captures use iPhone SE (3rd generation).}"
if ! [[ "$device" =~ ^[0-9a-fA-F-]{36}$ ]]; then
    echo "Expected a simulator UUID." >&2
    exit 2
fi
project=.build/IbisStoryboard.xcodeproj
identifier=github.aeonbtc.ibiswallet.storyboard
build=.build/StoryboardBuild
mkdir -p .build
xcodegen generate --spec Tools/Storyboard/project.yml --project-root .build --project .build
pins=project.xcworkspace/xcshareddata/swiftpm
mkdir -p "$project/$pins"
cp "IbisWallet.xcodeproj/$pins/Package.resolved" "$project/$pins/"
xcodebuild -project "$project" -scheme IbisStoryboard -configuration Debug \
    -derivedDataPath "$build" -disableAutomaticPackageResolution \
    -destination "platform=iOS Simulator,id=$device" build
xcrun simctl bootstatus "$device" -b
xcrun simctl install "$device" "$build/Build/Products/Debug-iphonesimulator/IbisStoryboard.app"
frames="$(xcrun simctl get_app_container "$device" "$identifier" data)/Documents/frames"
output="$(mktemp -d .build/ibis-frames.XXXXXX)"
touch "$output/start"
xcrun simctl launch --terminate-running-process "$device" "$identifier"
for ((attempt=1; attempt<=180; attempt++)); do
    if [[ "$frames/status" -nt "$output/start" ]]; then
        if [[ "$(cat "$frames/status")" != "complete" ]]; then
            cat "$frames/status" >&2
            exit 1
        fi
        find "$frames" -name '*.png' -newer "$output/start" -exec cp {} "$output/" \;
        echo "Rendered frames in $output"
        exit 0
    fi
    sleep 1
done
echo "The storyboard renderer did not finish in three minutes." >&2
exit 1
