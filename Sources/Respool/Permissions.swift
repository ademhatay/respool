import Foundation

/// Something Claude Code is asking to do, waiting for an answer.
struct PermissionRequest: Identifiable, Hashable {
    let id: UUID
    let sessionID: String
    let tool: String
    /// All of what would be done, as text: the whole command, the whole change. Never shortened.
    let detail: String
    let cwd: String
    let arrived: Date

    /// Whether the detail fits a notification whole. Only then may the notification offer Allow:
    /// nothing is allowed there that was not shown.
    var fitsNotification: Bool { detail.count <= 120 && !detail.contains(where: \.isNewline) }

    /// Reads what Claude Code hands its PermissionRequest hook.
    init?(input: Data, id: UUID = UUID(), arrived: Date = Date()) {
        guard let object = try? JSONSerialization.jsonObject(with: input) as? [String: Any],
              let session = object["session_id"] as? String, let tool = object["tool_name"] as? String else { return nil }
        self.id = id
        self.arrived = arrived
        sessionID = session
        self.tool = tool
        cwd = object["cwd"] as? String ?? ""
        detail = Self.visible(Self.describe(tool: tool, input: object["tool_input"] as? [String: Any] ?? [:]))
    }

    private static func describe(tool: String, input: [String: Any]) -> String {
        func text(_ key: String) -> String { input[key] as? String ?? "" }
        switch tool {
        // Only when the command is all there is; anything beside it is shown as it came.
        case "Bash" where Set(input.keys).isSubset(of: ["command", "description", "timeout"]):
            return text("command")
        case "Write" where Set(input.keys) == ["file_path", "content"]:
            return text("file_path") + "\n\n" + text("content")
        case "Edit" where Set(input.keys).isSubset(of: ["file_path", "old_string", "new_string", "replace_all"]):
            let all = input["replace_all"] as? Bool == true ? " (replace_all)" : ""
            return text("file_path") + all + "\n\n− " + text("old_string") + "\n\n+ " + text("new_string")
        default:
            let options: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            return (try? JSONSerialization.data(withJSONObject: input, options: options))
                .map { String(decoding: $0, as: UTF8.self) } ?? ""
        }
    }

    /// Spells out characters that are invisible or change the order text is shown in, so that
    /// what is read is what would run.
    static func visible(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control where scalar != "\n" && scalar != "\t", .format, .lineSeparator, .paragraphSeparator, .privateUse:
                result.append(contentsOf: "⟨U+\(String(scalar.value, radix: 16, uppercase: true))⟩".unicodeScalars)
            default:
                result.append(scalar)
            }
        }
        return String(result)
    }
}

enum PermissionAnswer: String {
    case allow, deny
}

/// Where the hook and the app meet: a socket only this user can open.
enum PermissionSocket {
    static var path: String {
        ProcessInfo.processInfo.environment["RESPOOL_SOCKET"] ?? Paths.support.appendingPathComponent("permissions.sock").path
    }

    static let maxRequest = 4 * 1024 * 1024

    static func withAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    /// Reads until the other side is done writing, or until a NUL, which ends a question on the
    /// socket (JSON never holds one). Nil when it failed or sent more than is sensible.
    static func readAll(_ file: Int32) -> Data? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(file, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return count == 0 ? data : nil }
            if let end = buffer[0..<count].firstIndex(of: 0) {
                data.append(contentsOf: buffer[0..<end])
                return data
            }
            data.append(contentsOf: buffer[0..<count])
            if data.count > maxRequest { return nil }
        }
    }

    @discardableResult
    static func writeAll(_ file: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let count = write(file, bytes.baseAddress! + sent, bytes.count - sent)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return false }
                sent += count
            }
            return true
        }
    }
}

/// The app's end of the hook. Claude Code runs `Respool --permission-hook` when it asks for
/// permission; that process hands the question over, waits, and prints the answer. Claude Code
/// shows its own question all the while, and whichever is answered first counts. Whenever
/// anything is amiss the hook prints nothing, which leaves the question to Claude Code.
enum PermissionHook {
    /// Tools whose answer is more than yes or no, so they are left to Claude Code.
    static let leftAlone: Set<String> = ["AskUserQuestion", "ExitPlanMode", "EnterPlanMode"]

    static func run() -> Never {
        signal(SIGPIPE, SIG_IGN)
        // A run without anyone at it (`claude -p`, the SDK) shows no question; waiting would hang it.
        let entry = ProcessInfo.processInfo.environment["CLAUDE_CODE_ENTRYPOINT"] ?? ""
        guard !entry.hasPrefix("sdk") else { exit(0) }
        guard let input = PermissionSocket.readAll(STDIN_FILENO),
              let request = PermissionRequest(input: input), !leftAlone.contains(request.tool) else { exit(0) }

        let file = socket(AF_UNIX, SOCK_STREAM, 0)
        let connected = PermissionSocket.withAddress(PermissionSocket.path) { connect(file, $0, $1) } == 0
        guard file >= 0, connected, PermissionSocket.writeAll(file, input + [0]) else { exit(0) }

        // Claude Code does not stop the hook when it quits, so watch for that.
        let parent = getppid()
        DispatchQueue.global().async {
            while getppid() == parent { sleep(1) }
            exit(0)
        }
        let answer = PermissionSocket.readAll(file).flatMap { PermissionAnswer(rawValue: String(decoding: $0, as: UTF8.self)) }
        if let answer { PermissionSocket.writeAll(STDOUT_FILENO, output(for: answer)) }
        exit(0)
    }

    static func output(for answer: PermissionAnswer) -> Data {
        switch answer {
        case .allow:
            return Data(#"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}"#.utf8)
        case .deny:
            return Data(#"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"The user denied this from Respool."}}}"#.utf8)
        }
    }
}

/// Listens for the hook and holds each question open until it is answered or let go.
final class PermissionServer {
    /// Both are called on the main thread.
    var onRequest: ((PermissionRequest) -> Void)?
    var onGone: ((UUID) -> Void)?

    private var listener: Int32 = -1
    private var source: DispatchSourceRead?
    private var open: [UUID: (file: Int32, watch: DispatchSourceRead)] = [:]
    private let path: String

    init(path: String = PermissionSocket.path) {
        self.path = path
    }

    @discardableResult
    func start() -> Bool {
        guard listener < 0 else { return true }
        signal(SIGPIPE, SIG_IGN)
        let file = socket(AF_UNIX, SOCK_STREAM, 0)
        guard file >= 0 else { return false }
        unlink(path)
        // Made readable and writable by this user alone from the moment it exists.
        let mask = umask(0o177)
        let bound = PermissionSocket.withAddress(path) { bind(file, $0, $1) } == 0
        umask(mask)
        guard bound, listen(file, 16) == 0 else {
            close(file)
            return false
        }
        listener = file
        let source = DispatchSource.makeReadSource(fileDescriptor: file, queue: .global(qos: .userInitiated))
        source.setEventHandler { [weak self] in self?.accept(on: file) }
        source.setCancelHandler { close(file) }
        source.resume()
        self.source = source
        return true
    }

    /// Stops listening and lets every open question go, unanswered.
    func stop() {
        guard listener >= 0 else { return }
        source?.cancel()
        source = nil
        listener = -1
        unlink(path)
        Array(open.keys).forEach(release)
    }

    private func accept(on listener: Int32) {
        let file = Darwin.accept(listener, nil, nil)
        guard file >= 0 else { return }
        var user: uid_t = 0, group: gid_t = 0
        guard getpeereid(file, &user, &group) == 0, user == getuid() else {
            close(file)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // A peer that connects and says nothing does not hold a thread for long.
            var limit = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(file, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
            guard let input = PermissionSocket.readAll(file), let request = PermissionRequest(input: input) else {
                close(file)
                return
            }
            DispatchQueue.main.async {
                guard let self, self.listener >= 0 else {
                    close(file)
                    return
                }
                self.hold(request, on: file)
            }
        }
    }

    private func hold(_ request: PermissionRequest, on file: Int32) {
        // The hook says nothing more, so the next thing to read is its end: the user pressed
        // Escape in the terminal, or the session quit.
        let watch = DispatchSource.makeReadSource(fileDescriptor: file, queue: .main)
        watch.setEventHandler { [weak self] in self?.release(request.id) }
        watch.setCancelHandler { close(file) }
        open[request.id] = (file, watch)
        onRequest?(request)
        watch.resume()
    }

    /// Answers a question. False when the hook is no longer there to hear it.
    @discardableResult
    func answer(_ id: UUID, _ answer: PermissionAnswer) -> Bool {
        guard let entry = open[id] else { return false }
        let sent = PermissionSocket.writeAll(entry.file, Data(answer.rawValue.utf8) + [0])
        release(id)
        return sent
    }

    /// Lets a question go without an answer, which leaves it to Claude Code.
    func release(_ id: UUID) {
        guard let entry = open.removeValue(forKey: id) else { return }
        entry.watch.cancel()
        onGone?(id)
    }
}
