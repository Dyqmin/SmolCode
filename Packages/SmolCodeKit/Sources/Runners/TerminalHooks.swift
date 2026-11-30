import AppCore
import Darwin
import Dispatch
import Foundation
import Synchronization

// "Needs you" for terminal Sessions via hooks injected per spawn (ADR 0029, docs/architecture/runners.md).
// Each hook runs a tiny command that forwards its stdin JSON, prefixed with the Marker, to the app over a
// local Unix socket. Nothing is written to the user's settings files: the hooks go in `--settings <json>`.

/// The hook events the terminal Strategy injects, plus anything else that arrives.
public enum HookEventName: Sendable, Hashable {
    case permissionRequest
    case postToolUse
    case stop
    case notification
    case userPromptSubmit
    case other(String)

    public init(rawValue: String) {
        switch rawValue {
        case "PermissionRequest": self = .permissionRequest
        case "PostToolUse": self = .postToolUse
        case "Stop": self = .stop
        case "Notification": self = .notification
        case "UserPromptSubmit": self = .userPromptSubmit
        default: self = .other(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .permissionRequest: "PermissionRequest"
        case .postToolUse: "PostToolUse"
        case .stop: "Stop"
        case .notification: "Notification"
        case .userPromptSubmit: "UserPromptSubmit"
        case .other(let name): name
        }
    }
}

/// One hook invocation reported by a terminal Session's `claude`.
public struct HookEvent: Sendable, Hashable {
    /// The Session, from the Marker the hook command inherited. Attribution uses this, not the payload's
    /// `session_id`, which changes if the user runs `/clear` in the TUI.
    public var session: SessionID
    public var name: HookEventName
    /// The hook's stdin JSON (`session_id`, `transcript_path`, `cwd`, `hook_event_name`, event fields).
    public var payload: JSONValue

    public init(session: SessionID, name: HookEventName, payload: JSONValue) {
        self.session = session
        self.name = name
        self.payload = payload
    }

    /// Decodes a forwarded message: the Marker value, a newline, then the hook's JSON. Nil if the Marker is
    /// missing or the JSON has no `hook_event_name`.
    public init?(message: Data) {
        guard let newline = message.firstIndex(of: UInt8(ascii: "\n")) else { return nil }
        let marker = String(decoding: message[message.startIndex..<newline], as: UTF8.self)
            .trimmingCharacters(in: .whitespaces)
        guard !marker.isEmpty,
              let payload = try? JSONDecoder().decode(JSONValue.self, from: message[(newline + 1)...]),
              let name = payload["hook_event_name"]?.stringValue else { return nil }
        self.init(session: SessionID(marker), name: HookEventName(rawValue: name), payload: payload)
    }

    /// The CLI's own session ID from the payload (differs from `session` after `/clear`).
    public var cliSessionID: String? { payload["session_id"]?.stringValue }
    public var toolName: String? { payload["tool_name"]?.stringValue }
    public var toolInput: JSONValue? { payload["tool_input"] }
    /// `Notification` only, for example `permission_prompt` or `idle_prompt`.
    public var notificationType: String? { payload["notification_type"]?.stringValue }
}

/// Builds the `--settings` JSON with the forwarding hooks.
public struct TerminalHookSettings: Sendable, Equatable {
    /// The hooks injected into every terminal spawn. `UserPromptSubmit` marks a turn as started (ADR 0030).
    public static let events: [HookEventName] = [.permissionRequest, .postToolUse, .stop, .notification,
                                                 .userPromptSubmit]
    /// Seconds the CLI lets a hook run. The forwarder itself gives up after 2 s (`nc -w 2`).
    public static let hookTimeout = 5
    /// The forwarder. Part of macOS; half-closes on stdin EOF and exits once the app closes the connection.
    public static let netcat = "/usr/bin/nc"

    public var socketURL: URL

    public init(socketURL: URL) throws {
        try HookListener.validate(socketURL)
        self.socketURL = socketURL
    }

    /// The hook command: prints the Marker value and a newline, then the hook's stdin JSON, into the socket.
    /// Wrapped in `/bin/sh -c '…'` so it works whatever shell the CLI uses. Output is discarded (a hook's
    /// stdout could be read as a decision) and it always exits 0, so a missing app never blocks the TUI.
    public var command: String {
        let marker = AppIdentity.sessionMarkerEnvironmentKey
        let script = "{ printf \"%s\\n\" \"$\(marker)\"; /bin/cat; } | \(Self.netcat) -U -w 2 \"\(socketURL.path)\""
            + " >/dev/null 2>&1; exit 0"
        return "/bin/sh -c '\(script)'"
    }

    /// `{"hooks":{"<Event>":[{"hooks":[{"type":"command","command":…,"timeout":5}]}],…}}`, no matcher (every
    /// tool and every notification type).
    public var json: String {
        let handler: [String: Any] = ["type": "command", "command": command, "timeout": Self.hookTimeout]
        var hooks: [String: Any] = [:]
        for event in Self.events { hooks[event.rawValue] = [["hooks": [handler]]] }
        let data = try! JSONSerialization.data(withJSONObject: ["hooks": hooks],
                                               options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }
}

public enum HookListenerError: Error, Sendable, Equatable {
    /// The socket path is too long for `sockaddr_un` or has characters the hook command can't quote.
    case invalidSocketPath(String)
    /// Another process (another app instance) is listening on the socket.
    case inUse(String)
    case socket(operation: String, code: Int32)
}

/// Listens on the hook socket and publishes each forwarded message as a `HookEvent`. One per app.
public final class HookListener: Sendable {
    public let socketURL: URL
    /// Decoded events, in arrival order. One consumer (`TerminalAttentionCenter`). Malformed messages are
    /// dropped.
    public let events: AsyncStream<HookEvent>
    private let continuation: AsyncStream<HookEvent>.Continuation
    private let source = Mutex<(any DispatchSourceRead)?>(nil)
    private let connectionQueue = DispatchQueue(label: "Runners.hooks.connection", attributes: .concurrent)

    /// Largest message accepted (a Write tool's `tool_input` carries the whole file).
    static let messageLimit = 16 * 1024 * 1024

    /// `~/Library/Application Support/<AppIdentity.supportFolderName>/hooks.sock`.
    public static var defaultSocketURL: URL {
        URL.applicationSupportDirectory.appending(path: AppIdentity.supportFolderName).appending(path: "hooks.sock")
    }

    public init(socketURL: URL) {
        self.socketURL = socketURL
        (events, continuation) = AsyncStream.makeStream(of: HookEvent.self)
    }

    deinit { stop() }

    static func validate(_ url: URL) throws {
        let path = url.path
        let forbidden = CharacterSet(charactersIn: "'\"$`\\\n")
        guard path.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path),
              path.rangeOfCharacter(from: forbidden) == nil else { throw HookListenerError.invalidSocketPath(path) }
    }

    /// Binds the socket (mode 0600, its folder created), replacing a stale one, and starts accepting.
    public func start() throws {
        try Self.validate(socketURL)
        let path = socketURL.path
        try FileManager.default.createDirectory(at: socketURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: path) {
            if Self.isListening(path) { throw HookListenerError.inUse(path) }
            unlink(path)
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw HookListenerError.socket(operation: "socket", code: errno) }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var address = Self.address(path)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 64) == 0 else {
            let code = errno
            close(fd)
            throw HookListenerError.socket(operation: "bind/listen", code: code)
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue(label: "Runners.hooks.accept"))
        source.setEventHandler { [weak self] in
            while true {
                let client = accept(fd, nil, nil)
                guard client >= 0 else { return }
                self?.handle(client)
            }
        }
        source.setCancelHandler { close(fd) }
        self.source.withLock { old in
            old?.cancel()
            old = source
        }
        source.resume()
    }

    /// Stops accepting, closes and removes the socket. Doesn't finish `events`.
    public func stop() {
        let wasListening = source.withLock { source in
            defer { source = nil }
            source?.cancel()
            return source != nil
        }
        if wasListening { unlink(socketURL.path) }
    }

    private func handle(_ client: Int32) {
        connectionQueue.async { [continuation] in
            defer { close(client) }
            _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) & ~O_NONBLOCK)
            var one: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            var timeout = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            var message = Data()
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                let n = buffer.withUnsafeMutableBytes { read(client, $0.baseAddress, $0.count) }
                if n < 0, errno == EINTR { continue }
                if n <= 0 { break }
                message.append(contentsOf: buffer[0..<n])
                if message.count > Self.messageLimit { return }
            }
            if let event = HookEvent(message: message) { continuation.yield(event) }
        }
    }

    private static func address(_ path: String) -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            let bytes = Array(path.utf8)
            raw.copyBytes(from: bytes.prefix(raw.count - 1))
        }
        return address
    }

    private static func isListening(_ path: String) -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var address = address(path)
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
            }
        }
    }
}
