import Foundation

/// Append-only local record of every command: what was asked, what Midas did, how it ended.
/// One JSON object per line at ~/Library/Logs/Midas/activity.jsonl. Never leaves this Mac.
final class ActivityLog: @unchecked Sendable {
    static let shared = ActivityLog()

    let fileURL: URL
    private let queue = DispatchQueue(label: "midas.activity-log")

    private init() {
        let logs = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Midas", isDirectory: true)
        fileURL = logs.appendingPathComponent("activity.jsonl")
    }

    func append(_ record: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(record),
              let json = try? JSONSerialization.data(withJSONObject: record) else { return }
        let line = json + Data("\n".utf8)
        let url = fileURL
        queue.async {
            let manager = FileManager.default
            try? manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !manager.fileExists(atPath: url.path) {
                manager.createFile(atPath: url.path, contents: nil)
            }
            guard let handle = try? FileHandle(forWritingTo: url) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        }
    }
}
