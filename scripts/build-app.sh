#!/usr/bin/env bash
#
# Builds the macOS app via the Xcode project (xcodebuild) and signs it ad-hoc
# without the hardened runtime, so the bundled libmpv runs cleanly without
# notarized code-signing restrictions.
#
# Usage:
#   ./scripts/build-app.sh [--release] [--arch arm64|x86_64|universal] [--no-test] [--no-lint]
#
#   --release           Build the Release configuration (default: Debug)
#   --arch <target>     Target architecture: arm64, x86_64, or universal (default: host arch)
#   --no-test           Skip the Swift test suite gate
#   --no-lint           Skip the SwiftLint gate
#
# Environment:
#   APP_NAME       Bundle/product name (default: Klopydrome)
#   SIGN_IDENTITY  Code signing identity name or SHA-1 (default: "-" for ad-hoc)
#   SIGN_KEYCHAIN  Optional keychain path containing SIGN_IDENTITY (used by CI)
#   DEVELOPER_DIR  Xcode developer directory (auto-detected)
set -euo pipefail

cd "$(dirname "$0")/.."

# Prefer a full Xcode toolchain: CommandLineTools ships no XCTest, which breaks
# `swift test` (the release gate). Only override when CommandLineTools is active.
if [[ "$(xcode-select -p 2>/dev/null)" == *CommandLineTools* ]] \
   && [[ -d "/Applications/Xcode.app/Contents/Developer" ]]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

XC="xcrun"
PROJECT="Klopydrome.xcodeproj"
TARGET="Klopydrome"
APP_NAME="${APP_NAME:-Klopydrome}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
SIGN_KEYCHAIN="${SIGN_KEYCHAIN:-}"
APP_VERSION="$(tr -d '[:space:]' < VERSION)"
BUILD_NUMBER="${BUILD_NUMBER:-$(git rev-list --count HEAD)}"
[[ "$APP_VERSION" =~ ^[0-9]+(\.[0-9]+){1,3}([.-][0-9A-Za-z.-]+)?$ ]] \
    || { echo "error: VERSION must be a valid marketing version, got '$APP_VERSION'" >&2; exit 1; }
[[ "$BUILD_NUMBER" =~ ^[0-9]+$ ]] \
    || { echo "error: BUILD_NUMBER must be a positive integer, got '$BUILD_NUMBER'" >&2; exit 1; }

CONFIG="Debug"
ARCH="$(uname -m)"
RUN_TESTS=1
RUN_LINT=1
while [[ $# -gt 0 ]]; do
    case "$1" in
        --release) CONFIG="Release" ;;
        --arch)
            shift
            [[ $# -gt 0 ]] || { echo "error: --arch requires a value (arm64|x86_64|universal)" >&2; exit 1; }
            ARCH="$1"
            ;;
        --arch=*) ARCH="${1#--arch=}" ;;
        --no-test) RUN_TESTS=0 ;;
        --no-lint) RUN_LINT=0 ;;
        -h|--help)
            sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        *) echo "error: unknown argument: $1" >&2; exit 1 ;;
    esac
    shift
done

case "$ARCH" in
    arm64|x86_64) XCODE_ARCHS="$ARCH" ;;
    universal)    XCODE_ARCHS="arm64 x86_64" ;;
    *) echo "error: unsupported --arch '$ARCH' (expected arm64, x86_64, or universal)" >&2; exit 1 ;;
esac

# Lint gate.
if [[ "${RUN_LINT}" == "1" ]]; then
    if command -v swiftlint >/dev/null 2>&1; then
        swiftlint lint --strict
    else
        echo "warning: swiftlint not found; skipping lint gate (brew install swiftlint)" >&2
    fi
fi

# Test gate before packaging.
if [[ "${RUN_TESTS}" == "1" ]]; then
    swift test
fi

# ---------------------------------------------------------------------------
# Build with Xcode (xcodebuild)
# ---------------------------------------------------------------------------
DERIVED="$PWD/.build/xcode-derived"
rm -rf "$DERIVED"
"$XC" xcodebuild -project "$PROJECT" -target "$TARGET" \
    -configuration "$CONFIG" \
    ARCHS="$XCODE_ARCHS" \
    ONLY_ACTIVE_ARCH=NO \
    SYMROOT="$DERIVED/Sym" \
    OBJROOT="$DERIVED/Obj" \
    CODE_SIGN_STYLE=Manual \
    CODE_SIGN_IDENTITY="-" \
    ENABLE_HARDENED_RUNTIME=NO \
    MARKETING_VERSION="$APP_VERSION" \
    CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
    build

OUT="$PWD/.build/app"
APP="$OUT/$APP_NAME.app"
rm -rf "$OUT"
mkdir -p "$OUT"
cp -R "$DERIVED/Sym/$CONFIG/$APP_NAME.app" "$APP"
APP_BIN="$APP/Contents/MacOS/$APP_NAME"

# Embed NavidromeClient.framework. Klopydrome links it as a local framework
# target, so Xcode auto-embeds Swift package frameworks (MPVKit) but not this
# one. Copy it in, remove compile-only Headers/Modules, rewrite install names
# to @rpath, and ensure @executable_path/../Frameworks is on the app rpath.
FW_SRC="$DERIVED/Sym/$CONFIG/NavidromeClient.framework"
FW_DST="$APP/Contents/Frameworks/NavidromeClient.framework"
if [[ -d "$FW_SRC" ]]; then
    cp -R "$FW_SRC" "$FW_DST"
    rm -rf \
        "$FW_DST/Headers" "$FW_DST/PrivateHeaders" "$FW_DST/Modules" \
        "$FW_DST/Versions/A/Headers" "$FW_DST/Versions/A/PrivateHeaders" "$FW_DST/Versions/A/Modules"
    "$XC" install_name_tool -id \
        "@rpath/NavidromeClient.framework/Versions/A/NavidromeClient" \
        "$FW_DST/Versions/A/NavidromeClient" 2>/dev/null || true
    OLD="$("$XC" otool -l "$APP_BIN" 2>/dev/null \
        | grep -E "name .*NavidromeClient.framework" | head -1 | awk '{print $2}')"
    [[ -n "$OLD" ]] && "$XC" install_name_tool -change "$OLD" \
        "@rpath/NavidromeClient.framework/Versions/A/NavidromeClient" \
        "$APP_BIN" 2>/dev/null || true
    "$XC" otool -l "$APP_BIN" 2>/dev/null | grep -q "@executable_path/../Frameworks" \
        || "$XC" install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP_BIN" 2>/dev/null || true
    echo "Embedded NavidromeClient.framework"
else
    echo "warning: NavidromeClient.framework not found in build products; the app will fail to launch." >&2
fi

# Thin embedded Libmpv.framework when building a single-architecture bundle.
MPV_FW="$APP/Contents/Frameworks/Libmpv.framework"
MPV_BIN="$MPV_FW/Versions/A/Libmpv"
if [[ "$ARCH" != "universal" && -f "$MPV_BIN" ]]; then
    MPV_ARCHS="$("$XC" lipo -archs "$MPV_BIN" 2>/dev/null || true)"
    if [[ "$MPV_ARCHS" == *" "* ]]; then
        "$XC" lipo -thin "$ARCH" "$MPV_BIN" -output "$MPV_BIN.thin"
        mv "$MPV_BIN.thin" "$MPV_BIN"
        chmod +x "$MPV_BIN"
    fi
fi

if [[ "$CONFIG" == "Release" ]]; then
    [[ -f "$FW_DST/Versions/A/NavidromeClient" ]] && "$XC" strip -x "$FW_DST/Versions/A/NavidromeClient" 2>/dev/null || true
    [[ -f "$MPV_BIN" ]] && "$XC" strip -x "$MPV_BIN" 2>/dev/null || true
fi

# Re-sign without hardened runtime. install_name_tool / lipo / strip broke
# the code seals, so re-sign embedded frameworks before signing the app.
CODESIGN_ARGS=(--force --sign "$SIGN_IDENTITY")
if [[ "$SIGN_IDENTITY" == "-" ]]; then
    CODESIGN_ARGS+=(--timestamp=none)
fi
if [[ -n "$SIGN_KEYCHAIN" ]]; then
    CODESIGN_ARGS+=(--keychain "$SIGN_KEYCHAIN")
fi
[[ -d "$MPV_FW" ]] && "$XC" codesign "${CODESIGN_ARGS[@]}" "$MPV_FW" >/dev/null
[[ -d "$FW_DST" ]] && "$XC" codesign "${CODESIGN_ARGS[@]}" "$FW_DST" >/dev/null
"$XC" codesign "${CODESIGN_ARGS[@]}" "$APP" >/dev/null

for key in CFBundleIdentifier CFBundleName CFBundleShortVersionString CFBundleVersion; do
    value="$("$XC" plutil -extract "$key" raw -o - "$APP/Contents/Info.plist" 2>/dev/null || true)"
    [[ -n "$value" ]] || { echo "error: built app is missing $key" >&2; exit 1; }
done
BUNDLE_VERSION="$("$XC" plutil -extract CFBundleShortVersionString raw -o - "$APP/Contents/Info.plist")"
[[ "$BUNDLE_VERSION" == "$APP_VERSION" ]] \
    || { echo "error: bundle version '$BUNDLE_VERSION' does not match VERSION '$APP_VERSION'" >&2; exit 1; }

SIGN_LABEL="ad-hoc"
[[ "$SIGN_IDENTITY" != "-" ]] && SIGN_LABEL="$SIGN_IDENTITY"
echo "Built ($CONFIG, $ARCH, $SIGN_LABEL, no hardened runtime): $APP"
