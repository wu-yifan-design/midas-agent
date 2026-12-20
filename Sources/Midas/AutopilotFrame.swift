import AppKit
import MetalKit
import QuartzCore

/// The standing sign that a window is on auto-pilot: a gold line around it with a glow that fades
/// into the window as a fine dither, in the same gold as the lock-in wave. The glow pulses: it
/// swells and settles like a breath, and each breath sends a soft ring inward from the edge.
/// While the auto-pilot is only watching the pulse is slow and shallow; while it is acting it is
/// faster, deeper and brighter. Click-through, and stacked just above its window, so it disappears
/// behind whatever covers that window.
@MainActor
final class AutopilotFrame {
    private let panel: OverlayPanel
    private let glow: AutopilotGlowView?
    private let plain: AutopilotLineView?
    private var relativeTo: CGWindowID = 0
    private var generation = 0
    private var drawing = false

    init() {
        // Not `.zero`: a Metal view that starts out with no size in a panel with no size goes on
        // drawing after both are resized, but none of it reaches the screen.
        let start = NSRect(x: 0, y: 0, width: 200, height: 200)
        panel = OverlayPanel(contentRect: start, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .normal
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]

        glow = AutopilotGlowView.make(frame: start)
        // Without Metal, a plain gold line.
        plain = glow == nil ? AutopilotLineView(frame: start) : nil
        panel.contentView = glow ?? plain
    }

    /// The frame's own window, for stacking the notch on top of it.
    var windowNumber: CGWindowID { CGWindowID(max(0, panel.windowNumber)) }

    /// `axFrame` is the window's frame in top-left screen coordinates.
    func show(over axFrame: CGRect, above windowID: CGWindowID) {
        generation += 1
        relativeTo = windowID
        panel.alphaValue = 1
        place(over: axFrame)
        restack()
        setDrawing(true)
    }

    func place(over axFrame: CGRect) {
        let mainHeight = CGDisplayBounds(CGMainDisplayID()).height
        let pad = AutopilotGlowView.pad
        panel.setFrame(NSRect(x: axFrame.minX - pad, y: mainHeight - axFrame.maxY - pad,
                              width: axFrame.width + 2 * pad, height: axFrame.height + 2 * pad), display: true)
    }

    /// Puts the frame back just above its window.
    func restack() {
        if relativeTo == 0 {
            panel.orderFrontRegardless()
        } else {
            panel.order(.above, relativeTo: Int(relativeTo))
        }
    }

    func setActing(_ acting: Bool) {
        glow?.acting = acting
        plain?.acting = acting
    }

    private func setDrawing(_ visible: Bool) {
        guard visible != drawing else { return }
        drawing = visible
        glow?.run(visible)
        plain?.layer?.speed = visible ? 1 : 0
    }

    func refreshVisibility() {
        setDrawing(panel.isVisible && panel.occlusionState.contains(.visible))
    }

    /// Takes the frame off screen without ending it (the window is minimized or on another Space).
    func setVisible(_ visible: Bool) {
        if visible {
            guard !panel.isVisible else { return }
            restack()
            setDrawing(true)
        } else {
            guard panel.isVisible else { return }
            panel.orderOut(nil)
            // Nothing to draw for while it cannot be seen.
            setDrawing(false)
        }
    }

    /// Fades the frame out and removes it.
    func finish() {
        generation += 1
        let mine = generation
        fadeOut()
        // Captures the frame strongly on purpose: its owner lets go of it right after this call.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 650_000_000)
            guard self.generation == mine else { return }
            self.panel.orderOut(nil)
            self.glow?.run(false)
        }
    }

    // Kept synchronous: inside an async context the compiler picks AppKit's async animation API instead.
    private func fadeOut() {
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0.6
        panel.animator().alphaValue = 0
        NSAnimationContext.endGrouping()
    }
}

/// Draws the frame's line, glow and dither in a shader, so the dither can be as fine as the display
/// allows and the pulse can move through it smoothly.
@MainActor
final class AutopilotGlowView: MTKView {
    /// Room around the window for the glow outside the line.
    static let pad: CGFloat = 16
    static let radius: CGFloat = 12

    var acting = false {
        didSet {
            preferredFramesPerSecond = acting ? 30 : 10
            if isPaused { needsDisplay = true }
        }
    }

    private var pipeline: MTLRenderPipelineState?
    private var commandQueue: MTLCommandQueue?
    /// 0 while watching, 1 while acting, eased between the two so the frame does not jump.
    private var level: Float = 0
    /// Position in the current pulse, 0...1. Kept here rather than derived from the clock, so the
    /// pulse keeps its place when its length changes.
    private var phase: Double = 0
    private var seconds: Double = 0
    private var lastDraw: CFTimeInterval = 0
    private var still = false

    /// Nil when this Mac has no Metal device or the shader does not build.
    static func make(frame: NSRect) -> AutopilotGlowView? {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        let view = AutopilotGlowView(frame: frame, device: device)
        return view.prepare(device) ? view : nil
    }

    private func prepare(_ device: MTLDevice) -> Bool {
        guard let library = try? device.makeLibrary(source: AutopilotGlowView.shader, options: nil),
              let queue = device.makeCommandQueue() else { return false }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "glow_vertex")
        descriptor.fragmentFunction = library.makeFunction(name: "glow_fragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let state = try? device.makeRenderPipelineState(descriptor: descriptor) else { return false }
        pipeline = state
        commandQueue = queue

        colorPixelFormat = .bgra8Unorm
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        layer?.isOpaque = false
        // A slow pulse does not need more, and an auto-pilot can run for half an hour.
        preferredFramesPerSecond = 10
        isPaused = true
        return true
    }

    /// Starts or stops drawing. With Reduce Motion the frame is drawn once, without the pulse.
    func run(_ on: Bool) {
        still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        lastDraw = 0
        enableSetNeedsDisplay = still
        isPaused = !on || still
        if on && still { needsDisplay = true }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if isPaused { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let pipeline, let commandQueue, bounds.width > 4 * Self.pad, bounds.height > 4 * Self.pad,
              let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let buffer = commandQueue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }

        let now = CACurrentMediaTime()
        let step = lastDraw == 0 ? 0 : min(0.1, now - lastDraw)
        lastDraw = now
        if still {
            level = acting ? 1 : 0
            phase = 0.5
        } else {
            level += ((acting ? 1 : 0) - level) * Float(min(1, step * 5))
            // One pulse takes 2.8 s while watching and 1.15 s while acting.
            let period = 2.8 + (1.15 - 2.8) * Double(level)
            phase = (phase + step / period).truncatingRemainder(dividingBy: 1)
            seconds += step
        }

        let scale = Float(window?.backingScaleFactor ?? 2)
        var uniforms: [SIMD4<Float>] = [
            SIMD4(Float(bounds.width), Float(bounds.height), Float(Self.pad), Float(Self.radius)),
            SIMD4(Float(phase), level, scale, Float(seconds)),
        ]
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<SIMD4<Float>>.stride * uniforms.count, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }

    static let shader = """
    #include <metal_stdlib>
    using namespace metal;

    struct Varyings {
        float4 position [[position]];
        float2 uv;
    };

    struct Uniforms {
        float4 box;      // view size in points, room around the window, corner radius
        float4 params;   // pulse phase 0...1, acting 0...1, pixels per point, seconds
    };

    \(Gold.shader)

    // One triangle that covers the view.
    vertex Varyings glow_vertex(uint index [[vertex_id]]) {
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

    // Interleaved gradient noise: a dither threshold with no visible grid, so a fade reads as a
    // gradient of fine grain instead of a pattern of squares.
    static float grain(float2 cell) {
        return fract(52.9829189 * fract(dot(cell, float2(0.06711056, 0.00583715))));
    }

    fragment float4 glow_fragment(Varyings in [[stage_in]], constant Uniforms &u [[buffer(0)]]) {
        float2 size = u.box.xy;
        float pad = u.box.z;
        float radius = u.box.w;
        float phase = u.params.x;
        float acting = u.params.y;
        float scale = u.params.z;
        float seconds = u.params.w;

        // How far inside the window's rounded outline this point is (negative outside it).
        float2 p = in.uv * size;
        float2 q = abs(p - size * 0.5) - (size * 0.5 - pad - radius);
        float inset = radius - length(max(q, 0.0)) - min(max(q.x, q.y), 0.0);

        float depth = mix(12.0, 92.0, acting);
        if (inset > depth * 1.1) { return float4(0.0); }

        // The pulse: a breath that swells and settles, and a ring it sends inward, fading as it goes.
        float breath = 0.5 - 0.5 * cos(6.2831853 * phase);
        float reach = depth * (0.24 + 0.14 * breath);
        float ringAt = phase * depth * 1.05;
        float ringWidth = depth * 0.17;
        float ring = exp(-pow((inset - ringAt) / ringWidth, 2.0)) * (1.0 - phase) * (1.0 - phase);

        float strength = mix(0.35, 1.0, acting);
        float density = exp(-max(inset, 0.0) / reach) * (0.6 + 0.4 * breath) * strength + ring * mix(0.34, 0.5, acting);
        density = clamp(density, 0.0, 1.0) * (1.0 - smoothstep(depth * 0.7, depth * 1.1, inset));

        // Fine dither: cells of one point (two pixels on a Retina display).
        float2 cell = floor(p * scale / max(1.0, round(scale)));
        float lit = step(grain(cell), density);
        // A soft wash under the grain, so the band reads as a gradient even where the grain is sparse.
        float wash = density * density * 0.4;
        float inner = wash + (1.0 - wash) * lit * 0.9;

        // The frame is one piece of gold: bands of shadow and highlight lie diagonally across it and
        // shift a little with each breath, the way a metal edge catches the light as it moves.
        float2 unit = p / size;
        float3 metalHere = sheen(unit.x * 0.95 + unit.y * 0.7 + 0.06 * sin(6.2831853 * phase));
        // Deeper into the window the metal falls into shadow; right at the edge it is brightest.
        float3 color = mix(metalHere, goldDeep, 0.6 * smoothstep(0.0, depth * 0.8, inset));
        color = mix(color, goldShine, 0.4 * exp(-max(inset, 0.0) / 3.5));
        // A few grains flash.
        float sparkle = lit * step(0.988, hash(cell + floor(seconds * 9.0)));
        color = mix(color, goldShine, sparkle);

        // The line on the window's edge, and a glow outside it.
        float line = (1.0 - smoothstep(0.3, mix(1.0, 1.7, acting), abs(inset - 0.6))) * (0.78 + 0.22 * breath);
        float outer = exp(inset / (3.5 + 3.0 * breath)) * (0.3 + 0.3 * breath) * mix(0.8, 1.0, acting);

        float alpha = inset > 0.0 ? max(inner, line) : max(outer, line);
        color = mix(color, mix(metalHere, goldShine, 0.3), line);
        // Outside the window there is only the soft glow, in the plain metal.
        color = inset > 0.0 ? color : mix(goldBase, color, line);
        return float4(color * alpha, alpha);
    }
    """
}

/// The fallback frame for a Mac without Metal: a gold line that breathes.
final class AutopilotLineView: NSView {
    private let edge = CAShapeLayer()

    var acting = false {
        didSet { needsLayout = true }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        edge.fillColor = nil
        edge.strokeColor = OverlayView.gold.cgColor
        edge.shadowColor = OverlayView.gold.cgColor
        edge.shadowOffset = .zero
        edge.shadowOpacity = 1
        layer?.addSublayer(edge)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        let pad = AutopilotGlowView.pad, radius = AutopilotGlowView.radius
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        edge.frame = bounds
        edge.path = CGPath(roundedRect: bounds.insetBy(dx: pad, dy: pad), cornerWidth: radius, cornerHeight: radius,
                           transform: nil)
        edge.lineWidth = acting ? 3 : 1
        edge.shadowRadius = acting ? 12 : 8
        CATransaction.commit()

        edge.removeAllAnimations()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let breathe = CABasicAnimation(keyPath: "opacity")
        breathe.fromValue = 0.5
        breathe.toValue = 1
        breathe.duration = acting ? 0.6 : 1.4
        breathe.autoreverses = true
        breathe.repeatCount = .infinity
        breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        edge.add(breathe, forKey: "breathe")
    }
}
