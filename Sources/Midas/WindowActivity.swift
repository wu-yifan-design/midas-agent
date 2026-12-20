import ApplicationServices
import Foundation

/// One stream per window. AX notifications are hints only. Some apps advertise them
/// without sending any, and changes to descendants don't always reach the window.
@MainActor
final class WindowActivity {
    let updates: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation
    private var observer: AXObserver?
    private var timer: Timer?
    private var pending: Task<Void, Never>?

    init(target: Target, interval: TimeInterval) {
        let pair = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        updates = pair.stream
        continuation = pair.continuation
        var source: AXObserver?
        var observing = false
        let callback: AXObserverCallback = { _, _, _, context in
            guard let context else { return }
            // This observer's source is attached only to the main run loop.
            MainActor.assumeIsolated {
                Unmanaged<WindowActivity>.fromOpaque(context).takeUnretainedValue().changed()
            }
        }
        if AXObserverCreate(target.pid, callback, &source) == .success, let source {
            let context = Unmanaged.passUnretained(self).toOpaque()
            for name in ["AXValueChanged", "AXTitleChanged", "AXLayoutChanged", "AXSelectedChildrenChanged"] {
                if AXObserverAddNotification(source, target.window, name as CFString, context) == .success {
                    observing = true
                }
            }
            if observing {
                observer = source
                CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(source), .commonModes)
            }
        }
        let fallback = observing ? max(12, interval) : interval
        let sink = continuation
        timer = Timer.scheduledTimer(withTimeInterval: fallback, repeats: true) { _ in sink.yield(()) }
        timer?.tolerance = 0.5
        sink.yield(())
    }

    /// Coalesce bursts without postponing a check forever on a constantly updating page.
    private func changed() {
        guard pending == nil else { return }
        pending = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 350_000_000) } catch { return }
            self?.continuation.yield(())
            self?.pending = nil
        }
    }

    func stop() {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            self.observer = nil
        }
        timer?.invalidate()
        pending?.cancel()
        continuation.finish()
    }
}
