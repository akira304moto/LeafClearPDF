#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="/tmp/LeafClearPDF-tests"
mkdir -p "$OUT_DIR"

echo "==> Compiling C native cores (k_mt.c + image_dsp.c, -O3 -mcpu=native)..."
clang -O3 -mcpu=native -Wall -Wextra -c "$ROOT/Engine/NativeCore/k_mt.c" -o "$OUT_DIR/k_mt.o"
clang -O3 -mcpu=native -Wall -Wextra -c "$ROOT/Engine/NativeCore/image_dsp.c" -o "$OUT_DIR/image_dsp.o"

echo "==> Compiling native engine test runner..."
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
  "$ROOT/Tests/run_tests.swift" \
  "$OUT_DIR/k_mt.o" \
  "$OUT_DIR/image_dsp.o" \
  -framework Foundation \
  -framework CoreGraphics \
  -framework ImageIO \
  -framework PDFKit \
  -framework UniformTypeIdentifiers \
  -framework Metal \
  -framework Accelerate \
  -framework CoreML \
  -framework Vision \
  -o "$OUT_DIR/leafclear-tests"

echo "==> Running native engine test suite (27 tests)..."
"$OUT_DIR/leafclear-tests"

if [[ "${1:-}" == "--gui" ]]; then
  echo "==> Compiling AppKit GUI test runner..."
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
    "$ROOT/Tests/gui_test.swift" \
    "$OUT_DIR/k_mt.o" \
    "$OUT_DIR/image_dsp.o" \
    -framework AppKit \
    -framework Foundation \
    -framework CoreGraphics \
    -framework ImageIO \
    -framework PDFKit \
    -framework UniformTypeIdentifiers \
    -framework Metal \
    -framework Accelerate \
    -framework CoreML \
    -framework Vision \
    -o "$OUT_DIR/leafclear-native-gui-tests"

  echo "==> Running 100% pure AppKit GUI & visual snapshot tests..."
  "$OUT_DIR/leafclear-native-gui-tests"
fi
