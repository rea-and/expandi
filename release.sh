#!/bin/bash
set -euo pipefail

# Expandi Release Script
# Packages a universal (Apple silicon and Intel) DMG in build/
# Usage: ./release.sh [--publish [notes.md]]
#   --publish   also runs the tests and creates the GitHub release. Without a
#               notes file, GitHub generates the notes from the changes.
# The version comes from CFBundleShortVersionString in Resources/Info.plist.

cd "$(dirname "${BASH_SOURCE[0]}")"

APP_NAME="Expandi"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
TAG="v$VERSION"
DMG="build/$APP_NAME-$VERSION.dmg"

fail() { echo "Error: $*" >&2; exit 1; }

PUBLISH=false
NOTES_FILE=""
case "${1:-}" in
    "") ;;
    --publish) PUBLISH=true; NOTES_FILE="${2:-}" ;;
    *) fail "unknown option: $1" ;;
esac

if $PUBLISH; then
    [ -z "$NOTES_FILE" ] || [ -f "$NOTES_FILE" ] || fail "notes file not found: $NOTES_FILE"
    [ -z "$(git status --porcelain)" ] || fail "commit or stash your changes first"
    COMMIT="$(git rev-parse HEAD)"
    REMOTE_MAIN="$(git ls-remote origin refs/heads/main | cut -f1)"
    [ "$COMMIT" = "$REMOTE_MAIN" ] || fail "HEAD is not the current main on GitHub"
    REMOTE_TAG="$(git ls-remote --tags origin "refs/tags/$TAG")"
    [ -z "$REMOTE_TAG" ] || fail "$TAG already exists; raise the version in Resources/Info.plist"
    swift test
fi

./build.sh --universal

STAGING="$(mktemp -d)"
trap 'rm -rf "$STAGING"' EXIT
cp -R "build/$APP_NAME.app" "$STAGING/"
ln -s /Applications "$STAGING/Applications"

echo "Creating $DMG..."
hdiutil create -volname "$APP_NAME" -srcfolder "$STAGING" -fs HFS+ -format UDZO -ov "$DMG"
hdiutil verify -quiet "$DMG"
shasum -a 256 "$DMG"

if $PUBLISH; then
    if [ -n "$NOTES_FILE" ]; then
        NOTES=(--notes-file "$NOTES_FILE")
    else
        NOTES=(--generate-notes)
    fi
    gh release create "$TAG" "$DMG" --target "$COMMIT" --title "$APP_NAME $VERSION" "${NOTES[@]}"
fi
