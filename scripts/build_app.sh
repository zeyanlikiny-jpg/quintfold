#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

echo "==> [1/5] Building Release executable with SwiftPM..."
if [ "${UNIVERSAL:-0}" = "1" ]; then
    swift build -c release --arch arm64 --arch x86_64
    BIN_DIR="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"
else
    swift build -c release
    BIN_DIR="$(swift build -c release --show-bin-path)"
fi

BIN_PATH="$BIN_DIR/Quintfold"
APP_VERSION="${APP_VERSION:-1.0.0}"
APP_BUILD="${APP_BUILD:-1}"
APP_NAME="Quintfold.app"
DIST_DIR="$ROOT_DIR/dist"
BUNDLE_DIR="$DIST_DIR/$APP_NAME"
CONTENTS_DIR="$BUNDLE_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RES_DIR="$CONTENTS_DIR/Resources"

rm -rf "$BUNDLE_DIR"
mkdir -p "$MACOS_DIR" "$RES_DIR"

echo "==> [2/5] Generating Retina squircle AppIcon.icns..."
ICONSET_DIR="$ROOT_DIR/.build/AppIcon.iconset"
rm -rf "$ICONSET_DIR"
mkdir -p "$ICONSET_DIR"

swift - "$ICONSET_DIR" << 'SWIFT_ICON'
import AppKit
import CoreGraphics
import Foundation

let outDir = CommandLine.arguments[1]

func renderIcon(pixelSize: Int) -> Data? {
    let s = CGFloat(pixelSize)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { return nil }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    guard let cg = NSGraphicsContext.current?.cgContext else { return nil }

    // macOS squircle padding (~10% inset)
    let pad = s * 0.095
    let rect = CGRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
    let radius = rect.width * 0.225
    let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)

    // Deep midnight sapphire-to-indigo gradient background
    path.addClip()
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bgColors = [
        CGColor(red: 0.09, green: 0.14, blue: 0.28, alpha: 1.0),
        CGColor(red: 0.16, green: 0.29, blue: 0.62, alpha: 1.0),
        CGColor(red: 0.11, green: 0.56, blue: 0.78, alpha: 1.0)
    ] as CFArray
    if let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.55, 1.0]) {
        cg.drawLinearGradient(
            grad,
            start: CGPoint(x: rect.minX, y: rect.minY),
            end: CGPoint(x: rect.maxX, y: rect.maxY),
            options: []
        )
    }

    // Inner glass rim
    NSColor(calibratedWhite: 1.0, alpha: 0.28).setStroke()
    path.lineWidth = max(1.0, s * 0.015)
    path.stroke()

    // Draw 2x2 glowing app tiles + active green dot representing Pinned + Running Hub
    let gridArea = rect.insetBy(dx: rect.width * 0.21, dy: rect.height * 0.21)
    let gap = gridArea.width * 0.13
    let tileSize = (gridArea.width - gap) / 2.0
    let tileRadius = tileSize * 0.26

    let tileColors: [NSColor] = [
        NSColor(calibratedRed: 0.36, green: 0.84, blue: 1.00, alpha: 0.96),
        NSColor(calibratedRed: 1.00, green: 0.64, blue: 0.28, alpha: 0.95),
        NSColor(calibratedRed: 0.30, green: 0.92, blue: 0.62, alpha: 0.96),
        NSColor(calibratedRed: 0.94, green: 0.96, blue: 1.00, alpha: 0.88)
    ]

    let coords = [
        CGPoint(x: gridArea.minX, y: gridArea.minY + tileSize + gap),
        CGPoint(x: gridArea.minX + tileSize + gap, y: gridArea.minY + tileSize + gap),
        CGPoint(x: gridArea.minX, y: gridArea.minY),
        CGPoint(x: gridArea.minX + tileSize + gap, y: gridArea.minY)
    ]

    for (i, origin) in coords.enumerated() {
        let tRect = CGRect(origin: origin, size: CGSize(width: tileSize, height: tileSize))
        let tPath = NSBezierPath(roundedRect: tRect, xRadius: tileRadius, yRadius: tileRadius)
        tileColors[i].setFill()
        tPath.fill()
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

let sizes: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (filename, px) in sizes {
    if let data = renderIcon(pixelSize: px) {
        try data.write(to: URL(fileURLWithPath: "\(outDir)/\(filename)"))
    }
}
SWIFT_ICON

iconutil -c icns "$ICONSET_DIR" -o "$RES_DIR/AppIcon.icns"

echo "==> [3/5] Packaging $APP_NAME bundle..."
cp "$BIN_PATH" "$MACOS_DIR/Quintfold"
chmod +x "$MACOS_DIR/Quintfold"

cat > "$CONTENTS_DIR/Info.plist" << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>zh-Hans</string>
    </array>
    <key>CFBundleDisplayName</key>
    <string>Quintfold</string>
    <key>CFBundleExecutable</key>
    <string>Quintfold</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.kenny.quintfold</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Quintfold</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSAppleEventsUsageDescription</key>
    <string>Quintfold 需要读取浏览器（Safari、Chrome、Comet 等）每个窗口的标签页标题与网址，并在你点选时切换到对应标签页。</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

# Per-language Info.plist strings: the system permission prompts follow the app language (语言 Language menu)
mkdir -p "$RES_DIR/en.lproj" "$RES_DIR/zh-Hans.lproj"
cat > "$RES_DIR/en.lproj/InfoPlist.strings" << 'STRINGS'
"CFBundleDisplayName" = "Quintfold";
"CFBundleName" = "Quintfold";
"NSAppleEventsUsageDescription" = "Quintfold reads the title and address of each tab in your browsers (Safari, Chrome, Comet and others) and switches to the tab you pick.";
STRINGS
cat > "$RES_DIR/zh-Hans.lproj/InfoPlist.strings" << 'STRINGS'
"CFBundleDisplayName" = "Quintfold";
"CFBundleName" = "Quintfold";
"NSAppleEventsUsageDescription" = "Quintfold 需要读取浏览器（Safari、Chrome、Comet 等）每个窗口的标签页标题与网址，并在你点选时切换到对应标签页。";
STRINGS

/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $APP_VERSION" "$CONTENTS_DIR/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $APP_BUILD" "$CONTENTS_DIR/Info.plist"

SIGN_IDENTITY="${CODESIGN_IDENTITY:-}"
if [ -z "$SIGN_IDENTITY" ]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -n 1 || true)"
fi
if [ -n "$SIGN_IDENTITY" ]; then
    echo "Signing with Developer ID..."
    codesign --force --deep --sign "$SIGN_IDENTITY" "$BUNDLE_DIR" \
        || codesign --force --deep --timestamp=none --sign "$SIGN_IDENTITY" "$BUNDLE_DIR"
else
    echo "Signing ad-hoc..."
    codesign --force --deep --sign - "$BUNDLE_DIR"
fi

if [ "${NO_INSTALL:-0}" = "1" ]; then
    echo "Done! Packaged at $BUNDLE_DIR (skipped /Applications install)"
    exit 0
fi

echo "==> [4/5] Installing to /Applications/$APP_NAME..."
killall Quintfold 2>/dev/null || true
# Renamed from App集中 (com.kenny.apphub): stop and remove the old build so two hubs don't both answer the pinch
killall AppHub 2>/dev/null || true
sleep 0.3
LEGACY_APP="/Applications/App集中.app"
if [ -d "$LEGACY_APP" ]; then
    echo "    Removing legacy $LEGACY_APP (settings carry over on first launch)"
    rm -rf "$LEGACY_APP"
fi
rm -rf "/Applications/$APP_NAME"
cp -R "$BUNDLE_DIR" "/Applications/$APP_NAME"

# The user switched the system pinch back on in Quintfold (「屏蔽系统自带五指聚焦搜索」 off): leave it alone
KEEP_SYSTEM_PINCH="$(defaults read com.kenny.quintfold com.kenny.quintfold.userKeepsSystemPinch 2>/dev/null \
    || defaults read com.kenny.apphub com.kenny.apphub.userKeepsSystemPinch 2>/dev/null || true)"
if [ "$KEEP_SYSTEM_PINCH" = "1" ]; then
    echo "==> [5/5] Keeping the system 4/5-finger pinch gesture (switched back on by the user)"
else
echo "==> [5/5] Blocking conflicting inward Spotlight Apps / Launchpad pinch while preserving five-finger spread (Show Desktop)..."
defaults write com.apple.AppleMultitouchTrackpad TrackpadFourFingerPinchGesture -int 2
defaults write com.apple.AppleMultitouchTrackpad TrackpadFiveFingerPinchGesture -int 2
defaults -currentHost write com.apple.AppleMultitouchTrackpad TrackpadFourFingerPinchGesture -int 2
defaults -currentHost write com.apple.AppleMultitouchTrackpad TrackpadFiveFingerPinchGesture -int 2
defaults write com.apple.driver.AppleBluetoothMultitouch.trackpad TrackpadFourFingerPinchGesture -int 2
defaults write com.apple.driver.AppleBluetoothMultitouch.trackpad TrackpadFiveFingerPinchGesture -int 2
defaults -currentHost write com.apple.driver.AppleBluetoothMultitouch.trackpad TrackpadFourFingerPinchGesture -int 2
defaults -currentHost write com.apple.driver.AppleBluetoothMultitouch.trackpad TrackpadFiveFingerPinchGesture -int 2
defaults -currentHost write -g TrackpadFourFingerPinchGesture -int 2
defaults -currentHost write -g TrackpadFiveFingerPinchGesture -int 2
defaults write com.apple.spotlight trackpadAppBrowseEnabled -bool false
defaults write com.apple.dock showLaunchpadGestureEnabled -int 0
defaults write com.apple.dock showDesktopGestureEnabled -bool true
if [ -x /System/Library/PrivateFrameworks/SystemAdministration.framework/Versions/A/Resources/activateSettings ]; then
    /System/Library/PrivateFrameworks/SystemAdministration.framework/Versions/A/Resources/activateSettings -u
fi
fi

echo "Done! Installed at /Applications/$APP_NAME and $BUNDLE_DIR"
