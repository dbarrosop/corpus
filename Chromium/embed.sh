#!/bin/bash
# Xcode signs the enclosing app after this phase. Sign nested code inside out
# with the same resolved identity (ad hoc for local builds and hosted tests).
set -euo pipefail
cd "$SRCROOT"
frameworks="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH"
resources="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
identity=${EXPANDED_CODE_SIGN_IDENTITY:--}
dist=.build/cef/dist
mkdir -p "$frameworks" "$resources"
cp "$dist/LICENSE.txt" "$resources/CEF-LICENSE.txt"
cp "$dist/CREDITS.html" "$resources/"
rm -rf "$resources/ProtonPass"
if [[ $PROTON_PASS != 0 ]]; then
    python3 Chromium/prepare_pass.py "$resources/ProtonPass"
fi

# The minimal distribution ships a flat framework. macOS signing requires
# a versioned layout; replace just our own bundles on incremental builds.
framework='Chromium Embedded Framework'
bundle="$frameworks/$framework.framework"
rm -rf "$bundle"
ditto "$dist/Release/$framework.framework" "$bundle/Versions/A"
ln -s A "$bundle/Versions/Current"
for item in "$framework" Libraries Resources; do ln -s "Versions/Current/$item" "$bundle/$item"; done
for lib in "$bundle"/Libraries/*.dylib; do codesign -fs "$identity" "$lib"; done
codesign -fs "$identity" "$bundle"

for role in '' Alerts GPU Plugin Renderer; do
    name="$PRODUCT_NAME Helper${role:+ ($role)}"
    helper="$frameworks/$name.app"
    rm -rf "$helper"
    mkdir -p "$helper/Contents"/{MacOS,Resources}
    cp .build/cef/helper "$helper/Contents/MacOS/$name"
    suffix=$(echo "$role" | tr '[:upper:]' '[:lower:]')
    plist="$helper/Contents/Info.plist"
    plutil -create xml1 "$plist"
    plutil -insert CFBundleIdentifier -string "$PRODUCT_BUNDLE_IDENTIFIER.helper${suffix:+.$suffix}" "$plist"
    plutil -insert CFBundleName -string "$name" "$plist"
    plutil -insert CFBundleExecutable -string "$name" "$plist"
    plutil -insert CFBundlePackageType -string APPL "$plist"
    plutil -insert CFBundleVersion -string "$CURRENT_PROJECT_VERSION" "$plist"
    plutil -insert CFBundleShortVersionString -string "$MARKETING_VERSION" "$plist"
    plutil -insert NSHighResolutionCapable -bool YES "$plist"
    plutil -insert LSUIElement -bool YES "$plist"
    codesign -fs "$identity" "$helper"
done
