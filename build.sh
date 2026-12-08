#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="LeafClear PDF"
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$ROOT/App/Info.plist")"
LOCAL_CERT_NAME="LeafClear PDF Local Signing"

init_local_signing_cert() {
  local keychain="$HOME/Library/Keychains/login.keychain-db"
  if security find-identity -v -p codesigning 2>/dev/null | grep -Fq "\"$LOCAL_CERT_NAME\""; then
    echo "==> Local signing certificate already exists: $LOCAL_CERT_NAME"
    return 0
  fi

  echo "==> Creating 10-year self-signed Code Signing certificate: $LOCAL_CERT_NAME..."
  local cert_dir
  cert_dir="$(mktemp -d /tmp/LeafClearPDF-cert.XXXXXX)"
  trap 'rm -rf "$cert_dir"' RETURN

  cat > "$cert_dir/cert.cfg" <<EOF
[ req ]
default_bits       = 2048
distinguished_name = req_dn
x509_extensions    = codesign_ext
prompt             = no

[ req_dn ]
CN = $LOCAL_CERT_NAME
O  = LeafClear PDF

[ codesign_ext ]
basicConstraints = critical, CA:false
keyUsage         = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF

  openssl req -x509 -newkey rsa:2048 -nodes \
    -keyout "$cert_dir/key.pem" \
    -out "$cert_dir/cert.pem" \
    -days 3650 \
    -config "$cert_dir/cert.cfg" >/dev/null 2>&1

  local p12_pass="leafclear-local-import"
  local pkcs12_extra=()
  if openssl pkcs12 -help 2>&1 | grep -q -- '-legacy'; then
    pkcs12_extra+=(-legacy)
  fi
  openssl pkcs12 -export "${pkcs12_extra[@]}" \
    -inkey "$cert_dir/key.pem" \
    -in "$cert_dir/cert.pem" \
    -out "$cert_dir/cert.p12" \
    -passout "pass:$p12_pass" >/dev/null 2>&1

  security import "$cert_dir/cert.p12" -k "$keychain" -P "$p12_pass" -T /usr/bin/codesign >/dev/null
  security add-trusted-cert -p codeSign -k "$keychain" "$cert_dir/cert.pem"
  echo "==> Installed & trusted local signing certificate: $LOCAL_CERT_NAME"
}

if [[ "${1:-}" == "--init-cert" ]]; then
  init_local_signing_cert
  exit 0
fi

resolve_signing_identity() {
  if [[ -n "${CODESIGN_IDENTITY:-}" ]]; then
    printf '%s' "$CODESIGN_IDENTITY"
    return 0
  fi
  local identities
  identities="$(security find-identity -v -p codesigning 2>/dev/null || true)"
  local pattern hash
  for pattern in "Developer ID Application:" "Apple Development:" "$LOCAL_CERT_NAME"; do
    hash="$(printf '%s\n' "$identities" | grep -F "$pattern" | head -n 1 | awk '{print $2}' || true)"
    if [[ -n "$hash" ]]; then
      printf '%s' "$hash"
      return 0
    fi
  done
  hash="$(printf '%s\n' "$identities" | awk '/^[[:space:]]*[0-9]+\)/ {print $2; exit}' || true)"
  if [[ -n "$hash" ]]; then
    printf '%s' "$hash"
    return 0
  fi
  printf '%s' "-"
}

BUILD_TMP="$(mktemp -d /tmp/LeafClearPDF-build.XXXXXX)"
trap 'rm -rf "$BUILD_TMP"' EXIT

APP_BUNDLE="$BUILD_TMP/$APP_NAME.app"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

echo "==> Compiling C native cores (k_mt.c + image_dsp.c, -O3 -mcpu=native)..."
clang -O3 -mcpu=native -Wall -Wextra -c "$ROOT/Engine/NativeCore/k_mt.c" -o "$BUILD_TMP/k_mt.o"
clang -O3 -mcpu=native -Wall -Wextra -c "$ROOT/Engine/NativeCore/image_dsp.c" -o "$BUILD_TMP/image_dsp.o"

echo "==> Building $APP_NAME.app..."
swiftc -O \
  -import-objc-header "$ROOT/Engine/NativeCore/LeafClearBridge.h" \
  "$ROOT/Engine/HardwareAccel.swift" \
  "$ROOT/Engine/ModelManager.swift" \
  "$ROOT/Engine/VisionIntelligence.swift" \
  "$ROOT/Engine/RegionDetector.swift" \
  "$ROOT/Engine/DocumentStore.swift" \
  "$ROOT/Engine/PDFRawJBIG2Reader.swift" \
  "$ROOT/Engine/PDFWriter.swift" \
  "$ROOT/Engine/BookmarkEngine.swift" \
  "$ROOT/Engine/ImageExtractor.swift" \
  "$ROOT/Engine/ScanPipeline.swift" \
  "$ROOT/Engine/ScanPipeline+Compress.swift" \
  "$ROOT/Engine/ScanPipeline+Codecs.swift" \
  "$ROOT/App/L10n.swift" \
  "$ROOT/App/Theme.swift" \
  "$ROOT/App/AppViewModel.swift" \
  "$ROOT/App/AppViewModel+Bookmarks.swift" \
  "$ROOT/App/AppViewModel+Tools.swift" \
  "$ROOT/App/StageCanvasView.swift" \
  "$ROOT/App/StudioView.swift" \
  "$ROOT/App/StudioSidebarView.swift" \
  "$ROOT/App/StudioInspectorView.swift" \
  "$ROOT/App/BookmarkEditorView.swift" \
  "$ROOT/App/ToolsViews.swift" \
  "$ROOT/App/ModelManagerWindowController.swift" \
  "$ROOT/App/RootContentView.swift" \
  "$ROOT/App/main.swift" \
  "$BUILD_TMP/k_mt.o" \
  "$BUILD_TMP/image_dsp.o" \
  -framework AppKit \
  -framework Foundation \
  -framework CoreGraphics \
  -framework ImageIO \
  -framework PDFKit \
  -framework UniformTypeIdentifiers \
  -framework Metal \
  -framework Accelerate \
  -framework Vision \
  -framework CoreML \
  -o "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

cp "$ROOT/App/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
if [[ -f "$ROOT/App/AppIcon.icns" ]]; then
  cp "$ROOT/App/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi

SIGN_IDENTITY="$(resolve_signing_identity)"
xattr -cr "$APP_BUNDLE" 2>/dev/null || true

if [[ "$SIGN_IDENTITY" == "-" ]]; then
  echo "==> Signing $APP_NAME.app (ad-hoc fallback; run './build.sh --init-cert' once for stable local signing)..."
  codesign --force --deep --identifier "$BUNDLE_ID" --sign - "$APP_BUNDLE"
else
  SIGN_DESC="$(security find-identity -v -p codesigning 2>/dev/null | grep -F "$SIGN_IDENTITY" | head -n 1 | sed -E 's/^[[:space:]]*[0-9]+\)[[:space:]]+//')"
  echo "==> Signing $APP_NAME.app with stable identity: ${SIGN_DESC:-$SIGN_IDENTITY}..."
  if [[ "${SIGN_DESC:-$SIGN_IDENTITY}" == *"Developer ID Application:"* ]]; then
    codesign --force --deep --options runtime --timestamp --identifier "$BUNDLE_ID" --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
  else
    codesign --force --deep --timestamp=none --identifier "$BUNDLE_ID" --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
  fi
fi
codesign --verify --deep --strict "$APP_BUNDLE"

mkdir -p "$ROOT/build"
rm -rf "$ROOT/build/$APP_NAME.app"
ditto --norsrc "$APP_BUNDLE" "$ROOT/build/$APP_NAME.app"
xattr -dr com.apple.FinderInfo "$ROOT/build/$APP_NAME.app" 2>/dev/null || true
echo "==> Build succeeded: $ROOT/build/$APP_NAME.app"
