#!/usr/bin/env bash
# Run from any directory on an Apple Silicon Mac with Xcode and Rust stable.
set -euo pipefail
cd "$(dirname "$0")/.."

python3 -B Tools/Localization.py --check
plutil -lint App/Info.plist App/IbisWallet.entitlements App/Resources/PrivacyInfo.xcprivacy \
    App/Resources/*.lproj/InfoPlist.strings Core/Resources/*.lproj/Localizable.strings
python3 -B - <<'PY'
import json
from pathlib import Path

swift = Path("Package.resolved")
xcode = Path("IbisWallet.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
if json.loads(swift.read_text())["pins"] != json.loads(xcode.read_text())["pins"]:
    raise SystemExit("Package.resolved differs between SwiftPM and Xcode. Reconcile the pins first.")
PY

export CARGO_TARGET_DIR="$PWD/.build/payjoin-rust"
cargo +stable test --locked --manifest-path PayjoinKit/Cargo.toml
cargo +stable build --locked --manifest-path PayjoinKit/Cargo.toml --example mailbox
test -x "$CARGO_TARGET_DIR/debug/examples/mailbox"
swift test --disable-automatic-resolution

if [[ -z "${IBIS_SIMULATOR:-}" ]]; then
    echo "Core tests passed. To include iOS tests and the device build, set IBIS_SIMULATOR to a simulator name or UUID."
    exit 0
fi

if [[ "$IBIS_SIMULATOR" =~ ^[0-9a-fA-F-]{36}$ ]]; then
    simulator="id=$IBIS_SIMULATOR"
else
    simulator="name=$IBIS_SIMULATOR"
fi
project=(-project IbisWallet.xcodeproj -scheme IbisWallet -derivedDataPath .build/Xcode -disableAutomaticPackageResolution)
xcodebuild "${project[@]}" -destination "platform=iOS Simulator,$simulator" \
    -configuration Debug -parallel-testing-enabled NO test
xcodebuild "${project[@]}" -destination 'generic/platform=iOS' \
    -configuration Release CODE_SIGNING_ALLOWED=NO build
plutil -lint .build/Xcode/Build/Products/Release-iphoneos/IbisWallet.app/PrivacyInfo.xcprivacy
