#!/bin/sh
# Xcode build phase: builds retouche-mcp in release and puts it in Retouche.app/Contents/MacOS,
# where the Claude Code plugin looks for it when RETOUCHE_MCP is not set.
set -eu

PACKAGE="$SRCROOT/../retouche-mcp"

# Xcode's environment (SDK, architectures, compiler flags) would leak into SwiftPM: start clean.
swiftpm() {
    env -i HOME="$HOME" PATH="/usr/bin:/bin:/usr/sbin:/sbin" DEVELOPER_DIR="$DEVELOPER_DIR" \
        /usr/bin/xcrun swift build -c release --package-path "$PACKAGE" "$@"
}

swiftpm --product retouche-mcp
BIN="$(swiftpm --show-bin-path)/retouche-mcp"
DEST="$TARGET_BUILD_DIR/$EXECUTABLE_FOLDER_PATH/retouche-mcp"

ditto "$BIN" "$DEST"
# Signed like the app, before Xcode signs the app around it. "-" signs ad hoc.
codesign --force --options runtime --timestamp=none --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$DEST"
