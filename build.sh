#!/bin/bash
set -e
cd "$(dirname "$0")"
APP=build/PrinterCam\ Wallpaper.app
rm -rf build; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -target arm64-apple-macos13 -o "$APP/Contents/MacOS/PrinterCamWallpaper" Sources/main.swift
swiftc -O -target x86_64-apple-macos13 -o build/x86 Sources/main.swift
lipo -create "$APP/Contents/MacOS/PrinterCamWallpaper" build/x86 -output "$APP/Contents/MacOS/PrinterCamWallpaper.u" && mv "$APP/Contents/MacOS/PrinterCamWallpaper.u" "$APP/Contents/MacOS/PrinterCamWallpaper" && rm build/x86
cat > "$APP/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>PrinterCam Wallpaper</string>
<key>CFBundleDisplayName</key><string>PrinterCam Wallpaper</string>
<key>CFBundleIdentifier</key><string>ai.verlee.printercam-wallpaper</string>
<key>CFBundleExecutable</key><string>PrinterCamWallpaper</string>
<key>CFBundleVersion</key><string>2</string><key>CFBundleShortVersionString</key><string>1.1</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
<key>NSLocalNetworkUsageDescription</key><string>PrinterCam Wallpaper connects to your Bambu Lab printer on your home network to show its camera as your desktop background.</string>
</dict></plist>
PL
codesign --force --deep -s - "$APP"
echo "built: $APP"
