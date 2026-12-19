import Foundation

/// Append-only local record of every command: what was asked, what Midas did, how it ended.
/// One JSON object per line at ~/Library/Logs/Midas/activity.jsonl. Never leaves this Mac.
final class ActivityLog: @unchecked Sendable {
    static let shared = ActivityLog()

    /// Rotate the log once it exceeds 5 MB, keeping one previous file (`activity.jsonl.1`).
    private static let maxFileBytes: UInt64 = 5 * 1024 * 1024
    private static let formatterLock = NSLock()
    private static let isoFormatter = ISO8601DateFormatter()

    let fileURL: URL
    private let queue = DispatchQueue(label: "midas.activity-log")

    private init() {
        let logs = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Midas", isDirectory: true)
        fileURL = logs.appendingPathComponent("activity.jsonl")
    }

    static func timestamp(_ date: Date) -> String {
        formatterLock.withLock { isoFormatter.string(from: date) }
    }

    func append(_ record: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(record),
              let json = try? JSONSerialization.data(withJSONObject: record) else { return }
        let line = json + Data("\n".utf8)
        let url = fileURL
        queue.async {
            let manager = FileManager.default
            let directory = url.deletingLastPathComponent()
            try? manager.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            if manager.fileExists(atPath: url.path) {
                if let attrs = try? manager.attributesOfItem(atPath: url.path),
                   let size = attrs[.size] as? UInt64,
                   size >= Self.maxFileBytes {
                    let backup = directory.appendingPathComponent("activity.jsonl.1")
                    try? manager.removeItem(at: backup)
                    try? manager.moveItem(at: url, to: backup)
                }
            }
            if !manager.fileExists(atPath: url.path) {
                manager.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
            } else {
                try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            }
            guard let handle = try? FileHandle(forWritingTo: url) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        }
    }
}
