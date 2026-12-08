#!/usr/bin/env bash
set -euo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="/tmp/lc_parity_work"
mkdir -p "$OUT"

echo "==> Step 1/3: Running original 4 HTML web apps in headless Chrome (CDP)..."
node "$ROOT/Tests/web_parity_oracle.mjs"

echo "==> Step 2/3: Compiling native C + Swift parity comparator..."
clang -O3 -mcpu=native -c "$ROOT/Engine/NativeCore/k_mt.c" -o "$OUT/k_mt.o"
clang -O3 -mcpu=native -c "$ROOT/Engine/NativeCore/image_dsp.c" -o "$OUT/image_dsp.o"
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
  "$ROOT/Tests/web_parity_compare.swift" \
  "$OUT/k_mt.o" \
  "$OUT/image_dsp.o" \
  -framework Foundation \
  -framework CoreGraphics \
  -framework ImageIO \
  -framework PDFKit \
  -framework UniformTypeIdentifiers \
  -framework Metal \
  -framework Accelerate \
  -framework CoreML \
  -framework Vision \
  -framework CryptoKit \
  -o "$OUT/parity_compare"

echo "==> Step 3/3: Running strict Web-vs-Native quantitative parity comparison..."
"$OUT/parity_compare"
