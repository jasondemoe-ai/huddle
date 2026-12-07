#!/bin/bash
# Builds Huddle.app and installs it to ~/Applications.
#   scripts/build-app.sh            build + install
#   scripts/build-app.sh --no-install
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"

# The macOS 27 SDK in the Command Line Tools lacks SwiftUI's macro plugin; the 26.5 SDK works.
for sdk in MacOSX26.5.sdk MacOSX26.sdk; do
  if [ -d "/Library/Developer/CommandLineTools/SDKs/$sdk" ]; then export SDKROOT="/Library/Developer/CommandLineTools/SDKs/$sdk"; break; fi
done
if xcode-select -p 2>/dev/null | grep -q Xcode.app; then unset SDKROOT; fi

echo "→ Compiling"
swift build -c release --product Huddle 2>&1 | grep -E "error|warning: unre|Compiling|Build complete" || true
BIN="$(swift build -c release --product Huddle --show-bin-path)/Huddle"
[ -x "$BIN" ] || { echo "Build failed"; exit 1; }

APP="$ROOT/build/Huddle.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Huddle"
cp Resources/Info.plist "$APP/Contents/Info.plist"

echo "→ Icon"
ICONSET="$ROOT/build/AppIcon.iconset"
if [ ! -f "$ROOT/build/AppIcon.icns" ] || [ scripts/make-icon.swift -nt "$ROOT/build/AppIcon.icns" ]; then
  rm -rf "$ICONSET"
  swift scripts/make-icon.swift "$ICONSET" >/dev/null
  iconutil -c icns "$ICONSET" -o "$ROOT/build/AppIcon.icns"
fi
cp "$ROOT/build/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

echo "→ Signing"
# A local signing identity keeps macOS permissions (Full Disk Access, Contacts, Automation)
# across rebuilds. It lives only in this project's .signing folder.
SIGN_DIR="$ROOT/.signing"
KC="$SIGN_DIR/huddle-signing.keychain-db"
KC_PASS="huddle-local"
ID_NAME="Huddle Local Signing"
if [ ! -f "$KC" ]; then
  mkdir -p "$SIGN_DIR"
  cat > "$SIGN_DIR/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $ID_NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF
  openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$SIGN_DIR/cert.cnf" \
    -keyout "$SIGN_DIR/key.pem" -out "$SIGN_DIR/cert.pem" 2>/dev/null
  LEGACY=""; openssl pkcs12 -help 2>&1 | grep -q -- "-legacy" && LEGACY="-legacy"
  openssl pkcs12 -export $LEGACY -inkey "$SIGN_DIR/key.pem" -in "$SIGN_DIR/cert.pem" -name "$ID_NAME" \
    -out "$SIGN_DIR/id.p12" -passout pass:$KC_PASS 2>/dev/null
  security create-keychain -p "$KC_PASS" "$KC"
  security set-keychain-settings "$KC"
  security unlock-keychain -p "$KC_PASS" "$KC"
  security import "$SIGN_DIR/id.p12" -k "$KC" -P "$KC_PASS" -T /usr/bin/codesign >/dev/null
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KC_PASS" "$KC" >/dev/null 2>&1 || true
  rm -f "$SIGN_DIR/key.pem" "$SIGN_DIR/id.p12"
fi
security unlock-keychain -p "$KC_PASS" "$KC"
if codesign --force --sign "$ID_NAME" --keychain "$KC" --identifier app.huddle.mac "$APP" 2>/dev/null; then
  echo "  signed with $ID_NAME"
else
  echo "  local identity unavailable — ad-hoc signing (permissions may need re-granting after updates)"
  codesign --force --sign - --identifier app.huddle.mac "$APP"
fi

if [ "${1:-}" != "--no-install" ]; then
  DEST="$HOME/Applications/Huddle.app"
  mkdir -p "$HOME/Applications"
  WAS_RUNNING=0
  if pgrep -x Huddle >/dev/null; then
    WAS_RUNNING=1
    # Tells Huddle this quit is an update: skip the "still sending" question and carry on after relaunch.
    mkdir -p "$HOME/Library/Application Support/Huddle"; touch "$HOME/Library/Application Support/Huddle/.updating"
    echo "→ Quitting running Huddle"; osascript -e 'quit app "Huddle"' || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x Huddle >/dev/null || break; sleep 0.5; done
  fi
  rm -rf "$DEST"
  cp -R "$APP" "$DEST"
  echo "✓ Installed $DEST"
  if [ "$WAS_RUNNING" = 1 ]; then open "$DEST"; echo "↻ Reopened Huddle"; fi
else
  echo "✓ Built $APP"
fi
