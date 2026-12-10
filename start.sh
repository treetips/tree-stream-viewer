#!/bin/sh
#
# start.sh — アプリをビルドして起動する。
#
# 使い方:
#   ./start.sh             # デバッグビルドで起動
#   ./start.sh --release   # リリースビルドで起動
set -eu

cd "$(dirname "$0")"

CONFIGURATION="Debug"
if [ "${1:-}" = "--release" ]; then
    CONFIGURATION="Release"
fi

if ! command -v xcodebuild >/dev/null 2>&1; then
    echo "error: xcodebuild が見つかりません。Xcode をインストールしてください。" >&2
    exit 1
fi

echo "==> Building (${CONFIGURATION})..."
xcodebuild -project TreeStreamViewer.xcodeproj -scheme TreeStreamViewer -configuration "${CONFIGURATION}" build CODE_SIGNING_ALLOWED=NO

APP_PATH="$(xcodebuild -project TreeStreamViewer.xcodeproj -scheme TreeStreamViewer -configuration "${CONFIGURATION}" -showBuildSettings 2>/dev/null | awk -F' = ' '/ BUILT_PRODUCTS_DIR/{print $2}')/TreeStreamViewer.app"
if [ ! -d "${APP_PATH}" ]; then
    APP_PATH="$(find ~/Library/Developer/Xcode/DerivedData -path "*Build/Products/${CONFIGURATION}/TreeStreamViewer.app" -print -quit)"
fi

echo "==> Launching..."
exec open "${APP_PATH}"