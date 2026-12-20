import AppKit
import ScreenCaptureKit

/// Screenshot of the target window, for apps whose accessibility tree is empty (canvas apps, some web apps).
enum Capture {
    struct Shot: @unchecked Sendable {
        let jpegBase64: String
        /// Image size in pixels.
        let width: Int
        let height: Int
        /// Image pixels per screen point.
        let scale: CGFloat
        /// The window's frame on screen (top-left coordinates) when the shot was taken.
        let frame: CGRect
    }

    /// Longest image edge sent to the model. Larger images get downscaled server-side,
    /// which would break the mapping from image coordinates back to the screen.
    private static let maxEdge: CGFloat = 1280

    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    @MainActor private static var requested = false

    /// Ask at most once per launch, only for a foreground task that needs the window image.
    @MainActor static func requestIfNeeded() {
        guard !hasPermission, !requested, !Task.isCancelled else { return }
        requested = true
        CGRequestScreenCaptureAccess()
    }

    static func window(_ target: Target) async throws -> Shot {
        let frame = axFrame(target.window) ?? target.frame
        let image = try await image(of: target, frame: frame, maxEdge: maxEdge)

        let bitmap = NSBitmapImageRep(cgImage: image)
        guard let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.6]) else {
            throw MidasError("Could not encode the screenshot.")
        }
        return Shot(jpegBase64: jpeg.base64EncodedString(),
                    width: image.width,
                    height: image.height,
                    scale: CGFloat(image.width) / frame.width,
                    frame: frame)
    }

    /// A picture of the window alone (nothing that overlaps it), at most `maxEdge` pixels on its
    /// longer side. `frame` is the window's frame on screen in points.
    static func image(of target: Target, frame: CGRect, maxEdge: CGFloat) async throws -> CGImage {
        guard hasPermission else {
            throw MidasError("Screen Recording is not allowed for Midas. The user can grant it in Midas Setup.")
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let window = content.windows.first(where: { $0.windowID == target.windowID }) else {
            throw MidasError("Could not find the window to capture.")
        }

        guard frame.width > 1, frame.height > 1 else { throw MidasError("The window has no visible area.") }
        let fit = min(1, maxEdge / max(frame.width, frame.height))

        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int(frame.width * fit))
        configuration.height = max(1, Int(frame.height * fit))
        configuration.scalesToFit = true
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true

        let filter = SCContentFilter(desktopIndependentWindow: window)
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }
}
