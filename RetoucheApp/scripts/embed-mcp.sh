#!/bin/sh
# Xcode build phase: builds retouche-mcp in release and puts it in Retouche.app/Contents/MacOS,
# where the Claude Code plugin (plugin/bin/retouche-mcp) looks for it when RETOUCHE_MCP is not set.
set -eu

PACKAGE="$SRCROOT/../retouche-mcp"

# The app's architectures: both in a Release build (a universal app), the active one in Debug.
ARCH_ARGS=""
for arch in $ARCHS; do ARCH_ARGS="$ARCH_ARGS --arch $arch"; done
# scripts/build-app.sh (CI and releases): exactly the versions of retouche-mcp/Package.resolved.
LOCKED=""
if [ "${RETOUCHE_LOCKED_PACKAGES:-NO}" = YES ]; then LOCKED="--only-use-versions-from-resolved-file"; fi

# Xcode's environment (SDK, architectures, compiler flags) would leak into SwiftPM: start clean.
swiftpm() {
    # shellcheck disable=SC2086 # ARCH_ARGS and LOCKED are lists of words.
    env -i HOME="$HOME" PATH="/usr/bin:/bin:/usr/sbin:/sbin" DEVELOPER_DIR="$DEVELOPER_DIR" \
        /usr/bin/xcrun swift build -c release --package-path "$PACKAGE" $ARCH_ARGS $LOCKED "$@"
}

swiftpm --product retouche-mcp
BIN="$(swiftpm --show-bin-path)/retouche-mcp"
DEST="$TARGET_BUILD_DIR/$EXECUTABLE_FOLDER_PATH/retouche-mcp"

ditto "$BIN" "$DEST"
# Signed like the app, before Xcode signs the app around it. "-" signs ad hoc.
codesign --force --options runtime --timestamp=none --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$DEST"
