#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="PullPing"
BUNDLE_ID="com.padina.pullping"
BUILD_CONFIG="release"
DIST_DIR="$ROOT_DIR/dist"
APP_DIR="$DIST_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
# RELEASE=1: strip paths and symbols, then zip into dist/PullPing.zip for GitHub Releases and the Homebrew cask.
RELEASE="${RELEASE:-}"

cd "$ROOT_DIR"

# Universal binary (Apple Silicon + Intel). The output dir differs per build system, so ask SwiftPM for it.
BUILD_ARGS=(-c "$BUILD_CONFIG" --arch arm64 --arch x86_64)
# Release builds must not embed the build machine's home path (public repo).
[[ -n "$RELEASE" ]] && BUILD_ARGS+=(-Xswiftc -file-prefix-map -Xswiftc "$PWD=.")
swift build "${BUILD_ARGS[@]}"
BIN_DIR="$(swift build "${BUILD_ARGS[@]}" --show-bin-path)"

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_DIR/$APP_NAME" "$MACOS_DIR/$APP_NAME"
# Sparkle (in-app updates): the framework SwiftPM puts next to the binary; ditto keeps its symlinks.
mkdir -p "$CONTENTS_DIR/Frameworks"
ditto "$BIN_DIR/Sparkle.framework" "$CONTENTS_DIR/Frameworks/Sparkle.framework"
cp Info.plist "$CONTENTS_DIR/Info.plist"
# Relay for Report a Bug + usage data: release builds only, never committed, so forks and source builds post nowhere.
if [[ -n "${FEEDBACK_ENDPOINT:-}" ]]; then
    case "$FEEDBACK_ENDPOINT" in https://*) ;; *) echo "FEEDBACK_ENDPOINT must start with https://" >&2; exit 1;; esac
    /usr/libexec/PlistBuddy -c "Add :FeedbackEndpoint string '$FEEDBACK_ENDPOINT'" "$CONTENTS_DIR/Info.plist"
fi
echo "FeedbackEndpoint: ${FEEDBACK_ENDPOINT:-none (reports open GitHub in the browser, no usage data)}"
cp Assets/icons/menubar.png Assets/icons/menubar@2x.png "$RESOURCES_DIR/"

# The Claude Code plugin `pullping setup install --claude` installs from the bundle. Its version follows the app's, so
# `claude plugin update` sees a new build; a development build gets a suffix with the build number.
ditto plugin "$RESOURCES_DIR/claude-plugin"
PLUGIN_VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Info.plist)
[[ -n "$RELEASE" ]] || PLUGIN_VERSION+="-dev.$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' Info.plist)"
sed -i '' -E "s/(\"version\": *\")[^\"]*/\\1$PLUGIN_VERSION/" "$RESOURCES_DIR/claude-plugin/pullping/.claude-plugin/plugin.json"

# macOS 26+ Liquid Glass icon (Dark/Clear/Tinted looks); needs Xcode 26+ actool. Info.plist already names it (CFBundleIconName).
if [[ -d AppIcon.icon ]]; then
    if xcrun actool "$PWD/AppIcon.icon" --compile "$RESOURCES_DIR" --platform macosx \
        --minimum-deployment-target 14.0 --app-icon AppIcon --output-partial-info-plist "$APP_DIR/icon-partial.plist" >/dev/null; then
        rm -f "$APP_DIR/icon-partial.plist"
    else
        echo "note: AppIcon.icon not compiled (needs Xcode 26+ actool); macOS 26 shows the classic icon" >&2
    fi
fi
# The house-style icns (macOS 14/15 icon) goes in last: actool also writes an AppIcon.icns.
cp Assets/icons/AppIcon.icns "$RESOURCES_DIR/AppIcon.icns"

chmod +x "$MACOS_DIR/$APP_NAME"
# Strip before signing: strip invalidates a signature.
[[ -n "$RELEASE" ]] && strip -S -x "$MACOS_DIR/$APP_NAME"

# Stable identity (when in the keychain) keeps grants across updates; ad-hoc otherwise (CI, contributors).
SIGN_IDENTITY="${PULLPING_SIGN_IDENTITY:-}"
if [[ -z "$SIGN_IDENTITY" ]]; then
    IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
    if grep -q "KeyLayoutSwitcher Dev" <<<"$IDENTITIES"; then
        SIGN_IDENTITY="KeyLayoutSwitcher Dev"
    fi
fi
SIGN_WITH="${SIGN_IDENTITY:--}"

# Inside-out: Sparkle's helpers and framework, then the app. No hardened runtime: it was never enabled.
find "$CONTENTS_DIR" -depth \( -name '*.framework' -o -name '*.xpc' -o -name '*.app' -o -name '*.dylib' \
    -o \( -name Autoupdate -type f \) \) | while read -r nested; do
    codesign --force --preserve-metadata=identifier,entitlements,flags --sign "$SIGN_WITH" "$nested"
done
codesign --force --sign "$SIGN_WITH" --identifier "$BUNDLE_ID" "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"
if [[ -n "$SIGN_IDENTITY" ]]; then
    echo "signed with: $SIGN_IDENTITY"
else
    echo "stable signing identity not found: ad-hoc signed"
fi

if [[ -n "$RELEASE" ]]; then
    ZIP="$DIST_DIR/$APP_NAME.zip"
    rm -f "$ZIP"
    ditto -c -k --norsrc --noextattr --keepParent "$APP_DIR" "$ZIP"
    echo "SHA-256: $(shasum -a 256 "$ZIP" | awk '{print $1}')"
    echo "$ZIP"

    # Sparkle feed for this release only (uploaded next to the zip; the app reads the latest release's
    # appcast.xml). Only with the key whose public half the app ships; any other key makes a feed every
    # copy refuses.
    SPARKLE=.build/artifacts/sparkle/Sparkle/bin
    if [[ "$("$SPARKLE/generate_keys" -p 2>/dev/null || true)" == "$(/usr/libexec/PlistBuddy -c 'Print SUPublicEDKey' Info.plist)" ]]; then
        VER=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Info.plist)
        FEED_DIR=$(mktemp -d)
        cp "$ZIP" "$FEED_DIR/"
        # This version's CHANGELOG section becomes the update prompt's release notes.
        awk -v v="## [$VER]" 'index($0, v) == 1 {f=1; next} /^## \[/ {f=0} f' CHANGELOG.md > "$FEED_DIR/$APP_NAME.md"
        rm -f "$DIST_DIR/appcast.xml"  # generate_appcast merges into an existing file
        "$SPARKLE/generate_appcast" --embed-release-notes \
            --download-url-prefix "https://github.com/roypadina/PullPing/releases/download/v$VER/" \
            -o "$DIST_DIR/appcast.xml" "$FEED_DIR"
        rm -rf "$FEED_DIR"
        echo "$DIST_DIR/appcast.xml"
    else
        echo "Sparkle signing key (matching SUPublicEDKey) not in the keychain: no appcast.xml"
    fi
fi

echo "$APP_DIR"
