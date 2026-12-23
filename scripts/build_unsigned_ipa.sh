#!/usr/bin/env bash
set -euo pipefail

# Build Fosta AI for iOS (generic/platform=iOS) without requiring paid Apple signing certs
# and package a clean unsigned IPA ready for sideloading (AltStore / SideStore / TrollStore) or re-signing.

VERSION="${1:-1.0.0}"
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
DERIVED_DIR="$BUILD_DIR/DerivedData"
PAYLOAD_DIR="$BUILD_DIR/Payload"
IPA_PATH="$BUILD_DIR/FostaAI-v${VERSION}-unsigned.ipa"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "ERROR: iOS IPA compilation requires macOS with Xcode & iOS SDK."
  echo "Run this script on macOS or trigger .github/workflows/ios-build.yml."
  exit 1
fi

rm -rf "$BUILD_DIR"
mkdir -p "$PAYLOAD_DIR"

if [[ "${RUN_XCODEGEN:-0}" == "1" ]] && command -v xcodegen >/dev/null 2>&1; then
  echo "==> Generating fresh FostaAI.xcodeproj with XcodeGen..."
  (cd "$ROOT_DIR" && xcodegen generate)
fi

echo "==> Running FostaCore unit tests..."
(cd "$ROOT_DIR/Packages/FostaCore" && swift test)

echo "==> Resolving Swift Package dependencies..."
xcodebuild \
  -project "$ROOT_DIR/FostaAI.xcodeproj" \
  -scheme FostaAI \
  -resolvePackageDependencies

echo "==> Building FostaAI.app v${VERSION} (Release, unsigned)..."
xcodebuild \
  -project "$ROOT_DIR/FostaAI.xcodeproj" \
  -scheme FostaAI \
  -configuration Release \
  -destination "generic/platform=iOS" \
  -derivedDataPath "$DERIVED_DIR" \
  MARKETING_VERSION="$VERSION" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  AD_HOC_CODE_SIGNING_ALLOWED=NO \
  clean build

APP_PATH="$DERIVED_DIR/Build/Products/Release-iphoneos/FostaAI.app"
if [[ ! -d "$APP_PATH" ]]; then
  echo "ERROR: Expected built app not found at $APP_PATH"
  exit 1
fi

cp -R "$APP_PATH" "$PAYLOAD_DIR/FostaAI.app"
(cd "$BUILD_DIR" && zip -qry "$IPA_PATH" Payload)

echo "==> Unsigned IPA successfully created at: $IPA_PATH"
ls -lh "$IPA_PATH"
