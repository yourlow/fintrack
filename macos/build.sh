#!/bin/zsh
# Builds FinTrack.app (release) into ./build, then installs it in /Applications and relaunches it.
# Pass --no-install to only build.
#
# The app is built from ../project.yml with xcodebuild and signed by the personal team (2V2P5QJST5)
# with a provisioning profile, which iCloud sync needs. If signing isn't possible (no Apple ID in
# Xcode ▸ Settings ▸ Accounts), it falls back to an ad-hoc build without iCloud, which still works
# but doesn't sync.
set -euo pipefail
cd "$(dirname "$0")"

install=true
[[ "${1:-}" == "--no-install" ]] && install=false

ROOT="$(cd .. && pwd)"
if command -v xcodegen >/dev/null; then
    xcodegen generate --quiet --spec "$ROOT/project.yml" --project "$ROOT"
elif [[ ! -d "$ROOT/FinTrack.xcodeproj" ]]; then
    echo "Install XcodeGen first: brew install xcodegen" >&2
    exit 1
fi

# Explicit build folders, so Xcode's own Locations setting can't send the products elsewhere.
OUT="$PWD/build/xcode"
build() {
    xcodebuild -project "$ROOT/FinTrack.xcodeproj" -scheme FinTrack -configuration Release \
        -destination 'generic/platform=macOS' -derivedDataPath "$OUT/DerivedData" \
        SYMROOT="$OUT/Products" OBJROOT="$OUT/Intermediates" -quiet "$@" build
}
if ! build -allowProvisioningUpdates; then
    echo "warning: couldn't sign for iCloud; building without sync. Add your Apple ID in Xcode ▸ Settings ▸ Accounts to fix." >&2
    build CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= CODE_SIGN_ENTITLEMENTS= PROVISIONING_PROFILE_SPECIFIER=
fi

APP="build/FinTrack.app"
rm -rf "$APP"
ditto "$OUT/Products/Release/FinTrack.app" "$APP"
echo "Built $APP"

$install || exit 0

# Quit the running copy (from /Applications or ./build) so it can be replaced, waiting up to 10s.
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' Info.plist)"
osascript -e "tell application id \"$BUNDLE_ID\" to quit" 2>/dev/null || true
for _ in {1..20}; do
    pgrep -xq FinTrack || break
    sleep 0.5
done

INSTALLED="/Applications/FinTrack.app"
rm -rf "$INSTALLED"
cp -R "$APP" "$INSTALLED"
echo "Installed $INSTALLED"
open "$INSTALLED"
