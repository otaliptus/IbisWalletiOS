#!/bin/bash
# Build the small C surface of the Rust Payjoin adapter for Apple platforms.
# Requirements are documented in PayjoinKit/README.md.
set -euo pipefail

cd "$(dirname "$0")/.."
export IPHONEOS_DEPLOYMENT_TARGET=18.0
export MACOSX_DEPLOYMENT_TARGET=15.5
export CARGO_TARGET_DIR="$PWD/.build/payjoin-rust"
mkdir -p "$CARGO_TARGET_DIR" Vendor
stage="$(mktemp -d "$CARGO_TARGET_DIR/package.XXXXXXXX")"

cargo +stable test --locked --manifest-path PayjoinKit/Cargo.toml
cargo +stable build --release --locked --manifest-path PayjoinKit/Cargo.toml \
    --target aarch64-apple-darwin --target aarch64-apple-ios \
    --target aarch64-apple-ios-sim --target x86_64-apple-ios

# Export only the four adapter functions. Keep the Rust dependencies isolated
# from the separate Rust runtimes used by the Bitcoin and layer SDKs.
link_slice() {
    local sdk="$1" target="$2" rust="$3"
    local root
    root="$(xcrun --sdk "$sdk" --show-sdk-path)"
    xcrun --sdk "$sdk" clang -target "$target" -isysroot "$root" -dynamiclib \
        -install_name '@rpath/IbisPayjoin.framework/IbisPayjoin' \
        -Wl,-dead_strip -Wl,-exported_symbols_list,PayjoinKit/exports.txt \
        -Wl,-u,_ibis_pj_run -Wl,-u,_ibis_pj_bytes -Wl,-u,_ibis_pj_respond -Wl,-u,_ibis_pj_free \
        "$CARGO_TARGET_DIR/$rust/release/libibis_payjoin.a" -framework Security -framework CoreFoundation \
        -o "$stage/$rust"
    xcrun strip -x "$stage/$rust"
}

link_slice iphoneos arm64-apple-ios18.0 aarch64-apple-ios
link_slice iphonesimulator arm64-apple-ios18.0-simulator aarch64-apple-ios-sim
link_slice iphonesimulator x86_64-apple-ios18.0-simulator x86_64-apple-ios
link_slice macosx arm64-apple-macos15.5 aarch64-apple-darwin

make_framework() {
    local platform="$1" sdk="$2" minimum="$3"
    shift 3
    local output="$stage/$platform/IbisPayjoin.framework"
    mkdir -p "$output/Headers" "$output/Modules"
    cp PayjoinKit/include/IbisPayjoin.h "$output/Headers/"
    cp PayjoinKit/include/module.modulemap "$output/Modules/"
    xcrun lipo -create "$@" -output "$output/IbisPayjoin"
    cat > "$output/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>IbisPayjoin</string>
    <key>CFBundleIdentifier</key><string>github.aeonbtc.ibiswallet.payjoin</string>
    <key>CFBundleName</key><string>IbisPayjoin</string>
    <key>CFBundlePackageType</key><string>FMWK</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundleSupportedPlatforms</key><array><string>$sdk</string></array>
    <key>MinimumOSVersion</key><string>$minimum</string>
</dict>
</plist>
PLIST
    cat > "$output/PrivacyInfo.xcprivacy" <<PRIVACY
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>NSPrivacyTracking</key>
    <false/>
    <key>NSPrivacyTrackingDomains</key>
    <array/>
    <key>NSPrivacyCollectedDataTypes</key>
    <array/>
    <key>NSPrivacyAccessedAPITypes</key>
    <array>
        <dict>
            <key>NSPrivacyAccessedAPIType</key>
            <string>NSPrivacyAccessedAPICategoryFileTimestamp</string>
            <key>NSPrivacyAccessedAPITypeReasons</key>
            <array>
                <string>C617.1</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
PRIVACY
    codesign --force --sign - --timestamp=none "$output"
}

make_framework mac MacOSX 15.5 "$stage/aarch64-apple-darwin"
make_framework device iPhoneOS 18.0 "$stage/aarch64-apple-ios"
make_framework simulator iPhoneSimulator 18.0 "$stage/aarch64-apple-ios-sim" "$stage/x86_64-apple-ios"

xcodebuild -create-xcframework \
    -framework "$stage/mac/IbisPayjoin.framework" \
    -framework "$stage/device/IbisPayjoin.framework" \
    -framework "$stage/simulator/IbisPayjoin.framework" \
    -output "$stage/IbisPayjoin.xcframework"

if [[ -d Vendor/IbisPayjoin.xcframework ]]; then
    mv Vendor/IbisPayjoin.xcframework "$stage/previous.xcframework"
fi
mv "$stage/IbisPayjoin.xcframework" Vendor/
