#!/usr/bin/env bash
# Builds Retouche.app in Release, signed ad hoc, the way CI and releases build it.
#
#   scripts/build-app.sh [<tag>]        the app, in RetoucheApp/build/Build/Products/Release
#   scripts/build-app.sh --update-packages
#                                       resolve the app's packages again, to the newest
#                                       versions project.yml allows, into RetoucheApp/Package.resolved
#
# With a tag (release.yml's build job): the version and build number of the tag
# (scripts/version.mjs), on xcodebuild's command line, which wins over
# Config/Base.xcconfig and Local.xcconfig. With UPDATES=on too: the update feed
# (SUFeedURL), so the app updates itself.
#
# Every package is the version its Package.resolved names, and no other: the
# app's (RetoucheApp/Package.resolved, copied into the generated project) and
# retouche-mcp's (RETOUCHE_LOCKED_PACKAGES, read by RetoucheApp/scripts/embed-mcp.sh).
# Needs XcodeGen on PATH, and Node for a tag.
set -euo pipefail

cd "$(dirname "$0")/.."
project=RetoucheApp/Retouche.xcodeproj
resolved_dir="$project/project.xcworkspace/xcshareddata/swiftpm"
die() {
  echo "build-app: $*" >&2
  exit 1
}

# No get-task-allow (which Xcode adds to an ad hoc build): the app is built as it ships.
# Signed ad hoc without iCloud, whatever Local.xcconfig says: a release gets iCloud from
# scripts/sign-macos.mjs, with its Developer ID profile.
settings=(CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= RETOUCHE_ICLOUD=NO CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO RETOUCHE_LOCKED_PACKAGES=YES)
if [ -n "${1:-}" ] && [ "$1" != --update-packages ]; then
  out=$(node scripts/version.mjs "$1") || die "$1 is not a release tag"
  version=$(sed -n 's/^version=//p' <<<"$out")
  build=$(sed -n 's/^build=//p' <<<"$out")
  settings+=("MARKETING_VERSION=$version" "CURRENT_PROJECT_VERSION=$build")
  if [ "${UPDATES:-off}" = on ]; then
    feed=$(node --input-type=module -e 'import { FEED_URL } from "./scripts/version.mjs"; console.log(FEED_URL)')
    settings+=("SPARKLE_FEED_URL=$feed")
  fi
fi

xcodegen generate --spec RetoucheApp/project.yml --quiet

if [ "${1:-}" = --update-packages ]; then
  rm -f "$resolved_dir/Package.resolved"
  xcodebuild -project "$project" -scheme Retouche -derivedDataPath RetoucheApp/build -resolvePackageDependencies
  cp "$resolved_dir/Package.resolved" RetoucheApp/Package.resolved
  echo "build-app: RetoucheApp/Package.resolved updated"
  exit 0
fi

[ -f RetoucheApp/Package.resolved ] || die "no RetoucheApp/Package.resolved: run scripts/build-app.sh --update-packages"
mkdir -p "$resolved_dir"
cp RetoucheApp/Package.resolved "$resolved_dir/Package.resolved"

xcodebuild -project "$project" -scheme Retouche -configuration Release \
  -derivedDataPath RetoucheApp/build \
  -onlyUsePackageVersionsFromResolvedFile \
  "${settings[@]}" \
  build

app=RetoucheApp/build/Build/Products/Release/Retouche.app
for binary in "$app/Contents/MacOS/Retouche" "$app/Contents/MacOS/retouche-mcp" \
  "$app/Contents/PlugIns/RetoucheSafari.appex/Contents/MacOS/RetoucheSafari"; do
  archs=" $(lipo -archs "$binary") "
  for arch in arm64 x86_64; do
    case "$archs" in *" $arch "*) ;; *) die "$binary is not universal:$archs" ;; esac
  done
done
echo "build-app: $app ($(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist"))"
