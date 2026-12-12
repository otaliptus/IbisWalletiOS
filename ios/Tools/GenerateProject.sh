#!/usr/bin/env bash
# XcodeGen can replace the workspace directory and its Swift package lockfile.
set -euo pipefail
cd "$(dirname "$0")/.."
pins=IbisWallet.xcodeproj/project.xcworkspace/xcshareddata/swiftpm
mkdir -p .build
cp "$pins/Package.resolved" .build/AppPackage.resolved
restore_pins() {
    mkdir -p "$pins"
    cp .build/AppPackage.resolved "$pins/Package.resolved"
}
trap restore_pins EXIT
xcodegen generate
