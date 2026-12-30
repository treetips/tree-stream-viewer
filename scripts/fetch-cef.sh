#!/bin/zsh
# CEF（Chromium Embedded Framework）のプロプライエタリコーデック付きビルドを固定バージョンで取得し、
# libcef_dll_wrapper をビルドして Vendor/CEF/current を用意する。冪等。
set -euo pipefail

VERSION="158.0.7+g8900448+chromium-158.0.8127.108"
VERSION_URL_ENCODED="${VERSION//+/%2B}"
# プロプライエタリコーデック（H.264/AAC/HEVC）付きビルドを anomalyco/cef-builds から取得する。
# 公式ビルドには H.264/AAC が含まれず、YouTube の一部配信で再生できないため。
# 配布者は当該コーデックの特許ライセンスに責任を負う点に注意（配布元のリリースノート参照）。
if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "error: macOS is required" >&2
  exit 1
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VENDOR="$ROOT/Vendor/CEF"

case "$(uname -m)" in
  arm64)
    PLATFORM="macosarm64"
    EXPECTED_SHA256="cdf694e055f7158de553ce39f71d65f69cba7f315092114ae72fa6dba66a72da"
    ;;
  x86_64)
    PLATFORM="macosx64"
    EXPECTED_SHA256="6298cc61ccd8778ab3a9ac5e7b7727ccb4db05133f3f3fe7aff8c48c80e51b87"
    ;;
  *)
    echo "error: unsupported architecture: $(uname -m)" >&2
    exit 1
    ;;
esac

ARCHIVE="cef_binary_${VERSION}_${PLATFORM}_minimal.tar.bz2"
DIR="$VENDOR/cef_binary_${VERSION}_${PLATFORM}_minimal"
WRAPPER="$DIR/build-wrapper/libcef_dll_wrapper/libcef_dll_wrapper.a"

STAMP="$DIR/.fetch-cef-complete"
if [[ -f "$STAMP" && "$(cat "$STAMP")" == "$EXPECTED_SHA256" && -f "$WRAPPER" && -f "$DIR/Release/Chromium Embedded Framework.framework/Chromium Embedded Framework" ]]; then
  rm -rf "$VENDOR/current"
  ln -sfn "$(basename "$DIR")" "$VENDOR/current"
  echo "CEF ready: $DIR"
  exit 0
fi

DOWNLOAD_CACHE="$ROOT/Vendor/.cef-download-cache"
mkdir -p "$DOWNLOAD_CACHE"
ARCHIVE_PATH="$DOWNLOAD_CACHE/$ARCHIVE"
NEED_DOWNLOAD=true
if [[ -f "$ARCHIVE_PATH" ]] && [[ "$(shasum -a 256 "$ARCHIVE_PATH" | awk '{print $1}')" == "$EXPECTED_SHA256" ]]; then
  NEED_DOWNLOAD=false
fi
if [[ "$NEED_DOWNLOAD" == true ]]; then
  TMP_ARCHIVE="$DOWNLOAD_CACHE/$ARCHIVE.tmp.$$"
  trap 'rm -f "$TMP_ARCHIVE"' EXIT
  echo "Downloading $ARCHIVE ..."
  curl -L --fail --retry 3 -o "$TMP_ARCHIVE" "https://github.com/anomalyco/cef-builds/releases/download/$VERSION_URL_ENCODED/$ARCHIVE"
  ACTUAL_SHA256="$(shasum -a 256 "$TMP_ARCHIVE" | awk '{print $1}')"
  if [[ "$ACTUAL_SHA256" != "$EXPECTED_SHA256" ]]; then
    echo "error: SHA256 mismatch for $ARCHIVE (expected $EXPECTED_SHA256, got $ACTUAL_SHA256)" >&2
    exit 1
  fi
  mv "$TMP_ARCHIVE" "$ARCHIVE_PATH"
  trap - EXIT
fi

mkdir -p "$VENDOR"
rm -rf "$DIR"
tar -xf "$ARCHIVE_PATH" -C "$VENDOR"

echo "Building libcef_dll_wrapper ..."
cmake -S "$DIR" -B "$DIR/build-wrapper" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
  -DCMAKE_OSX_ARCHITECTURES="$(uname -m)" > /dev/null
cmake --build "$DIR/build-wrapper" --target libcef_dll_wrapper -j "$(sysctl -n hw.ncpu)"

rm -rf "$VENDOR/current"
ln -sfn "$(basename "$DIR")" "$VENDOR/current"
printf %s "$EXPECTED_SHA256" > "$STAMP"
# 旧バージョンの展開残骸を片付ける（キャッシュの肥大化防止）。
for OLD_DIR in "$VENDOR"/cef_binary_*; do
  if [[ "$OLD_DIR" != "$DIR" ]]; then
    rm -rf "$OLD_DIR"
  fi
done
echo "CEF ready: $DIR"
