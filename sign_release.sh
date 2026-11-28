#!/bin/sh
set -eu

# Usage:
# ./sign_release.sh "Developer ID Application: Your Name (TEAMID)" "notary-profile"
# Create the notary profile with xcrun notarytool store-credentials first.

if [ "$#" -ne 2 ]; then
    echo "Usage: $0 <Developer ID Application identity> <notarytool keychain profile>" >&2
    exit 2
fi

IDENTITY=$1
PROFILE=$2
PROJECT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
APP_DIR="$PROJECT_DIR/dist/Print To PDF.app"
ZIP_PATH="$PROJECT_DIR/dist/Print To PDF-macOS.zip"

codesign --force --deep --options runtime --timestamp \
    --entitlements "$PROJECT_DIR/entitlements.plist" \
    --sign "$IDENTITY" "$APP_DIR"
codesign --verify --deep --strict --verbose=2 "$APP_DIR"

cd "$PROJECT_DIR/dist"
ditto -c -k --keepParent "Print To PDF.app" "$ZIP_PATH"
xcrun notarytool submit "$ZIP_PATH" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$APP_DIR"
xcrun stapler validate "$APP_DIR"

rm -f "$ZIP_PATH"
ditto -c -k --keepParent "Print To PDF.app" "$ZIP_PATH"
printf 'Signed, notarized, and stapled package: %s\n' "$ZIP_PATH"
