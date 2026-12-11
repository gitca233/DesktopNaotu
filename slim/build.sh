#!/bin/bash
# build.sh - builds SlimNaotu.app (Swift native shell + original front-end).
#
# SLIM-CHANGES: replaces the electron-packager step. The Electron runtime
# (~240 MB) is swapped for a native AppKit/WKWebView shell (~5 MB total).
#
# Usage:  ./slim/build.sh [output-dir]
#   default output: ../OutApp/SlimNaotu.app
#
# Requirements: Xcode Command Line Tools (swiftc), node (for the front-end
# build), bower dependencies installed once via `npx bower install`.

set -euo pipefail

SLIM_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SLIM_DIR/.." && pwd)"
OUT_DIR="${1:-$ROOT/../OutApp}"
APP="$OUT_DIR/SlimNaotu.app"

echo ">>> 1/5 构建前端 dist ..."
(cd "$ROOT" && node build.js > /dev/null)

echo ">>> 2/5 准备 .app 结构 ..."
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp -R "$ROOT/dist" "$APP/Contents/Resources/web_dist_tmp"
mkdir -p "$APP/Contents/Resources/web"
mv "$APP/Contents/Resources/web_dist_tmp" "$APP/Contents/Resources/web/dist"

echo ">>> 3/5 编译 Swift 源码 ..."
# shellcheck disable=SC2046
swiftc -O -swift-version 5 \
    -o "$APP/Contents/MacOS/SlimNaotu" \
    "$SLIM_DIR"/Sources/*.swift \
    -framework Cocoa -framework WebKit -framework Network

echo ">>> 4/5 写入 Info.plist 与图标 ..."
cp "$SLIM_DIR/Info.plist" "$APP/Contents/Info.plist"
if [ -f "$ROOT/app/static/favicon.icns" ]; then
    cp "$ROOT/app/static/favicon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi

echo ">>> 5/5 ad-hoc 签名 ..."
codesign --force --deep --sign - "$APP" > /dev/null 2>&1 || \
    echo "    (ad-hoc signing skipped)"

echo
echo "完成: $APP"
echo "体积: $(du -sh "$APP" | cut -f1)"
