import AppKit
import CoreText

/// The Midas brand, as far as the app carries it: a near-black ground, marble-white type, the gold
/// from `Gold`, the serif wordmark with its spark, the pixel "Agent", and the marble hand.
/// The launch site and the Figma board "Branding v1" are where these come from.
enum Brand {
    /// The ground everything sits on.
    static let ink = NSColor(srgbRed: 7 / 255, green: 7 / 255, blue: 7 / 255, alpha: 1)
    /// Type and marks.
    static let marble = NSColor(srgbRed: 236 / 255, green: 232 / 255, blue: 223 / 255, alpha: 1)
    /// Body text, captions, and hairlines, as the site sets them.
    static let text = marble.withAlphaComponent(0.74)
    static let quiet = marble.withAlphaComponent(0.46)
    static let rule = marble.withAlphaComponent(0.14)

    /// Makes the fonts in `Resources/Brand/Fonts` available to this process, once. macOS ships
    /// neither of the brand's faces, so the app carries them (both under the Open Font License,
    /// whose texts sit beside the font files).
    private static let fontsRegistered: Bool = {
        guard let folder = Bundle.main.resourceURL?.appendingPathComponent("Brand/Fonts", isDirectory: true),
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        else { return false }
        for url in files where url.pathExtension.lowercased() == "ttf" {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
        return true
    }()

    /// Headings: Cormorant Upright, in regular, medium or semibold. It is a display face with a
    /// small x-height, so it wants to be set a few points larger than a system heading.
    /// Falls back to the system serif if the bundled fonts are missing.
    static func serif(_ size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        _ = fontsRegistered
        let cut = weight >= .semibold ? "SemiBold" : (weight >= .medium ? "Medium" : "Regular")
        if let font = NSFont(name: "CormorantUpright-" + cut, size: size) { return font }
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        guard let descriptor = base.fontDescriptor.withDesign(.serif) else { return base }
        return NSFont(descriptor: descriptor, size: size) ?? base
    }

    /// Body text and captions: Inter. Falls back to the system font if the bundled fonts are missing.
    static func sans(_ size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        _ = fontsRegistered
        // Inter is one variable font; the weight is a position on its "wght" axis.
        let heaviness: CGFloat = weight >= .bold ? 700 : (weight >= .semibold ? 600 : (weight >= .medium ? 500 : 400))
        let weightAxis = 0x7767_6874 // "wght"
        let descriptor = NSFontDescriptor(fontAttributes: [
            .family: "Inter",
            .variation: [weightAxis: heaviness],
        ])
        if let font = NSFont(descriptor: descriptor, size: size), font.familyName == "Inter" { return font }
        return .systemFont(ofSize: size, weight: weight)
    }

    /// A drawing from `Resources/Brand` in the app bundle: "wordmark", "agent" (both white vector
    /// art) or "hand".
    static func image(_ name: String) -> NSImage? {
        guard let folder = Bundle.main.resourceURL?.appendingPathComponent("Brand", isDirectory: true) else {
            return nil
        }
        for kind in ["svg", "png"] {
            let url = folder.appendingPathComponent(name).appendingPathExtension(kind)
            if let image = NSImage(contentsOf: url) { return image }
        }
        return nil
    }

    /// The four-point spark that dots the wordmark's "i".
    static func spark(in rect: CGRect) -> CGPath {
        // Drawn in a 24-point box centred on (0, 0), then fitted to `rect`.
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: -12))
        path.addCurve(to: CGPoint(x: 12, y: 0), control1: CGPoint(x: 0.9, y: -5.4), control2: CGPoint(x: 3.8, y: -1.8))
        path.addCurve(to: CGPoint(x: 0, y: 12), control1: CGPoint(x: 3.8, y: 1.8), control2: CGPoint(x: 0.9, y: 5.4))
        path.addCurve(to: CGPoint(x: -12, y: 0), control1: CGPoint(x: -0.9, y: 5.4), control2: CGPoint(x: -3.8, y: 1.8))
        path.addCurve(to: CGPoint(x: 0, y: -12), control1: CGPoint(x: -3.8, y: -1.8), control2: CGPoint(x: -0.9, y: -5.4))
        path.closeSubpath()
        var fit = CGAffineTransform(translationX: rect.midX, y: rect.midY)
            .scaledBy(x: rect.width / 24, y: rect.height / 24)
        return path.copy(using: &fit) ?? path
    }

    /// The spark for the menu bar: a template image, so macOS colours it for light and dark bars.
    static func menuBarSpark(unread: Bool = false) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.addPath(spark(in: rect.insetBy(dx: 1.5, dy: 1.5)))
            context.setFillColor(NSColor.black.cgColor)
            context.fillPath()
            if unread {
                context.fillEllipse(in: CGRect(x: 13, y: 13, width: 4.5, height: 4.5))
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = unread ? "Midas, new auto-pilot result" : "Midas"
        return image
    }

    /// The spark in gold, for use beside a heading.
    static func goldSpark(_ side: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.addPath(spark(in: rect))
            context.clip()
            Gold.gradient()?.draw(in: rect, angle: -45)
            return true
        }
    }

    /// A piece of white brand art recoloured: in the gold ramp when `color` is nil, otherwise in
    /// that colour. The art keeps its shape and its soft edges.
    static func tinted(_ art: NSImage, size: NSSize, color: NSColor? = nil) -> NSImage {
        NSImage(size: size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            // Draw the art, then keep the new colour only where the art is.
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            art.draw(in: rect)
            context.setBlendMode(.sourceIn)
            if let color {
                context.setFillColor(color.cgColor)
                context.fill(rect)
            } else {
                Gold.gradient()?.draw(in: rect, angle: -18)
            }
            context.endTransparencyLayer()
            return true
        }
    }
}
