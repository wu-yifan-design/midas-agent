import AppKit

@main
enum MidasApp {
    @MainActor
    static func main() {
        // Developer aid: `open -n Midas.app --args --diagnose-outline <app name> <output file>`
        // writes a report on how that app's front window reads to Midas, then quits. It has to be
        // started with `open`, so that it runs with Midas's own Accessibility permission.
        let arguments = CommandLine.arguments
        if arguments.contains("--mcp") {
            MCPBridge.run()
        }
        if let flag = arguments.firstIndex(of: "--diagnose-outline"), flag + 2 < arguments.count {
            // A trailing "cold" first makes the app drop its accessibility tree, then times how
            // long Midas's own first read takes to get it back.
            let report = Diagnose.outline(appNamed: arguments[flag + 1], cold: arguments.last == "cold")
            try? report.write(toFile: arguments[flag + 2], atomically: true, encoding: .utf8)
            return
        }

        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory) // menu-bar only, never steals focus
        // NSApplication holds its delegate weakly, so keep ours alive for the life of the run loop.
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}
