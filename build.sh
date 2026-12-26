#!/bin/bash
# Şarkı Sözleri — derle, ~/Applications'a kur ve aç.
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="SarkiSozleri"
APP="build/$APP_NAME.app"

if ! command -v swiftc >/dev/null 2>&1; then
  echo "Swift derleyicisi bulunamadı. Önce şunu çalıştır:  xcode-select --install"
  exit 1
fi

echo "→ Derleniyor..."
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -parse-as-library \
  -target "$(uname -m)-apple-macos13.0" \
  Sources/main.swift \
  -o "$APP/Contents/MacOS/$APP_NAME"

cp Info.plist "$APP/Contents/Info.plist"
codesign --force -s - "$APP" >/dev/null 2>&1 || true

echo "→ Kuruluyor: ~/Applications/$APP_NAME.app"
pkill -x "$APP_NAME" 2>/dev/null || true
mkdir -p "$HOME/Applications"
rm -rf "$HOME/Applications/$APP_NAME.app"
cp -R "$APP" "$HOME/Applications/"

open "$HOME/Applications/$APP_NAME.app"
echo "✓ Hazır! Menü çubuğundaki konuşma balonu simgesinden ayarlara ulaşabilirsin."
