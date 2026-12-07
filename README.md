# LeafClear PDF

English | [中文](README_ZH.md)

**LeafClear PDF** is a native macOS desktop app for processing scanned books and archival PDFs. With zero third-party runtime dependencies, it handles scan enhancement, JBIG2/CCITT compression, lossless bookmark editing, structure optimization, and raw image extraction.

## Features

### 1. Scan Enhancement
An all-in-one studio for scanned books with multi-document switching, real-time native-resolution preview, instant original comparison, and 40-step undo/redo.

- **Page Adjustment**: Auto levels / contrast / brightness correction, auto deskew, black-border removal, interactive page cropping, and 4-vertex draggable illustration protection regions (with built-in CoreML ANE layout detection).
- **Parameters**: Mono / Gray / Color modes (Page 1 defaults to Color, body pages to Mono), Smart Preset, Otsu / Fixed / Adaptive thresholding, upscaling, multi-scale detail enhancement, sharpening, smoothing, and denoising.
- **IA Mask Mode**: Designed for Internet Archive MRC multi-layer scanned books. Automatically detected on open (or toggle anytime with `⌘I`), it extracts the embedded 1-bit text mask directly via lossless JBIG2 pass-through—skipping full-page re-rendering and secondary binarization for razor-sharp text and blazing-fast export on 500+ page books—while preserving invert, crop, and independent color-page scaling/smoothing.
- **Batch Apply & Export**: Apply Page Adjust, Parameters, or All Settings across page ranges or sidebar selections. Export with Lossless/Lossy JBIG2, CCITT G4, adjustable JPEG quality, uniform page width, bookmarks, and Vision ANE CJK/English OCR (embedded searchable text layer or `.txt` export).

### 2. Bookmark Editor
A dedicated PDF outline editor that writes bookmarks back losslessly without re-compressing pages.

- **Direct Manipulation**: Single and multi-select drag-and-drop reordering (automatically moves subtrees), `Shift`/`⌘` multi-select, `Tab`/`⇧Tab` indent/outdent, zero-shift in-place title & page editing, batch page offset, and cut/copy/paste.
- **Text Bookmark Editor**: Side-by-side plain-text editor with live tree preview, supporting `Tab` or 2-space indentation, `.txt` drag-and-drop, append/replace import, and JSON export.

### 3. Structure Optimize
Fast lossless slimming and reading-view normalization for existing scanned PDFs: stages the result in the background with live size-reduction stats and per-page logs before you save.

- Supports lossless pass-through for native JPEG and 1-bit streams (no pixel resampling), selectable Lossless/Lossy JBIG2 or CCITT G4 encoding, light monochrome denoise, uniform page width, and bookmark preservation.
- Automatically writes `/OneColumn` and `/FitH` viewer hints, and safely saves completed pages if stopped mid-export.

### 4. Image Extract
Losslessly extracts embedded images (JPG / JP2 / PNG / 1-bit monochrome) by recursively walking pages, Form XObjects, and masks.

- Filter out tiny icons by minimum pixel dimension, browse results by format chips with viewport lazy loading, and save individual images, export to a folder, or package selected images into a ZIP archive.

## Keyboard Shortcuts

| Shortcut | Action |
| :--- | :--- |
| `⌘1` – `⌘4` | Switch Scan / Bookmarks / Optimize / Extract |
| `⌘⇧[` / `⌘⇧]` | Previous / Next open document |
| `⌘O` / `⌘E` | Open PDF / Export current workspace |
| `⌘Z` / `⌘⇧Z` | Undo / Redo |
| Hold `Space` | Compare original on Scan canvas |
| `←` `→` / `⌘+` `⌘-` `⌘0` | Step pages / Zoom canvas & reset |
| `Tab` / `⇧Tab` | Indent / Outdent bookmarks (with subtree) |
| `⌘X` / `⌘C` / `⌘V` / `Delete` | Cut / Copy / Paste / Delete bookmarks |

## Build from Source

Requires macOS and Xcode Command Line Tools (`swiftc` and `clang`).

```bash
bash build.sh            # Build and sign build/LeafClear PDF.app
bash App/pack_icon.sh    # (Optional) Regenerate AppIcon.icns
bash Tests/test.sh       # Run 23 native engine tests
bash Tests/test.sh --gui # Run all engine tests + 18 pure AppKit GUI tests
```

## Layout Detection Model

The optional **PP-DocLayoutV3** CoreML layout detection model is not hosted in this repository; it is downloaded directly from Hugging Face ([`hugging-mac/pp-doclayout-v3-coreml`](https://huggingface.co/hugging-mac/pp-doclayout-v3-coreml), Apache 2.0). Open **LeafClear PDF → Model Manager… (`⌘,`)** (or the top-right config menu) to download, import (`.mlmodelc` / `.mlpackage` / `.zip`), reveal, or remove it (stored under `~/Library/Application Support/LeafClear PDF/Models/`). When not installed, mixed-layout detection falls back automatically to the built-in heuristic detector.

## License & Third-Party Notices

- Licensed under the [GNU General Public License v3.0](LICENSE).
- Optional layout detection model is downloaded directly from [hugging-mac/pp-doclayout-v3-coreml](https://huggingface.co/hugging-mac/pp-doclayout-v3-coreml) (CoreML conversion of PaddlePaddle's [PP-DocLayoutV3](https://huggingface.co/PaddlePaddle/PP-DocLayoutV3), **Apache License 2.0**).

## Support

If you find this project helpful, feel free to support development on [Buy Me a Coffee](https://buymeacoffee.com/akira304moto).
