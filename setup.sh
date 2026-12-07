#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
VERSION="1.1.1"
LABEL="local.app-grid"
BUILT="$ROOT/build/AppGrid.app"
APP="$HOME/Applications/AppGrid.app"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
DOMAIN="gui/$(id -u)"
IDENTITY="${CODESIGN_IDENTITY:-Local Code Signing}"

apply=false
build_only=false
uninstall=false
for arg in "$@"; do
  case "$arg" in
    --apply) apply=true ;;
    --build) build_only=true ;;
    --uninstall) uninstall=true ;;
    *) echo "不明な引数: $arg" >&2; exit 2 ;;
  esac
done

loaded() { launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1; }
has_identity() { security find-identity -p codesigning | grep -F "\"$IDENTITY\"" >/dev/null; }

if $uninstall; then
  echo "解除: $DOMAIN/$LABEL"
  echo "削除: $PLIST"
  echo "削除: $APP"
  $apply || { echo "(ドライラン。実行するには --apply を付ける)"; exit 0; }
  loaded && launchctl bootout "$DOMAIN/$LABEL"
  rm -f "$PLIST"
  osascript -e 'tell application id "local.app-grid" to quit' >/dev/null 2>&1 || true
  rm -rf "$APP"
  echo "解除しました(Dock に置いたアイコンは手で外してください)"
  exit 0
fi

XCODE_DEVELOPER="/Applications/Xcode.app/Contents/Developer"

build() {
  if [ -z "${DEVELOPER_DIR:-}" ] && [ -d "$XCODE_DEVELOPER" ]; then
    export DEVELOPER_DIR="$XCODE_DEVELOPER"
  fi
  xcrun --find swiftc >/dev/null 2>&1 || { echo "swiftc が見つかりません。Xcode を入れてください" >&2; exit 1; }
  rm -rf "$BUILT"
  mkdir -p "$BUILT/Contents/MacOS" "$BUILT/Contents/Resources"
  xcrun swiftc -O -target arm64-apple-macos14.0 "$ROOT/app-grid.swift" -o "$BUILT/Contents/MacOS/AppGrid"
  sed "s|{{VERSION}}|$VERSION|g" "$ROOT/resources/Info.plist" > "$BUILT/Contents/Info.plist"
  plutil -lint "$BUILT/Contents/Info.plist" >/dev/null

  local iconset="$ROOT/build/AppGrid.iconset"
  rm -rf "$iconset" && mkdir -p "$iconset"
  for s in 16 32 128 256 512; do
    rsvg-convert -w $s -h $s "$ROOT/resources/icon.svg" -o "$iconset/icon_${s}x${s}.png"
    rsvg-convert -w $((s * 2)) -h $((s * 2)) "$ROOT/resources/icon.svg" -o "$iconset/icon_${s}x${s}@2x.png"
  done
  iconutil -c icns "$iconset" -o "$BUILT/Contents/Resources/AppGrid.icns"

  if has_identity; then
    codesign --force -s "$IDENTITY" -i "$LABEL" "$BUILT"
  else
    codesign --force -s - -i "$LABEL" "$BUILT"
  fi
}

echo "ビルド: $ROOT/app-grid.swift → $BUILT"
if has_identity; then
  echo "署名:   証明書「${IDENTITY}」(識別子 $LABEL)"
else
  echo "署名:   証明書「${IDENTITY}」がないため、アドホック署名"
fi
if $build_only; then
  build
  echo "ビルドしました: $BUILT"
  exit 0
fi
echo "配置:   $APP"
echo "登録:   $PLIST(ログイン時に裏で起動しておく)"
$apply || { echo "(ドライラン。実行するには --apply を付ける。ビルドだけなら --build)"; exit 0; }

build

osascript -e 'tell application id "local.app-grid" to quit' >/dev/null 2>&1 || true
for _ in {1..50}; do pgrep -f "$APP/Contents/MacOS/AppGrid" >/dev/null || break; sleep 0.1; done
mkdir -p "$(dirname "$APP")"
rm -rf "$APP"
ditto "$BUILT" "$APP"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP"

mkdir -p "$(dirname "$PLIST")"
sed -e "s|{{LABEL}}|$LABEL|" -e "s|{{APP}}|$APP|" "$ROOT/local.app-grid.plist.template" > "$PLIST"
plutil -lint "$PLIST" >/dev/null
if loaded; then
  launchctl bootout "$DOMAIN/$LABEL"
  for _ in {1..50}; do loaded || break; sleep 0.1; done
fi
launchctl bootstrap "$DOMAIN" "$PLIST"

echo "インストールしました: $APP"
echo "Dock に置くには: Finder で $APP を Dock へドラッグ"
