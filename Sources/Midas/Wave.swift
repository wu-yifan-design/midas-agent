import AppKit
import MetalKit

/// The dithered golden wave that runs through a window when a command is locked in. A circular
/// front leaves the notch and crosses the window; as it passes, the window is redrawn as a 1-bit ordered
/// dither of itself in gold-tinted cells, which then shrink and drop out in dither order, so the
/// picture thins to dots and the live window comes back. Cells on the leading edge sparkle gold.
///
/// It is drawn over a picture of the window, and only in the band behind the front; everywhere
/// else the view is transparent and the live window shows through. Without a picture (no Screen
/// Recording permission) the cells are drawn from noise instead.
@MainActor
final class WaveView: MTKView {
    private var pipeline: MTLRenderPipelineState?
    private var commandQueue: MTLCommandQueue?
    private var sampler: MTLSamplerState?
    private var blank: MTLTexture?
    private var picture: MTLTexture?

    private var started: CFTimeInterval = 0
    private var origin = CGPoint.zero
    private let duration: CFTimeInterval = 1.1

    /// Nil when this Mac has no Metal device or the shader does not build.
    static func make(frame: NSRect) -> WaveView? {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        // Not `.zero`: a Metal view that starts out with no size can stay invisible after a resize.
        let view = WaveView(frame: frame, device: device)
        return view.prepare(device) ? view : nil
    }

    private func prepare(_ device: MTLDevice) -> Bool {
        guard let library = try? device.makeLibrary(source: WaveView.shader, options: nil),
              let queue = device.makeCommandQueue() else { return false }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "wave_vertex")
        descriptor.fragmentFunction = library.makeFunction(name: "wave_fragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let state = try? device.makeRenderPipelineState(descriptor: descriptor) else { return false }

        // Clamped, so the bend repeats the edge pixels instead of pulling in transparent ones.
        let sampling = MTLSamplerDescriptor()
        sampling.minFilter = .linear
        sampling.magFilter = .linear
        sampling.sAddressMode = .clampToEdge
        sampling.tAddressMode = .clampToEdge

        // Stands in for the window's picture when there is none: the shader always reads a texture.
        let one = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 1, height: 1,
                                                           mipmapped: false)
        guard let samplerState = device.makeSamplerState(descriptor: sampling),
              let empty = device.makeTexture(descriptor: one) else { return false }

        pipeline = state
        commandQueue = queue
        sampler = samplerState
        blank = empty

        colorPixelFormat = .bgra8Unorm
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        layer?.isOpaque = false
        // The window's rounded corners, for when there is no picture to take them from.
        layer?.cornerRadius = 12
        layer?.masksToBounds = true
        preferredFramesPerSecond = 120
        // Draws only while a wave is running.
        isPaused = true
        enableSetNeedsDisplay = false
        isHidden = true
        return true
    }

    /// Starts a wave from `origin`, a point in this view's top-left coordinates.
    func play(image: CGImage?, origin: CGPoint) -> Bool {
        guard let device, pipeline != nil, bounds.width > 1, bounds.height > 1 else { return false }
        picture = nil
        if let image {
            let loader = MTKTextureLoader(device: device)
            picture = try? loader.newTexture(cgImage: image, options: [.SRGB: false])
        }
        self.origin = CGPoint(x: min(max(origin.x, 0), bounds.width), y: min(max(origin.y, 0), bounds.height))
        started = CACurrentMediaTime()
        isHidden = false
        isPaused = false
        return true
    }

    private func stop() {
        isPaused = true
        isHidden = true
        picture = nil
    }

    override func draw(_ dirtyRect: NSRect) {
        let elapsed = CACurrentMediaTime() - started
        guard elapsed < duration else { return stop() }
        guard let pipeline, let commandQueue, let sampler, let blank,
              let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let buffer = commandQueue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }

        // The original's curve: it leaves the notch with real speed and settles slowly.
        let progress = WaveView.ease(elapsed / duration)
        // Lengths in the shader are tuned for a phone-sized view; scale them up for a window,
        // but not without limit, or the cells turn into tiles on a large display.
        let unit = min(1.7, max(1, min(bounds.width, bounds.height) / 390))

        var uniforms: [SIMD4<Float>] = [
            SIMD4(Float(bounds.width), Float(bounds.height), Float(origin.x), Float(origin.y)),
            SIMD4(Float(progress), Float(progress * duration), Float(unit), 1),
            SIMD4(0, 0, 0, picture == nil ? 0 : 1),
        ]
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<SIMD4<Float>>.stride * uniforms.count, index: 0)
        encoder.setFragmentTexture(picture ?? blank, index: 0)
        encoder.setFragmentSamplerState(sampler, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }

    /// cubic-bezier(0.3, 0.1, 0.15, 1), solved for y at x = `t`.
    static func ease(_ t: Double) -> Double {
        let x = min(1, max(0, t))
        func curve(_ u: Double, _ a: Double, _ b: Double) -> Double {
            let v = 1 - u
            return 3 * v * v * u * a + 3 * v * u * u * b + u * u * u
        }
        var low = 0.0, high = 1.0
        for _ in 0..<24 {
            let middle = (low + high) / 2
            if curve(middle, 0.3, 0.15) < x { low = middle } else { high = middle }
        }
        return curve((low + high) / 2, 0.1, 1)
    }

    /// The "dither" look from the Waves work (itself after libraries.dev/waves), reworked for a
    /// single live window: there is no second view to reveal, so behind the dither there is nothing
    /// to draw and the output is transparent.
    static let shader = """
    #include <metal_stdlib>
    using namespace metal;

    struct Varyings {
        float4 position [[position]];
        float2 uv;
    };

    struct Uniforms {
        float4 sizeOrigin;   // view size in points, wave origin in points (top-left)
        float4 params;       // progress 0...1, seconds, length unit, glow strength
        float4 glow;         // 1 in alpha when there is a picture of the window
    };

    \(Gold.shader)

    // One triangle that covers the view.
    vertex Varyings wave_vertex(uint index [[vertex_id]]) {
        float2 corner = float2((index << 1) & 2, index & 2);
        Varyings out;
        out.position = float4(corner * 2.0 - 1.0, 0.0, 1.0);
        out.uv = float2(corner.x, 1.0 - corner.y);
        return out;
    }

    static float hash(float2 p) {
        p = fract(p * float2(123.34, 456.21));
        p += dot(p, p + 45.32);
        return fract(p.x * p.y);
    }

    static float noise(float2 p) {
        float2 i = floor(p);
        float2 f = fract(p);
        float2 u = f * f * (3.0 - 2.0 * f);
        return mix(mix(hash(i), hash(i + float2(1.0, 0.0)), u.x),
                   mix(hash(i + float2(0.0, 1.0)), hash(i + float2(1.0, 1.0)), u.x), u.y);
    }

    static float fbm(float2 p) {
        float v = 0.0;
        float a = 0.5;
        for (int i = 0; i < 3; i++) {
            v += a * noise(p);
            p = p * 2.03 + float2(17.0, 9.0);
            a *= 0.5;
        }
        return v;
    }

    // 8x8 ordered-dither threshold for a cell, strictly inside (0, 1).
    static float bayer2(float2 c) {
        float x = fmod(c.x, 2.0);
        float y = fmod(c.y, 2.0);
        return 2.0 * x + 3.0 * y - 4.0 * x * y;
    }

    static float bayer8(float2 c) {
        return (16.0 * bayer2(c) + 4.0 * bayer2(floor(c / 2.0)) + bayer2(floor(c / 4.0)) + 0.5) / 64.0;
    }

    fragment float4 wave_fragment(Varyings in [[stage_in]],
                                  constant Uniforms &u [[buffer(0)]],
                                  texture2d<float> picture [[texture(0)]],
                                  sampler smp [[sampler(0)]]) {
        float2 resolution = u.sizeOrigin.xy;
        float2 origin = u.sizeOrigin.zw;
        float progress = u.params.x;
        float time = u.params.y;
        float unit = u.params.z;
        float intensity = u.params.w;
        float hasPicture = u.glow.a;

        float2 p = in.uv * resolution;
        float d = length(p - origin);
        // How far behind the front a point has to be before the dither is gone from it.
        float band = 200.0 * unit;
        // The front ends one band past the last corner, so that corner is clear at progress 1.
        float maxRadius = length(max(origin, resolution - origin)) + band;

        // A perfect circle around the notch: the front is not warped.
        float front = progress * maxRadius;
        float inside = clamp((front - d) / band, 0.0, 1.0);

        float cell = 3.0 * unit;
        float2 cellId = floor(p / cell);
        float threshold = bayer8(cellId);

        // Step 1: the window becomes a 1-bit dither of itself: dark gold ink and pale gold light,
        // keeping a little of its own colour. With no picture, the pattern comes from noise.
        float4 here = picture.sample(smp, p / resolution);
        float3 pictured = picture.sample(smp, (cellId + 0.5) * cell / resolution).rgb;
        float3 cellColor = mix(float3(0.25 + 0.6 * fbm(cellId * 0.11 + time * 0.3)), pictured, hasPicture);
        float lit = step(threshold, dot(cellColor, float3(0.299, 0.587, 0.114)));
        // The cells are cut from one sheet of gold: its bands of shadow and highlight lie
        // diagonally across the window and slide as the front passes over them.
        float across = (p.x + 0.6 * p.y) / (resolution.x + 0.6 * resolution.y);
        float3 glow = sheen(across * 1.6 + inside * 0.55 + 0.1);
        // The ink is the metal in shadow rather than near-black, so the band reads as gold on a
        // dark window too; the lit cells are its highlight.
        float3 ink = mix(goldDeep * 0.5, glow * 0.72, 0.85 * clamp(intensity, 0.0, 1.0));
        float3 light = mix(goldShine, glow, 0.25);
        float3 dithered = mix(mix(ink, light, lit), cellColor, 0.2 * hasPicture);
        float3 color = mix(here.rgb, dithered, max(smoothstep(0.0, 0.3, inside), 1.0 - hasPicture));

        // The leading edge sparkles gold.
        float edge = smoothstep(0.0, 0.08, inside) * (1.0 - smoothstep(0.08, 0.5, inside));
        float sparkle = step(0.8, hash(cellId + floor(time * 18.0)));
        float3 sparkColor = mix(glow, goldShine, 0.3 + 0.6 * sparkle);
        color = mix(color, sparkColor, clamp(edge * (0.16 + 0.6 * sparkle) * intensity, 0.0, 0.9));

        // Step 2: cells shrink and drop out in dither order, and the live window shows between them.
        float gone = smoothstep(0.2, 1.0, inside);
        float2 inCell = abs(fract(p / cell) - 0.5);
        float square = step(max(inCell.x, inCell.y), 0.5 * mix(1.0, 0.5, gone));
        float cover = step(gone, threshold) * square;
        // Nothing ahead of the front. With a picture the dither grows out of the window itself, so
        // it can start opaque; without one it has to fade in.
        cover *= mix(smoothstep(0.0, 0.12, inside), step(0.0005, inside), hasPicture);

        // The picture's alpha carries the window's rounded corners. Premultiplied output.
        float shape = mix(1.0, here.a, hasPicture);
        return float4(clamp(color, 0.0, 1.0) * cover * shape, cover * shape);
    }
    """
}
