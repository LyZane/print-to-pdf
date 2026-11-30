#!/bin/sh
set -eu

PROJECT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
SDK_PATH=$(xcrun --show-sdk-path)
BUILD_DIR="$PROJECT_DIR/build"
DIST_DIR="$PROJECT_DIR/dist"
APP_DIR="$DIST_DIR/Print To PDF.app"
EXECUTABLE_NAME="Print To PDF"
PYTHON="$PROJECT_DIR/.venv/bin/python"

if [ ! -x "$PYTHON" ]; then
    printf 'Project virtual environment is missing. Run:\n  python3 -m venv .venv\n  .venv/bin/python -m pip install -r requirements-dev.txt\n' >&2
    exit 1
fi
if ! "$PYTHON" -c 'import PIL, pypdf, reportlab' >/dev/null 2>&1; then
    printf 'Project test dependencies are missing. Run:\n  .venv/bin/python -m pip install -r requirements-dev.txt\n' >&2
    exit 1
fi

rm -rf "$BUILD_DIR" "$APP_DIR"
mkdir -p "$BUILD_DIR/arm64" "$BUILD_DIR/x86_64" "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

for arch in arm64 x86_64; do
    swiftc \
        -swift-version 5 \
        -parse-as-library \
        -O \
        -sdk "$SDK_PATH" \
        -target "$arch-apple-macosx13.0" \
        -o "$BUILD_DIR/$arch/$EXECUTABLE_NAME" \
        "$PROJECT_DIR"/Sources/*.swift
done

lipo -create \
    "$BUILD_DIR/arm64/$EXECUTABLE_NAME" \
    "$BUILD_DIR/x86_64/$EXECUTABLE_NAME" \
    -output "$APP_DIR/Contents/MacOS/$EXECUTABLE_NAME"
chmod 0755 "$APP_DIR/Contents/MacOS/$EXECUTABLE_NAME"

cp "$PROJECT_DIR/Info.plist" "$APP_DIR/Contents/Info.plist"
cp "$PROJECT_DIR/Resources/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
cp "$PROJECT_DIR/Resources/printtopdf" "$APP_DIR/Contents/Resources/printtopdf"
cp "$PROJECT_DIR/Resources/printtopdf.ppd" "$APP_DIR/Contents/Resources/printtopdf.ppd"
cp "$PROJECT_DIR/Resources/install.sh" "$APP_DIR/Contents/Resources/install.sh"
cp "$PROJECT_DIR/Resources/uninstall.sh" "$APP_DIR/Contents/Resources/uninstall.sh"
"$PYTHON" "$PROJECT_DIR/Resources/compile_localizations.py" \
    "$PROJECT_DIR/Resources/Localizations.json" "$APP_DIR/Contents/Resources"
chmod 0755 "$APP_DIR/Contents/Resources/printtopdf" "$APP_DIR/Contents/Resources/install.sh" "$APP_DIR/Contents/Resources/uninstall.sh"
chmod 0644 "$APP_DIR/Contents/Resources/printtopdf.ppd"

codesign --force --deep --sign - "$APP_DIR" >/dev/null
codesign --verify --deep --strict "$APP_DIR"
plutil -lint "$APP_DIR/Contents/Info.plist"
lipo -info "$APP_DIR/Contents/MacOS/$EXECUTABLE_NAME"
"$APP_DIR/Contents/MacOS/$EXECUTABLE_NAME" --self-test
"$PYTHON" "$PROJECT_DIR/Tests/test_backend.py"

printf 'Built and tested: %s\n' "$APP_DIR"
