#!/bin/zsh
# Builds, signs and packs zip, dmg and appcast.xml into build/upload/ from a clean commit. Usage: scripts/release.sh <version>
set -euo pipefail
cd "${0:A:h}/.."

VERSION="${1:-}"
if [[ ! "$VERSION" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]]; then
  echo "Usage: scripts/release.sh <version>, e.g. scripts/release.sh 0.4.0" >&2
  exit 2
fi
if git rev-parse -q --verify "refs/tags/v$VERSION" >/dev/null; then
  echo "Tag v$VERSION already exists. Pick the next version." >&2
  exit 1
fi
REMOTE_TAGS="$(git ls-remote --tags origin "refs/tags/v$VERSION")" || { echo "Could not read the tags on origin." >&2; exit 1; }
if [[ -n "$REMOTE_TAGS" ]]; then
  echo "Tag v$VERSION already exists on origin. Pick the next version." >&2
  exit 1
fi
export MALOCHE_VERSION="$VERSION"

command -v uvx >/dev/null || { echo "uvx not found, install uv first: https://docs.astral.sh/uv/" >&2; exit 1; }

IDENTITY="${MALOCHE_SIGNING_IDENTITY:-maloche Local Signing}"
FINGERPRINT_FILE="scripts/signing-fingerprint.txt"

for name in MALOCHE_BUILD_NUMBER MALOCHE_APPCAST_URL MALOCHE_SIGNING_IDENTITY; do
  [[ -z "${(P)name:-}" ]] || echo "$name=${(P)name}"
done
export MALOCHE_APPCAST_URL="${MALOCHE_APPCAST_URL:-https://github.com/antonztsv/maloche/releases/latest/download/appcast.xml}"
if [[ "$MALOCHE_APPCAST_URL" != https://* ]]; then
  echo "MALOCHE_APPCAST_URL must be an https URL." >&2
  exit 1
fi

if [[ -n "$(git status --porcelain)" ]]; then
  echo "Uncommitted changes, commit or stash first." >&2
  exit 1
fi

[[ -f "$FINGERPRINT_FILE" ]] || { echo "$FINGERPRINT_FILE is missing." >&2; exit 1; }
EXPECTED="${MALOCHE_SIGNING_FINGERPRINT:-$(tr -d '[:space:]' < "$FINGERPRINT_FILE")}"
EXPECTED="$(print -r -- "$EXPECTED" | tr a-f A-F)"
ACTUAL="$(security find-certificate -c "$IDENTITY" -Z 2>/dev/null | awk '/SHA-256 hash:/ {print $3; exit}' || true)"
[[ -n "$ACTUAL" ]] || { echo "Signing identity \"$IDENTITY\" not found in the keychain. Not signing." >&2; exit 1; }
if [[ "$ACTUAL" != "$EXPECTED" ]]; then
  echo "Certificate \"$IDENTITY\" has SHA-256 ${ACTUAL:-none}, expected $EXPECTED. Not signing." >&2
  exit 1
fi

rm -rf build/release build/dmg build/upload
CERT_SHA1="$(security find-certificate -c "$IDENTITY" -Z 2>/dev/null | awk '/SHA-256 hash:/ {found = ($3 == a)} /SHA-1 hash:/ && found {print $3; exit}' a="$ACTUAL" || true)"
[[ -n "$CERT_SHA1" ]] || { echo "Could not read the SHA-1 of the verified certificate. Not signing." >&2; exit 1; }

MALOCHE_SIGNING_IDENTITY="$CERT_SHA1" scripts/build-app.sh --release
APP="build/maloche.app"

codesign --verify --deep --strict "$APP"
codesign -dvv "$APP" 2>&1 | grep -F "Authority=$IDENTITY" || { echo "App is not signed by \"$IDENTITY\"." >&2; exit 1; }

BUILT="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")"
[[ "$BUILT" == "$VERSION" ]] || { echo "Built version $BUILT, expected $VERSION." >&2; exit 1; }
ZIP="build/release/maloche-$VERSION.zip"
mkdir -p build/release
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"

# outside build/release so generate_appcast only lists the zip
DMG="build/dmg/maloche-$VERSION.dmg"
mkdir -p build/dmg
uvx --from dmgbuild==1.6.7 dmgbuild -s scripts/dmg-settings.py -D app="$APP" maloche "$DMG"
codesign --sign "$CERT_SHA1" "$DMG"
codesign --verify --strict "$DMG"

.build/artifacts/sparkle/Sparkle/bin/generate_appcast \
  --download-url-prefix "https://github.com/antonztsv/maloche/releases/download/v$VERSION/" build/release

mkdir -p build/upload
cp "$ZIP" "$DMG" build/release/appcast.xml build/upload/
echo "Upload these files to the release v$VERSION:"
shasum -a 256 build/upload/*
echo "Built from commit $(git rev-parse --short HEAD), set the tag v$VERSION on it."
