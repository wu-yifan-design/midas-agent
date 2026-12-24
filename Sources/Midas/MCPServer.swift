import Darwin
import Foundation

/// Local MCP for other agents. The menu-bar app owns the socket; `Midas --mcp` is only a stdio bridge.
enum MCPSocket {
    static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Midas", isDirectory: true)
    }

    static var path: String {
        directory.appendingPathComponent("runtime.sock").path
    }
}

/// Stdio bridge used by Claude Code, Codex and other MCP clients.
enum MCPBridge {
    static func run() -> Never {
        let fd = connectSocket()
        guard fd >= 0 else {
            let message = "Open Midas, then turn on Allow local agents in the menu-bar menu.\n"
            FileHandle.standardError.write(Data(message.utf8))
            exit(1)
        }
        defer { close(fd) }

        let input = FileHandle.standardInput
        let output = FileHandle.standardOutput
        var incoming = Data()
        var outgoing = Data()

        while true {
            let chunk = input.availableData
            if chunk.isEmpty { break }
            incoming.append(chunk)
            if MCPFraming.hasInvalidFrame(incoming) { exit(1) }
            while let message = MCPFraming.decode(from: &incoming) {
                guard let frame = try? MCPFraming.encode(message) else { continue }
                if !writeAll(fd, frame) { exit(1) }
                // Notifications have no reply.
                if message["id"] == nil { continue }
                guard let reply = readFrame(fd, buffer: &outgoing) else { exit(1) }
                guard let encoded = try? MCPFraming.encode(reply) else { exit(1) }
                output.write(encoded)
            }
        }
        exit(0)
    }

    private static func connectSocket() -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let path = MCPSocket.path
        let copied = path.withCString { source -> Bool in
            let limit = MemoryLayout.size(ofValue: addr.sun_path)
            guard strlen(source) < limit else { return false }
            withUnsafeMutablePointer(to: &addr.sun_path) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: limit) { dest in
                    _ = strncpy(dest, source, limit - 1)
                }
            }
            return true
        }
        guard copied else {
            close(fd)
            return -1
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let ok = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockAddr in
                Darwin.connect(fd, sockAddr, size) == 0
            }
        }
        if !ok {
            close(fd)
            return -1
        }
        return fd
    }
}

/// Accepts local MCP clients on a user-only Unix socket.
final class MCPServer: @unchecked Sendable {
    var handle: (@Sendable (String, [String: Any]) async -> WindowRuntime.Outcome)?

    private var listenFD: Int32 = -1
    private var running = false
    private var wantRunning = false
    private var generation = 0
    private let queue = DispatchQueue(label: "midas.mcp")
    private let stateLock = NSLock()
    private let clients = NSLock()
    private var clientFDs: [Int32] = []

    var isRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return running
    }

    func start() {
        stateLock.lock()
        wantRunning = true
        generation += 1
        let gen = generation
        stateLock.unlock()
        queue.async { [weak self] in self?.listen(generation: gen) }
    }

    func stop() {
        stateLock.lock()
        wantRunning = false
        generation += 1
        let listener = listenFD
        listenFD = -1
        running = false
        stateLock.unlock()
        if listener >= 0 {
            shutdown(listener, SHUT_RDWR)
            close(listener)
        }
        clients.lock()
        let open = clientFDs
        clients.unlock()
        // Wake the reader. `serve` is the only closer, so a reused descriptor is not closed twice.
        for fd in open { shutdown(fd, SHUT_RDWR) }
        unlink(MCPSocket.path)
    }

    private func listen(generation gen: Int) {
        stateLock.lock()
        let shouldRun = wantRunning && generation == gen
        stateLock.unlock()
        guard shouldRun else { return }

        try? FileManager.default.createDirectory(
            at: MCPSocket.directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        unlink(MCPSocket.path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let path = MCPSocket.path
        let copied = path.withCString { source -> Bool in
            let limit = MemoryLayout.size(ofValue: addr.sun_path)
            guard strlen(source) < limit else { return false }
            withUnsafeMutablePointer(to: &addr.sun_path) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: limit) { dest in
                    _ = strncpy(dest, source, limit - 1)
                }
            }
            return true
        }
        guard copied else {
            close(fd)
            return
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockAddr in
                Darwin.bind(fd, sockAddr, size) == 0
            }
        }
        guard bound, Darwin.listen(fd, 4) == 0 else {
            close(fd)
            return
        }
        chmod(MCPSocket.path, 0o600)

        stateLock.lock()
        let stillWanted = wantRunning && generation == gen
        if stillWanted {
            listenFD = fd
            running = true
        }
        stateLock.unlock()
        guard stillWanted else {
            close(fd)
            unlink(MCPSocket.path)
            return
        }

        defer {
            stateLock.lock()
            let ours = listenFD == fd
            if ours {
                listenFD = -1
                running = false
            }
            stateLock.unlock()
            if ours { close(fd) }
            if ours { unlink(MCPSocket.path) }
        }

        while true {
            stateLock.lock()
            let keepGoing = wantRunning && generation == gen && listenFD == fd
            stateLock.unlock()
            if !keepGoing { break }
            let client = accept(fd, nil, nil)
            if client < 0 { break }
            clients.lock()
            clientFDs.append(client)
            clients.unlock()
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.serve(client)
            }
        }
    }

    private func serve(_ fd: Int32) {
        defer {
            close(fd)
            clients.lock()
            clientFDs.removeAll { $0 == fd }
            clients.unlock()
        }
        var buffer = Data()
        while true {
            stateLock.lock()
            let keepGoing = wantRunning
            stateLock.unlock()
            if !keepGoing { break }
            guard let message = readFrame(fd, buffer: &buffer) else { break }
            let reply = handleMessage(message)
            if let reply {
                guard let frame = try? MCPFraming.encode(reply), writeAll(fd, frame) else { break }
            }
        }
    }

    private func handleMessage(_ message: [String: Any]) -> [String: Any]? {
        switch WindowMCP.route(message, version: Config.version) {
        case .ignore:
            return nil
        case .reply(let reply):
            return reply
        case .error(let id, let code, let text):
            return WindowMCP.error(id: id, code: code, message: text)
        case .call(let id, let name, let arguments):
            let outcome = waitForCall(name, arguments)
            return WindowMCP.toolResult(
                id: id, text: outcome.text, isError: outcome.isError,
                imageJPEGBase64: outcome.imageJPEGBase64
            )
        }
    }

    /// The socket thread waits for the runtime. One call at a time is enforced there.
    private func waitForCall(_ name: String, _ arguments: [String: Any]) -> WindowRuntime.Outcome {
        let semaphore = DispatchSemaphore(value: 0)
        let box = OutcomeBox()
        let handler = handle
        Task {
            if let handler {
                box.store(await handler(name, arguments))
            }
            semaphore.signal()
        }
        semaphore.wait()
        return box.load()
    }
}

private final class OutcomeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var outcome = WindowRuntime.Outcome(text: "Midas could not run that tool.", isError: true)

    func store(_ value: WindowRuntime.Outcome) {
        lock.lock()
        outcome = value
        lock.unlock()
    }

    func load() -> WindowRuntime.Outcome {
        lock.lock()
        defer { lock.unlock() }
        return outcome
    }
}

private func readFrame(_ fd: Int32, buffer: inout Data) -> [String: Any]? {
    while true {
        if MCPFraming.hasInvalidFrame(buffer) { return nil }
        if let message = MCPFraming.decode(from: &buffer) { return message }
        var chunk = [UInt8](repeating: 0, count: 4096)
        let n = read(fd, &chunk, chunk.count)
        if n <= 0 { return nil }
        buffer.append(chunk, count: n)
    }
}

private func writeAll(_ fd: Int32, _ data: Data) -> Bool {
    data.withUnsafeBytes { raw in
        guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return false }
        var sent = 0
        while sent < data.count {
            let n = write(fd, base + sent, data.count - sent)
            if n <= 0 { return false }
            sent += n
        }
        return true
    }
}
