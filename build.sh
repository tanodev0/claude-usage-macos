#!/bin/bash
# Compila ClaudeUso.app (requiere Command Line Tools: xcode-select --install)
set -euo pipefail
cd "$(dirname "$0")"

APP="ClaudeUso.app"
ARCH="$(uname -m)"   # arm64 (Apple Silicon) o x86_64 (Intel)

echo "Compilando para ${ARCH}..."
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O -parse-as-library -swift-version 5 \
  -target "${ARCH}-apple-macos13.0" \
  ClaudeUso.swift -o "$APP/Contents/MacOS/ClaudeUso"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>ClaudeUso</string>
  <key>CFBundleDisplayName</key><string>Claude Uso</string>
  <key>CFBundleIdentifier</key><string>local.claudeuso.menubar</string>
  <key>CFBundleExecutable</key><string>ClaudeUso</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP" >/dev/null 2>&1 || true

# Con --no-install solo compila (lo usa la comprobacion de GitHub Actions)
if [ "${1:-}" = "--no-install" ]; then
  echo "Compilada: $(pwd)/${APP}"
  exit 0
fi

# Instala en /Applications (o ~/Applications si no hay permisos)
DEST="/Applications"
if [ ! -w "$DEST" ]; then
  DEST="$HOME/Applications"
  mkdir -p "$DEST"
fi

pkill -x ClaudeUso 2>/dev/null || true
sleep 1
rm -rf "${DEST:?}/${APP}"
cp -R "$APP" "$DEST/"

echo "Instalada en: ${DEST}/${APP}"
open "${DEST}/${APP}"
echo "Abierta. Se iniciara sola al encender el Mac (puedes cambiarlo en su panel)."
