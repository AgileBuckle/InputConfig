#!/bin/bash
# Build InputConfig with its Steam Controller helper.
# Usage: scripts/build_and_archive.sh [debug|release|archive|install|adhoc]
#
# adhoc builds a Release .app with no Apple certificate, signs it ad-hoc,
# and zips it. Set ADHOC_OUT to choose the output directory. This is what
# GitHub Actions runs (.github/workflows/macos-app.yml).

set -e
cd "$(dirname "$0")/.."

MODE="${1:-debug}"
STEAM_HELPER_SRC="InputConfig/SteamControllerHelper/main.swift"
# The commands file is shared with the app, so the helper compiles it too.
STEAM_HELPER_SHARED="InputConfig/Services/Devices/SteamController2015Commands.swift"
STEAM_HELPER_ENTITLEMENTS="InputConfig/SteamControllerHelper/SteamControllerHelper.entitlements"

# Rebuild the helper, universal (Apple silicon and Intel), when its source is
# newer than the binary or the binary is not universal.
build_helper_if_needed() {
    local src="$1"
    local shared="$2"
    local out="$3"
    local name="$4"
    local archs
    archs=$(lipo -archs "$out" 2>/dev/null || true)
    case "$archs" in *arm64*) ;; *) archs="" ;; esac
    case "$archs" in *x86_64*) ;; *) archs="" ;; esac
    if [ ! -f "$out" ] || [ "$src" -nt "$out" ] || [ "$shared" -nt "$out" ] || [ -z "$archs" ]; then
        echo "=== Building $name (universal) ==="
        swiftc -O -target arm64-apple-macos14.0 -framework Foundation -framework IOKit "$src" "$shared" -o "$out.arm64"
        swiftc -O -target x86_64-apple-macos14.0 -framework Foundation -framework IOKit "$src" "$shared" -o "$out.x86_64"
        lipo -create "$out.arm64" "$out.x86_64" -output "$out"
        rm -f "$out.arm64" "$out.x86_64"
    fi
}
build_helper_if_needed "$STEAM_HELPER_SRC" "$STEAM_HELPER_SHARED" "InputConfig/SteamControllerHelper/SteamControllerHelper" "SteamControllerHelper"

# Signing is Xcode's: the project's Sign Helpers phase signs the helper with
# the identity the build uses, and nothing here re-signs after Xcode seals it.

if [ "$MODE" = "archive" ]; then
    echo "=== Archiving InputConfig ==="
    # Archived outside the project folder, with the compilation cache off and
    # a watchdog for a clang probe that can stall.
    OUT="$HOME/Library/Caches/InputConfigArchive"
    ARCHIVE="$OUT/InputConfig.xcarchive"
    mkdir -p "$OUT"
    ( while true; do
        for pid in $(pgrep -x clang); do
          cmd=$(ps -o command= -p $pid 2>/dev/null)
          et=$(ps -o etime= -p $pid 2>/dev/null | tr -d ' ')
          case "$cmd" in *"-v -E -dM"*) [[ "$et" == *:* ]] && { m=${et%%:*}; s=${et##*:}; [ $((10#$m*60+10#$s)) -gt 30 ] && kill $pid; } ;; esac
        done; sleep 5; done ) &
    WATCHDOG=$!
    trap 'kill $WATCHDOG 2>/dev/null || true' EXIT
    xcodebuild -scheme InputConfig \
        -configuration Release \
        -destination 'generic/platform=macOS' \
        -skipPackagePluginValidation \
        -derivedDataPath "$OUT/DerivedData" \
        COMPILATION_CACHE_ENABLE_CACHING=NO \
        archive \
        -archivePath "$ARCHIVE"
    kill $WATCHDOG 2>/dev/null || true

    # The project's Copy Helpers and Sign Helpers phases sign the helper
    # before Xcode seals the app, so this only checks.
    APP="$ARCHIVE/Products/Applications/InputConfig.app"
    MACOS_DIR="$APP/Contents/MacOS"

    echo "=== Verifying signatures ==="
    if codesign --verify --strict --deep "$APP" 2>&1; then
        echo "  app signature VALID"
    else
        echo "  ERROR: the app's signature does not verify"
        exit 1
    fi
    codesign -dvv "$MACOS_DIR/SteamControllerHelper" 2>&1 | /usr/bin/grep -E "Identifier|Authority"
    # The helper carries exactly app-sandbox + inherit: it runs inside the
    # app's sandbox.
    HELPER_ENTS=$(codesign -d --entitlements - --xml "$MACOS_DIR/SteamControllerHelper" 2>/dev/null)
    for KEY in com.apple.security.app-sandbox com.apple.security.inherit; do
        if ! echo "$HELPER_ENTS" | /usr/bin/grep -q "$KEY"; then
            echo "  ERROR: SteamControllerHelper lacks $KEY"
            exit 1
        fi
    done
    if echo "$HELPER_ENTS" | /usr/bin/grep -q -E "device\.usb|device\.bluetooth"; then
        echo "  ERROR: SteamControllerHelper carries its own device entitlements; it must be sandbox + inherit only"
        exit 1
    fi
    echo "  helper entitlements OK (app-sandbox + inherit)"

    echo "=== Archive ready at $ARCHIVE ==="
    echo "Open in Xcode: open \"$ARCHIVE\""
elif [ "$MODE" = "install" ]; then
    # Build a Release copy, bundle the signed helpers, and install it to
    # /Applications/InputConfig.app, a stable and properly-signed location.
    # macOS keys Accessibility / Input Monitoring grants to the app's code
    # signature (bundle id + Apple Development cert), which is identical across
    # rebuilds, so the user grants once and it sticks instead of re-prompting
    # for a fresh DerivedData build every time.
    echo "=== Building InputConfig (Release) for install ==="
    xcodebuild -scheme InputConfig \
        -configuration Release \
        -destination 'generic/platform=macOS' \
        -skipPackagePluginValidation \
        build

    SRC=$(find ~/Library/Developer/Xcode/DerivedData/InputConfig-*/Build/Products/Release -name "InputConfig.app" -maxdepth 1 2>/dev/null | head -1)
    if [ -z "$SRC" ]; then echo "Release build not found"; exit 1; fi
    DEST="/Applications/InputConfig.app"
    # Never replace the Mac App Store copy.
    if [ -e "$DEST/Contents/_MASReceipt" ]; then
        echo "Refusing: $DEST is the Mac App Store copy. Move it aside first if you mean to replace it."
        exit 1
    fi
    echo "=== Installing $SRC -> $DEST ==="
    # A previous development copy goes to the Trash rather than being deleted.
    if [ -e "$DEST" ]; then
        mv "$DEST" "$HOME/.Trash/InputConfig-dev-$(date +%Y%m%d-%H%M%S).app"
    fi
    # Copied as built, so the signature and the permission grants stay.
    ditto "$SRC" "$DEST"

    echo "=== Verifying ==="
    codesign --verify --strict "$DEST" 2>&1 && echo "  app signature VALID" || echo "  app signature check reported issues"
    codesign -dvv "$DEST/Contents/MacOS/SteamControllerHelper" 2>&1 | /usr/bin/grep -E "Identifier|flags|Authority=Apple"

    echo "=== Installed: $DEST ==="
    echo "Open: open \"$DEST\""
elif [ "$MODE" = "adhoc" ]; then
    # No Apple certificate. The Release helper phase refuses an identity of
    # "-" and skips itself when signing is off, so the app is signed here,
    # helper first. --deep would replace the helper's entitlements.
    echo "=== Building InputConfig (Release, ad-hoc) ==="
    OUT="${ADHOC_OUT:-$HOME/Library/Caches/InputConfigAdhoc}"
    mkdir -p "$OUT"
    # -derivedDataPath requires -scheme on Xcode 26. The shared scheme is
    # InputConfig.xcodeproj/xcshareddata/xcschemes/InputConfig.xcscheme.
    # Xcode 26.6 stops the large view bodies on the solver's memory limit
    # (about 512 MB). The flags are the joined form that frontend accepts.
    # arm64 only: that is the Mac this build is for, and it keeps the
    # higher solver limit from compiling two architectures at once.
    xcodebuild -project InputConfig.xcodeproj \
        -scheme InputConfig \
        -configuration Release \
        -destination 'generic/platform=macOS' \
        -skipPackagePluginValidation \
        -derivedDataPath "$OUT/DerivedData" \
        CODE_SIGNING_ALLOWED=NO \
        CODE_SIGNING_REQUIRED=NO \
        CODE_SIGN_IDENTITY="" \
        CODE_SIGN_STYLE=Manual \
        DEVELOPMENT_TEAM="" \
        ARCHS=arm64 \
        ONLY_ACTIVE_ARCH=YES \
        OTHER_SWIFT_FLAGS="-Xfrontend -solver-memory-threshold=2147483648 -Xfrontend -solver-scope-threshold=4194304 -Xfrontend -solver-trail-threshold=268435456" \
        build

    APP=$(find "$OUT/DerivedData/Build/Products" -maxdepth 2 -name "InputConfig.app" -type d | head -1)
    if [ -z "$APP" ]; then
        echo "Release build not found under $OUT/DerivedData"
        exit 1
    fi
    HELPER="$APP/Contents/MacOS/SteamControllerHelper"
    if [ ! -f "$HELPER" ]; then
        echo "SteamControllerHelper missing from $APP"
        exit 1
    fi
    xattr -cr "$APP" || true
    /usr/bin/codesign --force --sign - \
        --entitlements "$STEAM_HELPER_ENTITLEMENTS" \
        "$HELPER"
    # InputConfig-AdHoc.entitlements is the app sandbox without the restricted
    # virtual-HID entitlement, which an ad-hoc signature cannot claim.
    /usr/bin/codesign --force --sign - \
        --entitlements "InputConfig/InputConfig-AdHoc.entitlements" \
        "$APP"
    /usr/bin/codesign --verify --strict --verbose=2 "$APP"
    ZIP="$OUT/InputConfig-macos.zip"
    rm -f "$ZIP"
    ditto -c -k --keepParent "$APP" "$ZIP"
    echo "=== Ad-hoc app: $APP ==="
    echo "=== Zip: $ZIP ==="
    echo "First launch: right-click the app and choose Open (the signature is ad-hoc, not notarized)."
    echo "If macOS still blocks it: xattr -dr com.apple.quarantine \"$APP\""
else
    CONFIG="Debug"
    [ "$MODE" = "release" ] && CONFIG="Release"

    echo "=== Building InputConfig ($CONFIG) ==="
    xcodebuild -scheme InputConfig \
        -configuration "$CONFIG" \
        -destination 'generic/platform=macOS' \
        -skipPackagePluginValidation \
        build

    APP=$(find ~/Library/Developer/Xcode/DerivedData/InputConfig-*/Build/Products/$CONFIG -name "InputConfig.app" -maxdepth 1 2>/dev/null | head -1)
    if [ -n "$APP" ]; then
        echo "=== Build complete: $APP ==="
        echo "Run: open \"$APP\""
    fi
fi
