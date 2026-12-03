#!/bin/bash
# Builds ClaudeUsage.app into ./build, then installs or updates it in /Applications.
#
# Usage:
#   ./build.sh             build only        -> build/Claude Usage.app
#   ./build.sh install     first-time install -> /Applications, then launch
#   ./build.sh update      upgrade in place    (keeps settings and sign-ins)
#
# Your settings are not stored inside the app bundle, so they survive both
# install and update:
#   ~/Library/Preferences/<bundle-id>.plist   menu bar choice, cached org id
#   ~/Library/WebKit/<bundle-id>/             Claude, ChatGPT and DeepSeek sign-in sessions
# Only "Sign Out" in the app deletes the sign-in sessions.
#
# Environment overrides:
#   BUNDLE_ID     bundle identifier   (default com.example.ClaudeUsage)
#   INSTALL_DIR   install location    (default /Applications)
#   VERSION       marketing version   (default 1.0)
#   BUILD_NUMBER  build number        (default: git commit count)
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="Claude Usage"
BUNDLE_ID="${BUNDLE_ID:-com.example.ClaudeUsage}"
INSTALL_DIR="${INSTALL_DIR:-/Applications}"
VERSION="${VERSION:-1.0}"
BUILD_NUMBER="${BUILD_NUMBER:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
APP="build/${APP_NAME}.app"
INSTALLED="${INSTALL_DIR}/${APP_NAME}.app"
SETTINGS_PLIST="${HOME}/Library/Preferences/${BUNDLE_ID}.plist"
WEBKIT_DATA="${HOME}/Library/WebKit/${BUNDLE_ID}"

usage() {
    cat <<'USAGE'
Builds ClaudeUsage.app into ./build, then installs or updates it in /Applications.

Usage:
  ./build.sh             build only         -> build/Claude Usage.app
  ./build.sh install     first-time install -> /Applications, then launch
  ./build.sh update      upgrade in place    (keeps settings and sign-ins)

Environment overrides:
  BUNDLE_ID     bundle identifier   (default com.example.ClaudeUsage)
  INSTALL_DIR   install location    (default /Applications)
  VERSION       marketing version   (default 1.0)
  BUILD_NUMBER  build number        (default: git commit count)
USAGE
}

die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

build_app() {
    swift build -c release
    local bin
    bin="$(swift build -c release --show-bin-path)/ClaudeUsage"

    rm -rf "$APP"
    mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
    cp "$bin" "$APP/Contents/MacOS/ClaudeUsage"

    cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key><string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
    <key>CFBundleExecutable</key><string>ClaudeUsage</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

    codesign --force --deep --sign - "$APP"
    echo "Built: $APP (version $VERSION, build $BUILD_NUMBER)"
}

# Reads the bundle identifier of the installed app, if one is installed.
installed_bundle_id() {
    /usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' \
        "$INSTALLED/Contents/Info.plist" 2>/dev/null || true
}

# Quits the running app and waits for it to exit, so the binary is not
# replaced underneath a live process. Uses signals rather than AppleScript to
# avoid a macOS Automation ("control another app") prompt. Settings are already
# persisted by cfprefsd, so nothing is lost by terminating the app.
quit_running_app() {
    pgrep -x ClaudeUsage >/dev/null 2>&1 || return 0
    echo "Quitting the running app..."
    pkill -TERM -x ClaudeUsage 2>/dev/null || true

    local i
    for i in {1..50}; do
        pgrep -x ClaudeUsage >/dev/null 2>&1 || return 0
        sleep 0.1
    done
    pkill -KILL -x ClaudeUsage 2>/dev/null || true
    sleep 0.5
}

report_kept_settings() {
    if [ -f "$SETTINGS_PLIST" ]; then
        echo "Settings kept: $SETTINGS_PLIST"
    fi
    if [ -d "$WEBKIT_DATA" ]; then
        echo "Sign-ins kept: $WEBKIT_DATA"
    fi
}

install_app() {
    if [ -d "$INSTALLED" ]; then
        local existing_id
        existing_id="$(installed_bundle_id)"
        if [ -n "$existing_id" ] && [ "$existing_id" != "$BUNDLE_ID" ]; then
            echo "warning: replacing an app with bundle id '$existing_id'."
            echo "         This build uses '$BUNDLE_ID', so it starts with fresh settings."
            echo "         The old settings stay under the old bundle id."
        else
            echo "Replacing the existing app bundle (settings and sign-ins are kept)."
        fi
        quit_running_app
    fi

    mkdir -p "$INSTALL_DIR"
    rm -rf "$INSTALLED"
    cp -R "$APP" "$INSTALLED"
    open "$INSTALLED"
    echo "Installed to $INSTALLED and launched."
    report_kept_settings
}

update_app() {
    [ -d "$INSTALLED" ] || \
        die "nothing installed at $INSTALLED. Run ./build.sh install first."

    local existing_id
    existing_id="$(installed_bundle_id)"
    [ -n "$existing_id" ] || \
        die "cannot read $INSTALLED/Contents/Info.plist. Run ./build.sh install instead."
    if [ "$existing_id" != "$BUNDLE_ID" ]; then
        die "installed app uses bundle id '$existing_id' but this build uses '$BUNDLE_ID'.
       Updating would switch the app to different settings. Re-run with
       BUNDLE_ID='$existing_id' ./build.sh update, or ./build.sh install
       for a fresh app."
    fi

    quit_running_app

    # Swap only the executable and generated Info.plist, then re-sign in place.
    # The bundle itself and everything outside it stay untouched, so settings,
    # WebKit sign-in data and the bundle's other contents are preserved.
    mkdir -p "$INSTALLED/Contents/MacOS"
    cp "$APP/Contents/MacOS/ClaudeUsage" "$INSTALLED/Contents/MacOS/ClaudeUsage"
    cp "$APP/Contents/Info.plist" "$INSTALLED/Contents/Info.plist"
    codesign --force --deep --sign - "$INSTALLED"
    codesign --verify --deep --strict "$INSTALLED" || \
        die "updated app failed signature verification."

    open "$INSTALLED"
    echo "Updated $INSTALLED to version $VERSION, build $BUILD_NUMBER, and relaunched."
    report_kept_settings
}

case "${1:-build}" in
    build)   build_app ;;
    install) build_app; install_app ;;
    update)  build_app; update_app ;;
    -h|--help|help) usage ;;
    *)
        printf 'error: unknown command "%s"\n\n' "$1" >&2
        usage >&2
        exit 1
        ;;
esac
