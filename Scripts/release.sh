#!/bin/zsh
# Publishes a new version of Fluence Launcher for its built-in updater (Sparkle) to install. See docs/UPDATES.md.
#   Scripts/release.sh 0.2.0                    build, sign, commit the version, tag v0.2.0, publish a GitHub release
#   Scripts/release.sh 0.2.0 --notes notes.md   use these release notes (Markdown) instead of the list of commits
#   Scripts/release.sh 0.2.0 --dry-run          build and sign into a folder only: no commit, tag, push or release
# Needs xcodegen, gh (signed in) and the "fluence-launcher" Sparkle key in the login Keychain.
# Test runs only: RELEASE_URL_PREFIX=<url/> serves the archive from somewhere else (e.g. a local web server).
set -euo pipefail

ROOT=${0:A:h:h}
cd "$ROOT"
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
DD=/tmp/fluence-dd-rel   # the same derived data as everyday Release builds, so a warm build takes a minute or two
APP="$DD/Build/Products/Release/Fluence Launcher.app"
BIN="$DD/SourcePackages/artifacts/sparkle/Sparkle/bin"
KEY_ACCOUNT=fluence-launcher

die() { print -u2 "release: $*"; exit 1; }
step() { print -P "%B==>%b $*"; }

# MARK: Arguments

VERSION="" NOTES="" DRY=0
while (( $# )); do
  case $1 in
    --notes) [[ $# -ge 2 ]] || die "--notes needs a file"; NOTES=${2:A}; shift 2 ;;
    --dry-run) DRY=1; shift ;;
    -h|--help) sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) die "unknown option $1" ;;
    *) [[ -z $VERSION ]] || die "one version only"; VERSION=$1; shift ;;
  esac
done
[[ -n $VERSION ]] || die "usage: Scripts/release.sh <version> [--notes file.md] [--dry-run]"
[[ $VERSION =~ '^[0-9]+\.[0-9]+(\.[0-9]+)?$' ]] || die "version must look like 1.2 or 1.2.3, not '$VERSION'"
[[ -z $NOTES || -f $NOTES ]] || die "no notes file at $NOTES"
TAG="v$VERSION"

setting() { grep -m1 -E "^ +$1:" project.yml | sed -E "s/^ +$1: *\"?([^\"]*)\"? *$/\1/"; }
FEED=$(setting SUFeedURL)
PUBLIC_KEY=$(setting SUPublicEDKey)
CURRENT_VERSION=$(setting MARKETING_VERSION)
CURRENT_BUILD=$(setting CURRENT_PROJECT_VERSION)
REPO=$(print -r -- "$FEED" | sed -nE 's|^https://github.com/([^/]+/[^/]+)/releases/.*|\1|p')
[[ -n $REPO ]] || die "SUFeedURL in project.yml isn't a GitHub releases URL: $FEED"
[[ $CURRENT_BUILD == <-> ]] || die "CURRENT_PROJECT_VERSION in project.yml isn't a whole number: $CURRENT_BUILD"
BUILD=$(( CURRENT_BUILD + 1 ))

# MARK: Checks, before anything changes

step "Checking"
command -v xcodegen >/dev/null || die "xcodegen isn't installed (brew install xcodegen)"
if (( ! DRY )); then
  command -v gh >/dev/null || die "gh isn't installed (brew install gh)"
  gh auth status >/dev/null 2>&1 || die "gh isn't signed in (gh auth login)"
  [[ -z $(git status --porcelain) ]] || die "commit or stash your changes first, so the release matches a commit"
  git rev-parse -q --verify "refs/tags/$TAG" >/dev/null && die "tag $TAG already exists here"
  [[ -z $(git ls-remote --tags origin "refs/tags/$TAG") ]] || die "tag $TAG already exists on GitHub"
fi
if [[ $VERSION != "$CURRENT_VERSION" ]]; then
  [[ $(print -l "$CURRENT_VERSION" "$VERSION" | sort -V | tail -1) == "$VERSION" ]] \
    || die "$VERSION is older than the current version $CURRENT_VERSION"
fi
if [[ ! -x $BIN/generate_appcast ]]; then
  xcodegen generate >/dev/null
  xcodebuild -resolvePackageDependencies -project "Fluence Launcher.xcodeproj" -scheme "Fluence Launcher" -derivedDataPath "$DD" >/dev/null
fi
[[ -x $BIN/generate_appcast ]] || die "Sparkle's tools aren't in $BIN"
KEYCHAIN_KEY=$("$BIN/generate_keys" -p --account $KEY_ACCOUNT 2>/dev/null) \
  || die "no Sparkle key \"$KEY_ACCOUNT\" in the login Keychain (restore it from a Fluence backup, or see docs/UPDATES.md)"
[[ $KEYCHAIN_KEY == "$PUBLIC_KEY" ]] || die "the Keychain's key doesn't match SUPublicEDKey in project.yml; installed copies would refuse this update"

# MARK: Build

if (( ! DRY )); then
  step "Setting the version to $VERSION ($BUILD)"
  sed -i '' -E "s/^( +MARKETING_VERSION:).*/\1 \"$VERSION\"/; s/^( +CURRENT_PROJECT_VERSION:).*/\1 \"$BUILD\"/" project.yml
fi
xcodegen generate >/dev/null

step "Building Release $VERSION ($BUILD)"
LOG=$(mktemp -t fluence-release-build)
if ! xcodebuild -project "Fluence Launcher.xcodeproj" -scheme "Fluence Launcher" -configuration Release \
     -derivedDataPath "$DD" MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD" build >"$LOG" 2>&1; then
  grep -E "error:" "$LOG" | head -20 >&2
  (( DRY )) || git checkout -- project.yml
  die "the build failed; the full log is $LOG"
fi
codesign --verify --deep --strict "$APP" || die "the built app's signature doesn't verify"
built=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" -c "Print :CFBundleVersion" "$APP/Contents/Info.plist" | paste -sd' ' -)
[[ $built == "$VERSION $BUILD" ]] || die "the built app says $built, not $VERSION $BUILD"

# MARK: Archive, notes and appcast

if (( DRY )); then STAGE=$(mktemp -d -t fluence-release); else STAGE="$ROOT/build/release/$TAG"; rm -rf "$STAGE"; mkdir -p "$STAGE"; fi
ARCHIVE="Fluence-Launcher-$VERSION.zip"
step "Packing $ARCHIVE"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$STAGE/$ARCHIVE"

NOTES_FILE="$STAGE/Fluence-Launcher-$VERSION.md"
if [[ -n $NOTES ]]; then
  cp "$NOTES" "$NOTES_FILE"
else
  previous=$(git describe --tags --abbrev=0 --match 'v[0-9]*' 2>/dev/null || true)
  if [[ -n $previous ]]; then
    { print "## What's new"; print; git log --no-merges --format='- %s' "$previous..HEAD" | grep -v -E '^- Release [0-9.]+$' || true; } > "$NOTES_FILE"
  else
    print "The first version of Fluence Launcher that updates itself." > "$NOTES_FILE"
  fi
fi

# The live feed keeps the last few versions, so the new one is added to it rather than replacing it.
if gh release download --repo "$REPO" --pattern appcast.xml --dir "$STAGE" >/dev/null 2>&1; then
  step "Adding to the published appcast"
else
  step "Starting a new appcast"
fi
URL_PREFIX=${RELEASE_URL_PREFIX:-https://github.com/$REPO/releases/download/$TAG/}
"$BIN/generate_appcast" --account $KEY_ACCOUNT --download-url-prefix "$URL_PREFIX" \
  --embed-release-notes --maximum-deltas 0 "$STAGE" >/dev/null
grep -q "<sparkle:version>$BUILD</sparkle:version>" "$STAGE/appcast.xml" || die "the appcast has no entry for build $BUILD"
grep -q "sparkle-signatures" "$STAGE/appcast.xml" || die "the appcast isn't signed"

if (( DRY )); then
  step "Dry run: nothing was committed or published. The archive and appcast are in $STAGE"
  exit 0
fi

# MARK: Publish

step "Committing and tagging $TAG"
git add project.yml App/Info.plist
git commit -q -m "Release $VERSION"
git tag -a "$TAG" -m "Fluence Launcher $VERSION"
git push -q origin "$TAG"

step "Publishing the GitHub release"
gh release create "$TAG" "$STAGE/$ARCHIVE" "$STAGE/appcast.xml" --repo "$REPO" \
  --title "Fluence Launcher $VERSION" --notes-file "$NOTES_FILE" --latest >/dev/null
step "Released $VERSION ($BUILD). Fluence picks it up on its next daily check, or now with Check for Updates…"
print "The release commit is on $(git branch --show-current) and not pushed; push or merge it as usual."
