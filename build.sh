#!/bin/bash
# ストレージ・メモリ実表示 — ビルドスクリプト（Xcode不要）
set -e
cd "$(dirname "$0")"

APP="ストレージ・メモリ実表示.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "==> 本体をコンパイル"
swiftc -O -target arm64-apple-macos12 -o "$APP/Contents/MacOS/SysTrue" main.swift -framework Cocoa

echo "==> アイコンを生成"
rm -rf AppIcon.iconset && mkdir -p AppIcon.iconset
swift makeicon.swift AppIcon.iconset
iconutil -c icns AppIcon.iconset -o AppIcon.icns
cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

echo "==> Info.plist を配置"
cp Info.plist "$APP/Contents/Info.plist"

echo "==> 署名（アドホック）"
codesign -s - --force --timestamp=none "$APP"

echo "完了: $APP"
echo "  ~/Applications に置いて起動してください。"
