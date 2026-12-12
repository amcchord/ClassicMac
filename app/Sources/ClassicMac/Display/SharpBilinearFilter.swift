import AppKit
import CoreGraphics
import IOSurface
import Metal
import QuartzCore

/// Clean-room area-coverage sharp-bilinear coordinate math for non-integer
/// upscaling of pixel-art and classic Macintosh framebuffers.
///
/// Each destination pixel `[d, d+1]` maps onto source interval `[left, right]`.
/// When upscaling (`dst > src`), a destination pixel straddles at most one
/// source pixel boundary. Pixels wholly inside a single source texel sample its
/// exact center (zero blur); boundary pixels blend the two neighboring texels
/// in exact proportion to their sub-pixel area overlap, eliminating uneven
/// "combed" columns and rows without washing out crisp 1-bit edges.
enum SharpBilinearMath {
    /// Returns the normalized `[0, 1]` sampling coordinate for hardware linear
    /// filtering along one axis.
    static func sampleCoordinate(
        destinationPixel: Int,
        sourceLength: Int,
        destinationLength: Int
    ) -> Double {
        guard sourceLength > 0, destinationLength > 0 else { return 0.5 }
        let s = Double(sourceLength)
        let d = Double(destinationLength)
        if destinationLength <= sourceLength {
            return (Double(destinationPixel) + 0.5) / d
        }
        let invScale = s / d
        let left = Double(destinationPixel) * invScale
        let right = Double(destinationPixel + 1) * invScale
        let boundary = ceil(left)
        if right <= boundary {
            let texel = floor(left)
            return min(max((texel + 0.5) / s, 0.0), 1.0)
        }
        let rightWeight = min(max((right - boundary) / (right - left), 0.0), 1.0)
        let coord = boundary - 0.5 + rightWeight
        return min(max(coord / s, 0.0), 1.0)
    }

    /// Computes exact texel blend `(leftIndex, rightIndex, rightWeight)` for
    /// CPU verification and unit testing.
    static func texelBlend(
        destinationPixel: Int,
        sourceLength: Int,
        destinationLength: Int
    ) -> (leftIndex: Int, rightIndex: Int, rightWeight: Double) {
        let u = sampleCoordinate(
            destinationPixel: destinationPixel,
            sourceLength: sourceLength,
            destinationLength: destinationLength
        )
        let pos = u * Double(sourceLength) - 0.5
        let lo = max(0, min(sourceLength - 1, Int(floor(pos))))
        let hi = max(0, min(sourceLength - 1, lo + 1))
        let frac = lo == hi ? 0.0 : min(max(pos - Double(lo), 0.0), 1.0)
        return (lo, hi, frac)
    }

    /// True when fractional physical-pixel upscaling benefits from the
    /// area-coverage shader rather than exact integer nearest-neighbor.
    static func shouldUseSharpBilinear(
        scaleMode: GuestDisplayScale,
        scale: CGFloat,
        backingScale: CGFloat
    ) -> Bool {
        guard scaleMode == .fit, scale > 0, backingScale > 0 else { return false }
        let physicalScale = scale * backingScale
        guard physicalScale > 1.001 else { return false }
        return abs(physicalScale - physicalScale.rounded()) > 0.001
    }
}

/// Zero-copy Metal presenter wrapping `IOSurfaceRef` frames into `MTLTexture`
/// and rendering them onto a `CAMetalLayer` with area-coverage sharp-bilinear
/// filtering.
final class SharpBilinearMetalRenderer {
    let layer = CAMetalLayer()

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipelineState: MTLRenderPipelineState

    private struct Uniforms {
        var srcSize: SIMD2<Float>
        var dstSize: SIMD2<Float>
    }

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct VertexOut {
        float4 position [[position]];
    };

    struct ScaleUniforms {
        float2 srcSize;
        float2 dstSize;
    };

    vertex VertexOut sharpBilinearVertex(uint vid [[vertex_id]]) {
        float2 pos[3] = {
            float2(-1.0, -1.0),
            float2( 3.0, -1.0),
            float2(-1.0,  3.0)
        };
        VertexOut out;
        out.position = float4(pos[vid], 0.0, 1.0);
        return out;
    }

    static inline float areaSampleAxis(float dstCoord, float srcLen, float dstLen) {
        if (dstLen <= srcLen) {
            return dstCoord / dstLen;
        }
        float invScale = srcLen / dstLen;
        float left = floor(dstCoord) * invScale;
        float right = left + invScale;
        float boundary = ceil(left);
        if (right <= boundary) {
            return clamp((floor(left) + 0.5) / srcLen, 0.0, 1.0);
        }
        float rightWeight = clamp((right - boundary) / (right - left), 0.0, 1.0);
        return clamp((boundary - 0.5 + rightWeight) / srcLen, 0.0, 1.0);
    }

    fragment float4 sharpBilinearFragment(
        VertexOut in [[stage_in]],
        texture2d<float> tex [[texture(0)]],
        constant ScaleUniforms &u [[buffer(0)]]
    ) {
        constexpr sampler linearSampler(filter::linear, address::clamp_to_edge);
        float2 uv = float2(
            areaSampleAxis(in.position.x, u.srcSize.x, u.dstSize.x),
            areaSampleAxis(in.position.y, u.srcSize.y, u.dstSize.y)
        );
        float4 color = tex.sample(linearSampler, uv);
        return float4(color.rgb, 1.0);
    }
    """

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let commandQueue = device.makeCommandQueue() else {
            return nil
        }
        guard let library = try? device.makeLibrary(source: Self.shaderSource, options: nil),
              let vertexFn = library.makeFunction(name: "sharpBilinearVertex"),
              let fragmentFn = library.makeFunction(name: "sharpBilinearFragment") else {
            return nil
        }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vertexFn
        desc.fragmentFunction = fragmentFn
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: desc) else {
            return nil
        }
        self.device = device
        self.commandQueue = commandQueue
        self.pipelineState = pipeline

        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = true
        layer.isOpaque = true
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.actions = [
            "bounds": NSNull(),
            "position": NSNull(),
            "hidden": NSNull(),
            "contentsScale": NSNull(),
        ]
        layer.isHidden = true
    }

    func updateGeometry(frame: CGRect, backingScale: CGFloat) {
        let scale = max(1, backingScale)
        let pixelWidth = max(1, (frame.width * scale).rounded())
        let pixelHeight = max(1, (frame.height * scale).rounded())
        layer.frame = frame
        layer.contentsScale = scale
        let drawableSize = CGSize(width: pixelWidth, height: pixelHeight)
        if layer.drawableSize != drawableSize {
            layer.drawableSize = drawableSize
        }
    }

    @discardableResult
    func render(contents: Any) -> Bool {
        let texture: MTLTexture
        let srcWidth: Int
        let srcHeight: Int

        let cfObj = contents as CFTypeRef
        if CFGetTypeID(cfObj) == IOSurfaceGetTypeID() {
            let surface = unsafeBitCast(cfObj, to: IOSurfaceRef.self)
            srcWidth = IOSurfaceGetWidth(surface)
            srcHeight = IOSurfaceGetHeight(surface)
            guard srcWidth > 0, srcHeight > 0 else { return false }
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm,
                width: srcWidth,
                height: srcHeight,
                mipmapped: false
            )
            desc.usage = .shaderRead
            guard let tex = device.makeTexture(descriptor: desc, iosurface: surface, plane: 0) else {
                return false
            }
            texture = tex
        } else if CFGetTypeID(cfObj) == CGImage.typeID {
            let cgImage = unsafeBitCast(cfObj, to: CGImage.self)
            srcWidth = cgImage.width
            srcHeight = cgImage.height
            guard srcWidth > 0, srcHeight > 0 else { return false }
            let bytesPerRow = srcWidth * 4
            var pixels = [UInt8](repeating: 0, count: bytesPerRow * srcHeight)
            guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(
                    data: &pixels,
                    width: srcWidth,
                    height: srcHeight,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                  ) else {
                return false
            }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: srcWidth, height: srcHeight))
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm,
                width: srcWidth,
                height: srcHeight,
                mipmapped: false
            )
            desc.usage = .shaderRead
            guard let tex = device.makeTexture(descriptor: desc) else { return false }
            pixels.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                tex.replace(
                    region: MTLRegionMake2D(0, 0, srcWidth, srcHeight),
                    mipmapLevel: 0,
                    withBytes: base,
                    bytesPerRow: bytesPerRow
                )
            }
            texture = tex
        } else {
            return false
        }

        let drawableSize = layer.drawableSize
        guard drawableSize.width >= 1, drawableSize.height >= 1,
              let drawable = layer.nextDrawable(),
              let commandBuffer = commandQueue.makeCommandBuffer() else {
            return false
        }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            return false
        }
        var uniforms = Uniforms(
            srcSize: SIMD2<Float>(Float(srcWidth), Float(srcHeight)),
            dstSize: SIMD2<Float>(Float(drawableSize.width), Float(drawableSize.height))
        )
        encoder.setRenderPipelineState(pipelineState)
        encoder.setFragmentTexture(texture, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()

        commandBuffer.present(drawable)
        commandBuffer.commit()
        return true
    }
}
