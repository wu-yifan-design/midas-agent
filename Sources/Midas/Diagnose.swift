import AppKit
import ApplicationServices

/// Developer aids that run instead of the app. See `MidasApp.main`.
enum Diagnose {
    /// How the frontmost window of the named app reads to Midas.
    static func outline(appNamed name: String, cold: Bool = false) -> String {
        guard AXIsProcessTrusted() else {
            return "Midas has no Accessibility permission in this run. Start it with `open`, not from a shell.\n"
        }
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return "Could not list windows.\n"
        }
        var report = ""
        var found = 0
        for info in list { // front to back
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let owner = info[kCGWindowOwnerName as String] as? String,
                  owner.localizedCaseInsensitiveContains(name),
                  let pid = info[kCGWindowOwnerPID as String] as? Int32,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  bounds.width > 200, bounds.height > 200 else { continue }
            let windowID = CGWindowID((info[kCGWindowNumber as String] as? Int) ?? 0)
            guard let target = WindowPicker.target(pid: pid, bounds: bounds, windowID: windowID) else { continue }
            found += 1
            report += "=== Window \(found) ===\n"
            if cold {
                // As the app is before any assistive client has spoken to it.
                let offManual = axSet(target.app, "AXManualAccessibility", kCFBooleanFalse)
                let offEnhanced = axSet(target.app, "AXEnhancedUserInterface", kCFBooleanFalse)
                usleep(1_500_000)
                report += "Switched off: AXManualAccessibility \(offManual), AXEnhancedUserInterface \(offEnhanced)\n"
                let controller = AXController()
                let began = Date()
                let lines = controller.snapshot(target).split(separator: "\n").count
                report += String(format: "Cold first read: %d lines after %.2f s\n", lines, Date().timeIntervalSince(began))
                // How the tree comes back over the next seconds, read without waiting.
                var timeline: [String] = []
                for _ in 0..<32 {
                    usleep(250_000)
                    let count = AXController().signatureCount(target)
                    timeline.append(String(format: "%.1fs:%d", Date().timeIntervalSince(began), count))
                }
                report += "Lines over time: " + timeline.joined(separator: " ") + "\n"
            }
            let started = Date()
            report += AXController().diagnosis(target)
            report += String(format: "Read in %.2f s\n\n", Date().timeIntervalSince(started))
            if found >= 3 { break }
        }
        return found == 0 ? "No window of an app named \"\(name)\" is on screen.\n" : report
    }
}
