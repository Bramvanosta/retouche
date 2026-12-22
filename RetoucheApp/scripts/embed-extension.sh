#!/bin/sh
# Xcode build phase: puts the browser extension in the bundle being built, for the browsers named.
# The same scripts for all of them; each has its manifest.
#
#   chromium  Resources/BrowserExtension, the folder Chrome, Arc, Edge and Brave load
#   firefox   Resources/Retouche.xpi
#   safari    the resources themselves, of the RetoucheSafari extension
set -eu

SOURCE="$SRCROOT/../extension"
RESOURCES="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"

# copy <manifest> <folder>
copy() {
    mkdir -p "$2"
    cp "$SOURCE/background.js" "$SOURCE/page.js" "$SOURCE/popup.html" "$SOURCE/popup.js" "$2/"
    cp "$1" "$2/manifest.json"
}

for browser in "$@"; do
    case "$browser" in
    chromium)
        rm -rf "$RESOURCES/BrowserExtension"
        copy "$SOURCE/manifest.json" "$RESOURCES/BrowserExtension"
        ;;
    firefox)
        folder="$TARGET_TEMP_DIR/firefox"
        rm -rf "$folder" "$RESOURCES/Retouche.xpi"
        copy "$SOURCE/manifests/firefox.json" "$folder"
        (cd "$folder" && /usr/bin/zip -q -X -r "$RESOURCES/Retouche.xpi" .)
        ;;
    safari)
        copy "$SOURCE/manifests/safari.json" "$RESOURCES"
        cp "$SOURCE/wake.js" "$RESOURCES/"
        ;;
    *)
        echo "embed-extension: unknown browser $browser" >&2
        exit 1
        ;;
    esac
done
