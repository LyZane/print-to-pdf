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
PACKAGE_NAME="Print To PDF-macOS"
ZIP_PATH="$PROJECT_DIR/dist/$PACKAGE_NAME.zip"
STAGING_DIR=""

create_zip() {
    STAGING_DIR=$(mktemp -d "$PROJECT_DIR/dist/.print-to-pdf-release-XXXXXX")
    mkdir "$STAGING_DIR/$PACKAGE_NAME"
    ditto "$APP_DIR" "$STAGING_DIR/$PACKAGE_NAME/Print To PDF.app"
    rm -f "$ZIP_PATH"
    ditto -c -k --keepParent "$STAGING_DIR/$PACKAGE_NAME" "$ZIP_PATH"
    rm -rf "$STAGING_DIR"
    STAGING_DIR=""
}
trap 'if [ -n "$STAGING_DIR" ]; then rm -rf "$STAGING_DIR"; fi' EXIT HUP INT TERM

codesign --force --deep --options runtime --timestamp \
    --entitlements "$PROJECT_DIR/entitlements.plist" \
    --sign "$IDENTITY" "$APP_DIR"
codesign --verify --deep --strict --verbose=2 "$APP_DIR"

create_zip
xcrun notarytool submit "$ZIP_PATH" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$APP_DIR"
xcrun stapler validate "$APP_DIR"

create_zip
printf 'Signed, notarized, and stapled package: %s\n' "$ZIP_PATH"
