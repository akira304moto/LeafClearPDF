import Foundation
import CoreGraphics
import Metal
import Accelerate

/// Hardware-accelerated image processing engine for Apple Silicon:
/// - **Metal GPU Compute** (`storageModeShared` zero-copy unified memory):
///   Single-command-buffer 2-pass fractional box blur + Unsharp Mask + 3-scale DoG + Tone (`applyFusedToneDoGGray`),
///   numerically aligned with `image_dsp.c` / `k_mt.c`.
final class HardwareAccel {
    static let shared = HardwareAccel()

    /// Lightweight device name lookup that does NOT trigger Metal shader compilation.
    static let gpuDeviceName: String = MTLCreateSystemDefaultDevice()?.name ?? "CPU (Accelerate vImage)"

    /// Pre-compiles Metal compute pipelines on a low-priority background queue at app launch
    /// so the first preview/export never stalls waiting for shader compilation.
    static func warmUpInBackground() {
        DispatchQueue.global(qos: .utility).async {
            _ = HardwareAccel.shared
        }
    }

    let device: MTLDevice?
    let commandQueue: MTLCommandQueue?
    let metalAvailable: Bool
    let deviceName: String

    private let u8ToF32Pipe: MTLComputePipelineState?
    private let boxHFPipe: MTLComputePipelineState?
    private let boxVFPipe: MTLComputePipelineState?
    private let unsharpPipe: MTLComputePipelineState?
    private let dogInitPipe: MTLComputePipelineState?
    private let dogAccumPipe: MTLComputePipelineState?
    private let dogApplyPipe: MTLComputePipelineState?
    private let toneToU8Pipe: MTLComputePipelineState?

    private struct BoxParams {
        var width: Int32
        var height: Int32
        var ri: Int32
        var frac: Float
        var invArea: Float
    }

    private struct ScalarParam {
        var count: Int32
        var val: Float
    }

    private struct DoGApplyParam {
        var count: Int32
        var effMd: Float
        var k2: Float
    }

    private struct ToneParam {
        var count: Int32
        var brightness: Float
        var contrastFactor: Float
        var pivot: Float
        var applyTone: Int32
    }

    private static let mslSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct BoxParams {
        int width;
        int height;
        int ri;
        float frac;
        float invArea;
    };

    struct ScalarParam {
        int count;
        float val;
    };

    struct DoGApplyParam {
        int count;
        float effMd;
        float k2;
    };

    struct ToneParam {
        int count;
        float brightness;
        float contrastFactor;
        float pivot;
        int applyTone;
    };

    kernel void lc_mtl_u8_to_f32(
        device const uchar* src [[buffer(0)]],
        device float* dst       [[buffer(1)]],
        constant int& count     [[buffer(2)]],
        uint gid [[thread_position_in_grid]])
    {
        if ((int)gid >= count) return;
        dst[gid] = float(src[gid]);
    }

    kernel void lc_mtl_box_h_f32(
        device const float* src   [[buffer(0)]],
        device float* dst         [[buffer(1)]],
        constant BoxParams& p     [[buffer(2)]],
        uint y [[thread_position_in_grid]])
    {
        if ((int)y >= p.height) return;
        const int w = p.width;
        const int W = w - 1;
        const int ri = p.ri;
        const float f = p.frac;
        const int row = (int)y * w;

        float s = 0.0f;
        for (int x = -ri; x <= ri; ++x) {
            s += src[row + clamp(x, 0, W)];
        }
        for (int x = 0; x < w; ++x) {
            float e = src[row + clamp(x + ri + 1, 0, W)];
            float prev = src[row + clamp(x - ri - 1, 0, W)];
            dst[row + x] = s + f * (prev + e);
            s += e - src[row + clamp(x - ri, 0, W)];
        }
    }

    kernel void lc_mtl_box_v_f32(
        device const float* src   [[buffer(0)]],
        device float* dst         [[buffer(1)]],
        constant BoxParams& p     [[buffer(2)]],
        uint x [[thread_position_in_grid]])
    {
        if ((int)x >= p.width) return;
        const int w = p.width;
        const int h = p.height;
        const int H = h - 1;
        const int ri = p.ri;
        const float f = p.frac;
        const float k = p.invArea;
        const int col = (int)x;

        float s = 0.0f;
        for (int y = -ri; y <= ri; ++y) {
            s += src[clamp(y, 0, H) * w + col];
        }
        for (int y = 0; y < h; ++y) {
            float pVal = src[clamp(y + ri + 1, 0, H) * w + col];
            float qVal = src[clamp(y - ri, 0, H) * w + col];
            float eVal = src[clamp(y - ri - 1, 0, H) * w + col];
            dst[y * w + col] = (s + f * (eVal + pVal)) * k;
            s += pVal - qVal;
        }
    }

    kernel void lc_mtl_unsharp_f32(
        device float* a           [[buffer(0)]],
        device const float* b     [[buffer(1)]],
        constant ScalarParam& p   [[buffer(2)]],
        uint gid [[thread_position_in_grid]])
    {
        if ((int)gid >= p.count) return;
        a[gid] += p.val * (a[gid] - b[gid]);
    }

    kernel void lc_mtl_dog_init_f32(
        device const float* a     [[buffer(0)]],
        device float* e           [[buffer(1)]],
        constant ScalarParam& p   [[buffer(2)]],
        uint gid [[thread_position_in_grid]])
    {
        if ((int)gid >= p.count) return;
        e[gid] = p.val * a[gid];
    }

    kernel void lc_mtl_dog_accum_f32(
        device const float* b     [[buffer(0)]],
        device float* e           [[buffer(1)]],
        constant ScalarParam& p   [[buffer(2)]],
        uint gid [[thread_position_in_grid]])
    {
        if ((int)gid >= p.count) return;
        e[gid] += p.val * b[gid];
    }

    kernel void lc_mtl_dog_apply_f32(
        device float* a             [[buffer(0)]],
        device const float* b       [[buffer(1)]],
        device const float* e       [[buffer(2)]],
        constant DoGApplyParam& p   [[buffer(3)]],
        uint gid [[thread_position_in_grid]])
    {
        if ((int)gid >= p.count) return;
        float dog = p.effMd * (e[gid] - p.k2 * b[gid]);
        a[gid] += dog / (1.0f + abs(dog) / 70.0f);
    }

    kernel void lc_mtl_tone_to_u8(
        device const float* a     [[buffer(0)]],
        device uchar* dst         [[buffer(1)]],
        constant ToneParam& p     [[buffer(2)]],
        uint gid [[thread_position_in_grid]])
    {
        if ((int)gid >= p.count) return;
        float v = (p.applyTone != 0)
            ? ((a[gid] - p.pivot) * p.contrastFactor + p.pivot + p.brightness)
            : a[gid];
        dst[gid] = uchar(clamp(v + 0.5f, 0.0f, 255.0f));
    }
    """

    private init() {
        guard let dev = MTLCreateSystemDefaultDevice(),
              let queue = dev.makeCommandQueue() else {
            self.device = nil
            self.commandQueue = nil
            self.metalAvailable = false
            self.deviceName = "CPU (Accelerate vImage)"
            self.u8ToF32Pipe = nil
            self.boxHFPipe = nil
            self.boxVFPipe = nil
            self.unsharpPipe = nil
            self.dogInitPipe = nil
            self.dogAccumPipe = nil
            self.dogApplyPipe = nil
            self.toneToU8Pipe = nil
            return
        }

        self.device = dev
        self.commandQueue = queue
        self.deviceName = dev.name

        do {
            let lib = try dev.makeLibrary(source: Self.mslSource, options: nil)
            func makePipe(_ name: String) -> MTLComputePipelineState? {
                guard let fn = lib.makeFunction(name: name) else { return nil }
                return try? dev.makeComputePipelineState(function: fn)
            }
            let p0 = makePipe("lc_mtl_u8_to_f32")
            let p1 = makePipe("lc_mtl_box_h_f32")
            let p2 = makePipe("lc_mtl_box_v_f32")
            let p3 = makePipe("lc_mtl_unsharp_f32")
            let p4 = makePipe("lc_mtl_dog_init_f32")
            let p5 = makePipe("lc_mtl_dog_accum_f32")
            let p6 = makePipe("lc_mtl_dog_apply_f32")
            let p7 = makePipe("lc_mtl_tone_to_u8")
            self.u8ToF32Pipe = p0
            self.boxHFPipe = p1
            self.boxVFPipe = p2
            self.unsharpPipe = p3
            self.dogInitPipe = p4
            self.dogAccumPipe = p5
            self.dogApplyPipe = p6
            self.toneToU8Pipe = p7
            self.metalAvailable = (p0 != nil && p1 != nil && p2 != nil && p3 != nil && p4 != nil && p5 != nil && p6 != nil && p7 != nil)
        } catch {
            self.u8ToF32Pipe = nil
            self.boxHFPipe = nil
            self.boxVFPipe = nil
            self.unsharpPipe = nil
            self.dogInitPipe = nil
            self.dogAccumPipe = nil
            self.dogApplyPipe = nil
            self.toneToU8Pipe = nil
            self.metalAvailable = false
        }
    }

    private static func estimatePivot(gray: [UInt8]) -> Float {
        let n = gray.count
        guard n > 0 else { return 128.0 }
        var hist = [Int](repeating: 0, count: 256)
        let step = n > 200_000 ? 7 : 1
        var samples = 0
        gray.withUnsafeBufferPointer { buf in
            guard let p = buf.baseAddress else { return }
            var i = 0
            while i < n {
                hist[Int(p[i])] += 1
                samples += 1
                i += step
            }
        }
        var peak = 245
        var bm = -1
        for k in 100...255 {
            var s = 0
            for j in -2...2 {
                let idx = max(0, min(255, k + j))
                s += hist[idx]
            }
            if s > bm { bm = s; peak = k }
        }
        var lo = 0
        var acc = 0
        let tgt = Int(Double(samples) * 0.005)
        for k in 0...255 {
            acc += hist[k]
            if acc >= tgt { lo = k; break }
        }
        return max(60.0, min(200.0, (Float(lo) + Float(peak)) * 0.5))
    }

    /// **Metal GPU 融合滤镜（2-pass 分数盒式模糊 + Unsharp + 3 尺度 DoG + Brightness/Contrast）**：
    /// 单次 MTLCommandBuffer 提交，零中间 CPU 回传，数值与 `image_dsp.c` 对齐。
    func applyFusedToneDoGGray(
        _ src: [UInt8],
        width: Int,
        height: Int,
        detailEnhance: Float,
        sharpen: Float,
        sharpRadius: Float,
        brightness: Float,
        contrast: Float,
        upscale: Float = 1.0
    ) -> [UInt8]? {
        let n = width * height
        guard metalAvailable, n >= 65_536, src.count >= n,
              let dev = device, let queue = commandQueue,
              let pU8ToF = u8ToF32Pipe,
              let pBoxH = boxHFPipe,
              let pBoxV = boxVFPipe,
              let pUnsharp = unsharpPipe,
              let pDogInit = dogInitPipe,
              let pDogAccum = dogAccumPipe,
              let pDogApply = dogApplyPipe,
              let pToneOut = toneToU8Pipe else { return nil }

        let u = upscale > 0.05 ? Double(upscale) : 1.0
        let needSharp = sharpen > 0.01
        let needDog = detailEnhance > 0.01
        let applyTone = (abs(brightness) > 0.01 || abs(contrast) > 0.01)

        let fLen = n * MemoryLayout<Float>.stride
        guard let u8Buf = src.withUnsafeBytes({ dev.makeBuffer(bytes: $0.baseAddress!, length: n, options: .storageModeShared) }),
              let bufA = dev.makeBuffer(length: fLen, options: .storageModeShared),
              let bufB = (needSharp || needDog) ? dev.makeBuffer(length: fLen, options: .storageModeShared) : bufA,
              let bufT = (needSharp || needDog) ? dev.makeBuffer(length: fLen, options: .storageModeShared) : bufA,
              let bufE = needDog ? dev.makeBuffer(length: fLen, options: .storageModeShared) : bufA,
              let cmd = queue.makeCommandBuffer() else { return nil }

        func dispatch1D(_ pipe: MTLComputePipelineState, count: Int, encode: (MTLComputeCommandEncoder) -> Void) {
            guard let enc = cmd.makeComputeCommandEncoder() else { return }
            enc.setComputePipelineState(pipe)
            encode(enc)
            let tg = min(pipe.maxTotalThreadsPerThreadgroup, 256)
            enc.dispatchThreads(MTLSize(width: count, height: 1, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: tg, height: 1, depth: 1))
            enc.endEncoding()
        }

        func encodeGB(srcBuf: MTLBuffer, dstBuf: MTLBuffer, radius: Double) {
            let r = max(0.051, radius)
            let ri = Int32(r)
            let frac = Float(r - Double(ri))
            let d = 2.0 * r + 1.0
            let invArea = Float(1.0 / (d * d))
            var bp = BoxParams(width: Int32(width), height: Int32(height), ri: ri, frac: frac, invArea: invArea)

            let tgH = min(pBoxH.maxTotalThreadsPerThreadgroup, 64)
            if let enc = cmd.makeComputeCommandEncoder() {
                enc.setComputePipelineState(pBoxH)
                enc.setBuffer(srcBuf, offset: 0, index: 0)
                enc.setBuffer(bufT, offset: 0, index: 1)
                enc.setBytes(&bp, length: MemoryLayout<BoxParams>.stride, index: 2)
                enc.dispatchThreads(MTLSize(width: height, height: 1, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: tgH, height: 1, depth: 1))
                enc.endEncoding()
            }
            let tgV = min(pBoxV.maxTotalThreadsPerThreadgroup, 64)
            if let enc = cmd.makeComputeCommandEncoder() {
                enc.setComputePipelineState(pBoxV)
                enc.setBuffer(bufT, offset: 0, index: 0)
                enc.setBuffer(dstBuf, offset: 0, index: 1)
                enc.setBytes(&bp, length: MemoryLayout<BoxParams>.stride, index: 2)
                enc.dispatchThreads(MTLSize(width: width, height: 1, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: tgV, height: 1, depth: 1))
                enc.endEncoding()
            }
            if let enc = cmd.makeComputeCommandEncoder() {
                enc.setComputePipelineState(pBoxH)
                enc.setBuffer(dstBuf, offset: 0, index: 0)
                enc.setBuffer(bufT, offset: 0, index: 1)
                enc.setBytes(&bp, length: MemoryLayout<BoxParams>.stride, index: 2)
                enc.dispatchThreads(MTLSize(width: height, height: 1, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: tgH, height: 1, depth: 1))
                enc.endEncoding()
            }
            if let enc = cmd.makeComputeCommandEncoder() {
                enc.setComputePipelineState(pBoxV)
                enc.setBuffer(bufT, offset: 0, index: 0)
                enc.setBuffer(dstBuf, offset: 0, index: 1)
                enc.setBytes(&bp, length: MemoryLayout<BoxParams>.stride, index: 2)
                enc.dispatchThreads(MTLSize(width: width, height: 1, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: tgV, height: 1, depth: 1))
                enc.endEncoding()
            }
        }

        // 1. Upload u8 -> float A
        var nInt = Int32(n)
        dispatch1D(pU8ToF, count: n) { enc in
            enc.setBuffer(u8Buf, offset: 0, index: 0)
            enc.setBuffer(bufA, offset: 0, index: 1)
            enc.setBytes(&nInt, length: MemoryLayout<Int32>.stride, index: 2)
        }

        // 2. Unsharp mask: gb(A -> B, max(0.3, sharpRadius * u))
        if needSharp {
            let sr = max(0.3, Double(sharpRadius) * u)
            encodeGB(srcBuf: bufA, dstBuf: bufB, radius: sr)
            var sp = ScalarParam(count: Int32(n), val: sharpen)
            dispatch1D(pUnsharp, count: n) { enc in
                enc.setBuffer(bufA, offset: 0, index: 0)
                enc.setBuffer(bufB, offset: 0, index: 1)
                enc.setBytes(&sp, length: MemoryLayout<ScalarParam>.stride, index: 2)
            }
        }

        // 3. 3-scale DoG detail enhance (exact match to image_dsp.c)
        if needDog {
            let eBuf = bufE
            let k0: Float = 1.0
            let k1: Float = 0.8
            let k2: Float = 0.6
            var pInit = ScalarParam(count: Int32(n), val: k0)
            dispatch1D(pDogInit, count: n) { enc in
                enc.setBuffer(bufA, offset: 0, index: 0)
                enc.setBuffer(eBuf, offset: 0, index: 1)
                enc.setBytes(&pInit, length: MemoryLayout<ScalarParam>.stride, index: 2)
            }

            encodeGB(srcBuf: bufA, dstBuf: bufB, radius: max(0.3, 1.2 * u))
            var pD1 = ScalarParam(count: Int32(n), val: k1 - k0)
            dispatch1D(pDogAccum, count: n) { enc in
                enc.setBuffer(bufB, offset: 0, index: 0)
                enc.setBuffer(eBuf, offset: 0, index: 1)
                enc.setBytes(&pD1, length: MemoryLayout<ScalarParam>.stride, index: 2)
            }

            encodeGB(srcBuf: bufB, dstBuf: bufB, radius: max(0.3, 2.5 * u))
            var pD2 = ScalarParam(count: Int32(n), val: k2 - k1)
            dispatch1D(pDogAccum, count: n) { enc in
                enc.setBuffer(bufB, offset: 0, index: 0)
                enc.setBuffer(eBuf, offset: 0, index: 1)
                enc.setBytes(&pD2, length: MemoryLayout<ScalarParam>.stride, index: 2)
            }

            encodeGB(srcBuf: bufB, dstBuf: bufB, radius: max(0.3, 5.0 * u))
            var pApply = DoGApplyParam(count: Int32(n), effMd: detailEnhance, k2: k2)
            dispatch1D(pDogApply, count: n) { enc in
                enc.setBuffer(bufA, offset: 0, index: 0)
                enc.setBuffer(bufB, offset: 0, index: 1)
                enc.setBuffer(eBuf, offset: 0, index: 2)
                enc.setBytes(&pApply, length: MemoryLayout<DoGApplyParam>.stride, index: 3)
            }
        }

        // 4. Optional brightness/contrast & clamp -> u8Buf (reuse u8Buf for output)
        let pivot = abs(contrast) > 0.01 ? Self.estimatePivot(gray: src) : 128.0
        let contrastFactor: Float = abs(contrast) > 0.01 ? expf(contrast / 70.0) : 1.0
        var tp = ToneParam(
            count: Int32(n),
            brightness: brightness,
            contrastFactor: contrastFactor,
            pivot: pivot,
            applyTone: applyTone ? 1 : 0
        )
        dispatch1D(pToneOut, count: n) { enc in
            enc.setBuffer(bufA, offset: 0, index: 0)
            enc.setBuffer(u8Buf, offset: 0, index: 1)
            enc.setBytes(&tp, length: MemoryLayout<ToneParam>.stride, index: 2)
        }

        cmd.commit()
        cmd.waitUntilCompleted()

        var out = [UInt8](repeating: 255, count: n)
        out.withUnsafeMutableBytes { dst in
            if let base = dst.baseAddress {
                memcpy(base, u8Buf.contents(), n)
            }
        }
        return out
    }
}
