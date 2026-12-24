#!/bin/bash
set -euo pipefail

# Convert CPython .so extension modules inside SmartTubeIOS_SmartTubeIOS.bundle
# into proper Apple .framework bundles under Frameworks/ with .fwork / .origin
# pointers, matching Python-Apple-support (PEP 730) and App Store Connect rules.
# Also strips unused platform slices so simulator binaries are never shipped.

APP_DIR="${CODESIGNING_FOLDER_PATH:-}"
if [ -z "$APP_DIR" ] || [ ! -d "$APP_DIR" ]; then
    exit 0
fi

# Locate SmartTubeIOS_SmartTubeIOS.bundle (iOS/tvOS root vs macOS Contents/Resources)
if [ -d "$APP_DIR/SmartTubeIOS_SmartTubeIOS.bundle" ]; then
    BUNDLE_DIR="$APP_DIR/SmartTubeIOS_SmartTubeIOS.bundle"
elif [ -d "$APP_DIR/Contents/Resources/SmartTubeIOS_SmartTubeIOS.bundle" ]; then
    BUNDLE_DIR="$APP_DIR/Contents/Resources/SmartTubeIOS_SmartTubeIOS.bundle"
else
    exit 0
fi

DYNLOAD_ROOT="$BUNDLE_DIR/python-dynload"
if [ ! -d "$DYNLOAD_ROOT" ]; then
    exit 0
fi

PLATFORM="${EFFECTIVE_PLATFORM_NAME:-}"
case "$PLATFORM" in
    -iphoneos)
        ACTIVE_SLICE="iphoneos"
        SUPPORTED_PLATFORM="iPhoneOS"
        rm -rf "$DYNLOAD_ROOT/iphonesimulator"
        ;;
    -iphonesimulator)
        ACTIVE_SLICE="iphonesimulator"
        SUPPORTED_PLATFORM="iPhoneSimulator"
        rm -rf "$DYNLOAD_ROOT/iphoneos"
        ;;
    *)
        # tvOS / macOS do not use embedded iOS Python
        rm -rf "$DYNLOAD_ROOT"
        exit 0
        ;;
esac

SLICE_DIR="$DYNLOAD_ROOT/$ACTIVE_SLICE"
if [ ! -d "$SLICE_DIR" ]; then
    exit 0
fi

INFO_TEMPLATE="${SRCROOT}/../SmartTubeIOS/Frameworks/Python.xcframework/build/iOS-dylib-Info-template.plist"

shopt -s nullglob
SO_FILES=("$SLICE_DIR"/*.so)
if [ ${#SO_FILES[@]} -eq 0 ]; then
    exit 0
fi

for FULL_EXT in "${SO_FILES[@]}"; do
    EXT="$(basename "$FULL_EXT")"
    MODULE_NAME="${EXT%%.*}"
    FRAMEWORK_BUNDLE_ID="$(echo "${PRODUCT_BUNDLE_IDENTIFIER}.python.${MODULE_NAME}" | tr "_" "-")"
    FRAMEWORK_FOLDER="Frameworks/${MODULE_NAME}.framework"
    FRAMEWORK_DIR="$APP_DIR/$FRAMEWORK_FOLDER"

    mkdir -p "$FRAMEWORK_DIR"
    if [ -f "$INFO_TEMPLATE" ]; then
        cp "$INFO_TEMPLATE" "$FRAMEWORK_DIR/Info.plist"
        /usr/bin/plutil -replace CFBundleExecutable -string "$MODULE_NAME" "$FRAMEWORK_DIR/Info.plist"
        /usr/bin/plutil -replace CFBundleIdentifier -string "$FRAMEWORK_BUNDLE_ID" "$FRAMEWORK_DIR/Info.plist"
        /usr/bin/plutil -replace CFBundleName -string "$MODULE_NAME" "$FRAMEWORK_DIR/Info.plist"
    else
        cat > "$FRAMEWORK_DIR/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>en</string>
	<key>CFBundleExecutable</key>
	<string>${MODULE_NAME}</string>
	<key>CFBundleIdentifier</key>
	<string>${FRAMEWORK_BUNDLE_ID}</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>${MODULE_NAME}</string>
	<key>CFBundlePackageType</key>
	<string>FMWK</string>
	<key>CFBundleShortVersionString</key>
	<string>1.0</string>
	<key>CFBundleSupportedPlatforms</key>
	<array>
		<string>${SUPPORTED_PLATFORM}</string>
	</array>
	<key>CFBundleVersion</key>
	<string>1</string>
	<key>MinimumOSVersion</key>
	<string>13.0</string>
</dict>
</plist>
EOF
    fi

    mv "$FULL_EXT" "$FRAMEWORK_DIR/$MODULE_NAME"

    RELATIVE_EXT="${FULL_EXT#"$APP_DIR"/}"
    echo "$FRAMEWORK_FOLDER/$MODULE_NAME" > "${FULL_EXT%.so}.fwork"
    echo "${RELATIVE_EXT%.so}.fwork" > "$FRAMEWORK_DIR/${MODULE_NAME}.origin"

    if [ "${CODE_SIGNING_ALLOWED:-YES}" = "YES" ] && [ -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ] && [ "${EXPANDED_CODE_SIGN_IDENTITY}" != "-" ]; then
        /usr/bin/codesign --force --sign "$EXPANDED_CODE_SIGN_IDENTITY" ${OTHER_CODE_SIGN_FLAGS:-} -o runtime --timestamp=none --preserve-metadata=identifier,entitlements,flags --generate-entitlement-der "$FRAMEWORK_DIR"
    fi
done
