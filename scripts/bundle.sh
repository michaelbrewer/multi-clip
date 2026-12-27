#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_DIR="$DIST_DIR/MultiClip.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
ICON_SRC="$ROOT_DIR/Assets/AppIcon.png"

INSTALL=false
MAKE_DMG=false
UNIVERSAL=false

for arg in "$@"; do
    case "$arg" in
        --install) INSTALL=true ;;
        --dmg) MAKE_DMG=true ;;
        --universal) UNIVERSAL=true ;;
        -h|--help)
            echo "Usage: $0 [--install] [--dmg] [--universal]"
            echo "  --install    Install MultiClip.app to /Applications and link mclip CLI"
            echo "  --dmg        Package dist/MultiClip-<version>.dmg + .sha256 (notarizes if NOTARY_PROFILE is set)"
            echo "  --universal  Build universal binaries (arm64 + x86_64)"
            echo "Env: VERSION, BUILD_NUMBER, SIGN_IDENTITY, NOTARY_PROFILE, NOTARY_KEYCHAIN"
            exit 0
            ;;
        *)
            echo "Unknown option: $arg" >&2
            exit 1
            ;;
    esac
done

VERSION="${VERSION:-$(tr -d '[:space:]' < "$ROOT_DIR/VERSION")}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"

CLEANUP_DIRS=()
cleanup() {
    if (( ${#CLEANUP_DIRS[@]} > 0 )); then
        rm -rf "${CLEANUP_DIRS[@]}"
    fi
}
trap cleanup EXIT

cd "$ROOT_DIR"

# Fallback to Xcode's MacOSX.sdk only if the default SDK lookup fails (e.g. broken CLT symlink).
if [[ -z "${SDKROOT:-}" ]] && ! xcrun --show-sdk-version >/dev/null 2>&1; then
    if [[ -d "/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk" ]]; then
        export SDKROOT="/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
    fi
fi

# Resolve signing identity:
# - For --dmg: prefer Developer ID Application; otherwise ad-hoc (-) so DMGs never ship signed with a personal Apple Development cert.
# - For local build/--install: prefer Apple Development, then Developer ID, then ad-hoc (-).
if [[ -z "${SIGN_IDENTITY:-}" ]]; then
    IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
    if $MAKE_DMG; then
        SIGN_IDENTITY="$(printf '%s\n' "$IDENTITIES" | awk -F'"' '/Developer ID Application:/ {print $2; exit}')"
    else
        SIGN_IDENTITY="$(printf '%s\n' "$IDENTITIES" | awk -F'"' '/Apple Development:/ {print $2; exit}')"
        if [[ -z "${SIGN_IDENTITY:-}" ]]; then
            SIGN_IDENTITY="$(printf '%s\n' "$IDENTITIES" | awk -F'"' '/Developer ID Application:/ {print $2; exit}')"
        fi
    fi
    if [[ -z "${SIGN_IDENTITY:-}" ]]; then
        SIGN_IDENTITY="-"
    fi
fi

if [[ -n "${NOTARY_PROFILE:-}" && "$SIGN_IDENTITY" != Developer\ ID\ Application:* ]]; then
    echo "Error: NOTARY_PROFILE requires a 'Developer ID Application:' SIGN_IDENTITY (got: $SIGN_IDENTITY)" >&2
    exit 1
fi

echo "Building release binaries (version $VERSION, universal=$UNIVERSAL)..."
if $UNIVERSAL; then
    swift build -c release --arch arm64 --arch x86_64
    BIN_DIR="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"
else
    swift build -c release
    BIN_DIR="$(swift build -c release --show-bin-path)"
fi

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_DIR/MultiClipApp" "$MACOS_DIR/MultiClipApp"
cp "$BIN_DIR/mclip" "$MACOS_DIR/mclip"
chmod +x "$MACOS_DIR/MultiClipApp" "$MACOS_DIR/mclip"

if [[ -f "$ROOT_DIR/LICENSE" ]]; then
    cp "$ROOT_DIR/LICENSE" "$RESOURCES_DIR/LICENSE"
fi

if [[ -f "$ICON_SRC" ]]; then
    echo "Compiling Assets.car and AppIcon.icns..."
    TMP_ICON_DIR="$(mktemp -d)"
    CLEANUP_DIRS+=("$TMP_ICON_DIR")
    APPICONSET="$TMP_ICON_DIR/Assets.xcassets/AppIcon.appiconset"
    mkdir -p "$APPICONSET"

    cat > "$TMP_ICON_DIR/Assets.xcassets/Contents.json" << 'JSON'
{ "info": { "author": "xcode", "version": 1 } }
JSON

    for size in 16 32 128 256 512; do
        sips -z "$size" "$size" "$ICON_SRC" --out "$APPICONSET/icon_${size}x${size}.png" >/dev/null
        double=$((size * 2))
        sips -z "$double" "$double" "$ICON_SRC" --out "$APPICONSET/icon_${size}x${size}@2x.png" >/dev/null
    done

    cat > "$APPICONSET/Contents.json" << 'JSON'
{
  "images": [
    { "filename": "icon_16x16.png",     "idiom": "mac", "scale": "1x", "size": "16x16" },
    { "filename": "icon_16x16@2x.png",  "idiom": "mac", "scale": "2x", "size": "16x16" },
    { "filename": "icon_32x32.png",     "idiom": "mac", "scale": "1x", "size": "32x32" },
    { "filename": "icon_32x32@2x.png",  "idiom": "mac", "scale": "2x", "size": "32x32" },
    { "filename": "icon_128x128.png",   "idiom": "mac", "scale": "1x", "size": "128x128" },
    { "filename": "icon_128x128@2x.png","idiom": "mac", "scale": "2x", "size": "128x128" },
    { "filename": "icon_256x256.png",   "idiom": "mac", "scale": "1x", "size": "256x256" },
    { "filename": "icon_256x256@2x.png","idiom": "mac", "scale": "2x", "size": "256x256" },
    { "filename": "icon_512x512.png",   "idiom": "mac", "scale": "1x", "size": "512x512" },
    { "filename": "icon_512x512@2x.png","idiom": "mac", "scale": "2x", "size": "512x512" }
  ],
  "info": { "author": "xcode", "version": 1 }
}
JSON

    # Compile Assets.car + AppIcon.icns for macOS 26/27 IconServices & System Settings.
    if xcrun --find actool >/dev/null 2>&1; then
        xcrun actool "$TMP_ICON_DIR/Assets.xcassets" \
            --compile "$RESOURCES_DIR" \
            --platform macosx \
            --target-device mac \
            --minimum-deployment-target 14.0 \
            --app-icon AppIcon \
            --output-partial-info-plist "$TMP_ICON_DIR/partial.plist" >/dev/null || true
    fi

    if [[ ! -f "$RESOURCES_DIR/AppIcon.icns" ]]; then
        cp -R "$APPICONSET" "$TMP_ICON_DIR/AppIcon.iconset"
        rm -f "$TMP_ICON_DIR/AppIcon.iconset/Contents.json"
        iconutil -c icns "$TMP_ICON_DIR/AppIcon.iconset" -o "$RESOURCES_DIR/AppIcon.icns"
    fi
fi

cat > "$CONTENTS_DIR/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>MultiClipApp</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIconName</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>io.github.michaelbrewer.multi-clip</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>MultiClip</string>
    <key>CFBundleDisplayName</key>
    <string>MultiClip</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

SIGN_ARGS=(--force --sign "$SIGN_IDENTITY")
if [[ "$SIGN_IDENTITY" != "-" ]]; then
    SIGN_ARGS+=(--options runtime --timestamp)
fi

echo "Signing with: $SIGN_IDENTITY"
codesign "${SIGN_ARGS[@]}" "$MACOS_DIR/mclip"
codesign "${SIGN_ARGS[@]}" "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"

echo "Built: $APP_DIR"
echo "CLI:   $MACOS_DIR/mclip"

if $MAKE_DMG; then
    DMG_PATH="$DIST_DIR/MultiClip-${VERSION}.dmg"
    STAGING="$(mktemp -d)"
    CLEANUP_DIRS+=("$STAGING")

    ditto "$APP_DIR" "$STAGING/MultiClip.app"
    ln -s /Applications "$STAGING/Applications"
    rm -f "$DMG_PATH" "${DMG_PATH}.sha256"
    hdiutil create -volname "MultiClip" -srcfolder "$STAGING" -ov -format UDZO "$DMG_PATH" >/dev/null

    if [[ "$SIGN_IDENTITY" != "-" ]]; then
        codesign --force --sign "$SIGN_IDENTITY" --timestamp "$DMG_PATH"
    fi
    if [[ -n "${NOTARY_PROFILE:-}" ]]; then
        echo "Submitting $DMG_PATH for notarization..."
        NOTARY_ARGS=(--keychain-profile "$NOTARY_PROFILE" --wait)
        if [[ -n "${NOTARY_KEYCHAIN:-}" ]]; then
            NOTARY_ARGS+=(--keychain "$NOTARY_KEYCHAIN")
        fi
        xcrun notarytool submit "$DMG_PATH" "${NOTARY_ARGS[@]}"
        xcrun stapler staple "$DMG_PATH"
        xcrun stapler validate "$DMG_PATH"
    fi

    (cd "$DIST_DIR" && shasum -a 256 "$(basename "$DMG_PATH")" > "$(basename "$DMG_PATH").sha256")
    echo "Packaged DMG: $DMG_PATH"
fi

if $INSTALL; then
    TARGET_APP="/Applications/MultiClip.app"
    echo "Installing to $TARGET_APP..."
    pkill -x MultiClipApp 2>/dev/null || true
    for _ in {1..30}; do
        pgrep -x MultiClipApp >/dev/null 2>&1 || break
        sleep 0.1
    done
    rm -rf "$TARGET_APP"
    ditto "$APP_DIR" "$TARGET_APP"
    touch "$TARGET_APP"
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$TARGET_APP" 2>/dev/null || true

    LINK_DIR="/usr/local/bin"
    if [[ ! -w "$LINK_DIR" ]]; then
        LINK_DIR="$HOME/.local/bin"
        mkdir -p "$LINK_DIR"
    fi
    ln -sf "$TARGET_APP/Contents/MacOS/mclip" "$LINK_DIR/mclip"
    echo "Linked mclip -> $LINK_DIR/mclip"
    echo "Launch with: open /Applications/MultiClip.app"
fi
