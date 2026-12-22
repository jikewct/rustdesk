#!/bin/bash
# Run with the macOS Flutter build environment and a local code signing identity.
set -euo pipefail
cd "$(dirname "$0")/.."

name=RustDesk-Iroh
bundle_id=com.carriez.rustdesk.iroh
identity=${IROH_SIGN_IDENTITY:-RustDesk-Iroh Local Development}
out=target/iroh-local
app="$out/$name.app"
if [[ -e "$app" ]]; then
    echo "Move the previous $app before rebuilding." >&2
    exit 1
fi
mkdir -p "$out"
if [[ ! -f "$out/Cargo.lock" ]]; then
    cp Cargo.lock "$out/Cargo.lock"
fi
cargo --config .cargo/iroh-local.toml build --locked --release --lib --bin service \
    --features hwcodec,flutter,unix-file-copy-paste,screencapturekit,iroh
cp target/release/liblibrustdesk.dylib target/release/librustdesk.dylib
(cd flutter && FLUTTER_XCODE_ARCHS="$(uname -m)" FLUTTER_XCODE_ONLY_ACTIVE_ARCH=YES \
    flutter build macos --release --no-pub)

# Keep Xcode's Swift module name and the standard RustDesk build unchanged.
ditto flutter/build/macos/Build/Products/Release/RustDesk.app "$app"
plist="$app/Contents/Info.plist"
mv "$app/Contents/MacOS/RustDesk" "$app/Contents/MacOS/$name"
cp target/release/service "$app/Contents/MacOS/service"
plutil -replace CFBundleExecutable -string "$name" "$plist"
plutil -replace CFBundleName -string "$name" "$plist"
plutil -replace CFBundleDisplayName -string "$name" "$plist"
plutil -replace CFBundleIdentifier -string "$bundle_id" "$plist"
plutil -replace CFBundleURLTypes.0.CFBundleURLName -string "$bundle_id" "$plist"
plutil -replace CFBundleURLTypes.0.CFBundleURLSchemes.0 -string rustdesk-iroh "$plist"
codesign --force --sign "$identity" --timestamp=none "$app/Contents/MacOS/service"
codesign --force --sign "$identity" --timestamp=none --generate-entitlement-der \
    --entitlements flutter/macos/Runner/Release.entitlements "$app"
codesign --verify --deep --strict "$app"
echo "Built $app"
