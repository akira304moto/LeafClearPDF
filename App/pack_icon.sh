#!/usr/bin/env bash
set -euo pipefail

# 1:1 将高清源图打包为 macOS AppIcon.icns 与 AppIcon.png（自动裁去外圈白边，保留标准圆角透明底）
# 用法：bash App/pack_icon.sh [源图片路径，默认优先 App/Image.jpeg]

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [[ -n "${1:-}" ]]; then
  SRC="$1"
elif [[ -f "$ROOT/App/Image.jpeg" ]]; then
  SRC="$ROOT/App/Image.jpeg"
else
  SRC="$ROOT/App/AppIcon_source.png"
fi

if [[ ! -f "$SRC" ]]; then
  echo "未找到源图：$SRC"
  exit 1
fi

TMP_DIR="$(mktemp -d /tmp/LeafClearIcon.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT

echo "==> 正在 1:1 处理源图并裁剪标准 macOS 圆角透明底：$SRC"
swift - "$SRC" "$TMP_DIR" "$ROOT/App/AppIcon.png" <<'SWIFT'
import AppKit
import CoreGraphics
import Foundation

let srcPath = CommandLine.arguments[1]
let outDir = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
let appIconPNGPath = CommandLine.arguments[3]

guard let srcImg = NSImage(contentsOfFile: srcPath),
      let cgImg = srcImg.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fputs("无法读取源图片：\(srcPath)\n", stderr)
    exit(1)
}

func renderMaster1024(from cg: CGImage) -> CGImage {
    let size = 1024
    let cs = CGColorSpaceCreateDeviceRGB()
    let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4, space: cs, bitmapInfo: info)!
    ctx.interpolationQuality = .high
    ctx.clear(CGRect(x: 0, y: 0, width: size, height: size))

    // Clip 1px inside the 824x824 Apple HIG squircle (100..923) to remove white anti-aliased fringe cleanly
    let iconRect = CGRect(x: 101, y: 101, width: 822, height: 822)
    let squircle = CGPath(roundedRect: iconRect, cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.addPath(squircle)
    ctx.clip()

    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: size, height: size))
    return ctx.makeImage()!
}

func saveResized(_ cg: CGImage, px: Int, to url: URL) throws {
    let cs = CGColorSpaceCreateDeviceRGB()
    let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: px * 4, space: cs, bitmapInfo: info)!
    ctx.interpolationQuality = .high
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: px, height: px))
    let outCG = ctx.makeImage()!
    let rep = NSBitmapImageRep(cgImage: outCG)
    guard let png = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "PackIcon", code: 2)
    }
    try png.write(to: url)
}

let master = renderMaster1024(from: cgImg)
try saveResized(master, px: 1024, to: URL(fileURLWithPath: appIconPNGPath))

let sizes: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]
for (name, px) in sizes {
    try saveResized(master, px: px, to: outDir.appendingPathComponent(name))
}
SWIFT

python3 - "$TMP_DIR" "$ROOT/App/AppIcon.icns" <<'PY'
import struct, os, sys

iconset, out_path = sys.argv[1], sys.argv[2]
chunks = [
    (b"icp4", "icon_16x16.png"),
    (b"ic11", "icon_16x16@2x.png"),
    (b"icp5", "icon_32x32.png"),
    (b"ic12", "icon_32x32@2x.png"),
    (b"ic07", "icon_128x128.png"),
    (b"ic13", "icon_128x128@2x.png"),
    (b"ic08", "icon_256x256.png"),
    (b"ic14", "icon_256x256@2x.png"),
    (b"ic09", "icon_512x512.png"),
    (b"ic10", "icon_512x512@2x.png"),
]
body = bytearray()
for ostype, fn in chunks:
    with open(os.path.join(iconset, fn), "rb") as f:
        data = f.read()
    body += ostype + struct.pack(">I", len(data) + 8) + data

icns = b"icns" + struct.pack(">I", len(body) + 8) + body
with open(out_path, "wb") as f:
    f.write(icns)
print(f"==> 已生成 1:1 图标：{out_path} ({len(icns)} bytes)")
PY

echo "==> 图标打包完成：$ROOT/App/AppIcon.icns & $ROOT/App/AppIcon.png"
