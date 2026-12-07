#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="LeafClear PDF"
BUILD_TMP="$(mktemp -d /tmp/LeafClearPDF-build.XXXXXX)"
trap 'rm -rf "$BUILD_TMP"' EXIT

APP_BUNDLE="$BUILD_TMP/$APP_NAME.app"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

echo "==> Compiling C native cores (k_mt.c + image_dsp.c, -O3 -mcpu=native)..."
clang -O3 -mcpu=native -Wall -Wextra -c "$ROOT/Engine/NativeCore/k_mt.c" -o "$BUILD_TMP/k_mt.o"
clang -O3 -mcpu=native -Wall -Wextra -c "$ROOT/Engine/NativeCore/image_dsp.c" -o "$BUILD_TMP/image_dsp.o"

echo "==> Building 100% pure AppKit $APP_NAME.app (zero SwiftUI/WebKit/HTML)..."
swiftc -O \
  -import-objc-header "$ROOT/Engine/NativeCore/LeafClearBridge.h" \
  "$ROOT/Engine/HardwareAccel.swift" \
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
if [[ -d "$ROOT/App/Models/PPDocLayoutV3.mlmodelc" ]]; then
  echo "==> Bundling PP-DocLayoutV3 CoreML model (ANE)..."
  ditto --norsrc "$ROOT/App/Models/PPDocLayoutV3.mlmodelc" "$APP_BUNDLE/Contents/Resources/PPDocLayoutV3.mlmodelc"
  find "$APP_BUNDLE/Contents/Resources/PPDocLayoutV3.mlmodelc" -name ".DS_Store" -delete 2>/dev/null || true
fi

echo "==> Signing $APP_NAME.app..."
xattr -cr "$APP_BUNDLE" 2>/dev/null || true
codesign --force --deep --sign - "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

mkdir -p "$ROOT/build"
rm -rf "$ROOT/build/$APP_NAME.app"
ditto --norsrc "$APP_BUNDLE" "$ROOT/build/$APP_NAME.app"
xattr -dr com.apple.FinderInfo "$ROOT/build/$APP_NAME.app" 2>/dev/null || true
echo "==> Build succeeded: $ROOT/build/$APP_NAME.app"
