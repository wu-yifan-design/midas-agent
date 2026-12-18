import AppKit

/// Midas's gold. Not a flat yellow: a metal, which reads as gold because of how it runs from a
/// bronze shadow through warm mid-tones to a pale highlight and back. Solid uses take one of the
/// named tones; edges and glows use the whole ramp, in AppKit drawing and in the shaders alike.
enum Gold {
    private static func tone(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor {
        NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
    }

    /// The shadow side of the metal.
    static let deep = tone(0.43, 0.32, 0.14)
    /// The colour for solid marks and glows.
    static let base = tone(0.80, 0.64, 0.33)
    /// For text on black.
    static let light = tone(0.94, 0.83, 0.56)
    /// The highlight.
    static let shine = tone(1.0, 0.96, 0.82)

    /// The ramp across a piece of metal: shadow, highlight, a darker band, a second softer highlight.
    static let stops: [(at: CGFloat, color: NSColor)] = [
        (0.00, tone(0.47, 0.35, 0.15)),
        (0.20, tone(0.79, 0.63, 0.32)),
        (0.40, tone(1.00, 0.95, 0.78)),
        (0.54, tone(0.82, 0.66, 0.34)),
        (0.74, tone(0.55, 0.42, 0.19)),
        (0.90, tone(0.93, 0.82, 0.54)),
        (1.00, tone(0.74, 0.58, 0.28)),
    ]

    static func gradient(alpha: CGFloat = 1) -> NSGradient? {
        var locations = stops.map(\.at)
        return NSGradient(colors: stops.map { $0.color.withAlphaComponent(alpha) }, atLocations: &locations,
                          colorSpace: .sRGB)
    }

    /// A polished plate of the metal for ink type to sit on (the notch when a command is done).
    /// Only the bright half of the ramp, so the type keeps its contrast everywhere on it.
    static func plate() -> NSGradient? {
        var locations: [CGFloat] = [0, 0.3, 0.48, 0.66, 1]
        return NSGradient(colors: [base, light, shine, light, base], atLocations: &locations, colorSpace: .sRGB)
    }

    static var cgColors: [CGColor] { stops.map(\.color.cgColor) }
    static var locations: [NSNumber] { stops.map { NSNumber(value: Double($0.at)) } }

    /// The same ramp for the Metal shaders: `goldRamp(t)` for t in 0...1, and `sheen(x)`, which runs
    /// up and down the ramp as x grows, so it can be slid across a surface without a seam.
    static let shader: String = {
        func vec(_ color: NSColor) -> String {
            String(format: "float3(%.3f, %.3f, %.3f)", color.redComponent, color.greenComponent, color.blueComponent)
        }
        var body = "static float3 goldRamp(float t) {\n    float3 c = \(vec(stops[0].color));\n"
        for index in 1..<stops.count {
            body += String(format: "    c = mix(c, %@, smoothstep(%.3f, %.3f, t));\n",
                           vec(stops[index].color), stops[index - 1].at, stops[index].at)
        }
        body += "    return c;\n}\n\n"
        body += "static float3 sheen(float x) {\n    return goldRamp(abs(fract(x) * 2.0 - 1.0));\n}\n\n"
        body += "constant float3 goldDeep = \(vec(deep));\n"
        body += "constant float3 goldBase = \(vec(base));\n"
        body += "constant float3 goldShine = \(vec(shine));\n"
        return body
    }()
}
