import Foundation

/// JSON that keeps the order of its keys and the exact spelling of its values, so that a file
/// can be changed in one place and written back with the rest as it was.
indirect enum OrderedJSON {
    case object([(key: String, value: OrderedJSON)])
    case array([OrderedJSON])
    /// A string, number, true, false or null, spelled as it was in the file.
    case literal(String)

    /// Nil when the text is not plain JSON.
    init?(_ text: String) {
        guard (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed)) != nil else { return nil }
        var rest = Array(text.utf8)[...]
        self = Self.parse(&rest)
    }

    // The text is known to be valid here, so this only has to find where things end.
    private static func parse(_ rest: inout ArraySlice<UInt8>) -> OrderedJSON {
        func skip() { while let byte = rest.first, [0x20, 0x09, 0x0A, 0x0D, 0x2C, 0x3A].contains(byte) { rest.removeFirst() } }
        func string() -> String {
            let start = rest.startIndex
            var index = start + 1
            while rest[index] != UInt8(ascii: "\"") { index += rest[index] == UInt8(ascii: "\\") ? 2 : 1 }
            defer { rest = rest[(index + 1)...] }
            return String(decoding: rest[start...index], as: UTF8.self)
        }
        skip()
        switch rest.first {
        case UInt8(ascii: "{"):
            rest.removeFirst()
            var pairs: [(key: String, value: OrderedJSON)] = []
            skip()
            while rest.first != UInt8(ascii: "}") {
                let key = string()
                pairs.append((key, parse(&rest)))
                skip()
            }
            rest.removeFirst()
            return .object(pairs)
        case UInt8(ascii: "["):
            rest.removeFirst()
            var items: [OrderedJSON] = []
            skip()
            while rest.first != UInt8(ascii: "]") {
                items.append(parse(&rest))
                skip()
            }
            rest.removeFirst()
            return .array(items)
        case UInt8(ascii: "\""):
            return .literal(string())
        default:
            let end = rest.firstIndex { [0x20, 0x09, 0x0A, 0x0D, 0x2C, 0x5D, 0x7D].contains($0) } ?? rest.endIndex
            defer { rest = rest[end...] }
            return .literal(String(decoding: rest[..<end], as: UTF8.self))
        }
    }

    func text(indent: String = "") -> String {
        let inner = indent + "  "
        switch self {
        case .literal(let text): return text
        case .array(let items):
            return items.isEmpty ? "[]" : "[\n" + items.map { inner + $0.text(indent: inner) }.joined(separator: ",\n") + "\n\(indent)]"
        case .object(let pairs):
            return pairs.isEmpty ? "{}" : "{\n" + pairs.map { "\(inner)\($0.key): \($0.value.text(indent: inner))" }.joined(separator: ",\n") + "\n\(indent)}"
        }
    }

    /// A member of an object, by its plain name.
    subscript(key: String) -> OrderedJSON? {
        get {
            guard case .object(let pairs) = self else { return nil }
            return pairs.first { $0.key == "\"\(key)\"" }?.value
        }
        set {
            guard case .object(var pairs) = self else { return }
            let index = pairs.firstIndex { $0.key == "\"\(key)\"" }
            switch (index, newValue) {
            case (let index?, let value?): pairs[index].value = value
            case (let index?, nil): pairs.remove(at: index)
            case (nil, let value?): pairs.append(("\"\(key)\"", value))
            case (nil, nil): break
            }
            self = .object(pairs)
        }
    }
}

/// Puts Respool's permission hook into Claude Code's settings, and takes it out again. This is
/// the one file of Claude Code's that Respool writes, and only when the user turns the
/// feature on or off.
enum HookInstaller {
    enum Failure: Error {
        /// The file is not plain JSON, or not shaped as expected. It is left alone.
        case unreadable
        case unwritable
    }

    /// What marks a hook as Respool's, wherever the app it names may be.
    static let mark = "--permission-hook"

    static var settings: URL {
        // Written through links, which would otherwise be replaced by a plain file.
        Paths.home.appendingPathComponent(".claude/settings.json").resolvingSymlinksInPath()
    }

    /// The command Claude Code runs. It does nothing when the app is gone.
    static func command(for binary: String) -> String {
        let quoted = "'" + binary.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return "[ -x \(quoted) ] && exec \(quoted) \(mark); exit 0"
    }

    static func isInstalled(in file: URL = settings) -> Bool {
        guard let text = try? String(contentsOf: file, encoding: .utf8), let root = OrderedJSON(text),
              case .array(let groups)? = root["hooks"]?["PermissionRequest"] else { return false }
        return groups.contains(where: isOurs)
    }

    private static func isOurs(_ group: OrderedJSON) -> Bool {
        guard case .array(let hooks)? = group["hooks"], !hooks.isEmpty else { return false }
        return hooks.allSatisfy { hook in
            if case .literal(let command)? = hook["command"] { return command.contains(mark) && command.contains("Respool") }
            return false
        }
    }

    /// Adds the hook, replacing an older one of Respool's. Everything else stays as it is.
    static func install(binary: String, in file: URL = settings) throws {
        try change(file) { groups in
            let command = String(decoding: try JSONEncoder().encode(command(for: binary)), as: UTF8.self).replacingOccurrences(of: "\\/", with: "/")
            groups.removeAll(where: isOurs)
            // An hour to answer in. Claude Code's own question waits beside it without a limit.
            groups.append(.object([("\"hooks\"", .array([.object([
                ("\"type\"", .literal("\"command\"")), ("\"command\"", .literal(command)), ("\"timeout\"", .literal("3600")),
            ])]))]))
        }
    }

    static func remove(from file: URL = settings) throws {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        try change(file) { $0.removeAll(where: isOurs) }
    }

    private static func change(_ file: URL, _ edit: (inout [OrderedJSON]) throws -> Void) throws {
        let manager = FileManager.default
        let before = manager.fileExists(atPath: file.path) ? try? String(contentsOf: file, encoding: .utf8) : "{}"
        guard let before, var root = OrderedJSON(before), case .object = root else { throw Failure.unreadable }
        var hooks = root["hooks"] ?? .object([])
        guard case .object = hooks else { throw Failure.unreadable }
        var groups: [OrderedJSON] = []
        if let present = hooks["PermissionRequest"] {
            guard case .array(let items) = present else { throw Failure.unreadable }
            groups = items
        }
        try edit(&groups)
        // What this leaves empty goes too, so that turning the feature off leaves no trace.
        hooks["PermissionRequest"] = groups.isEmpty ? nil : .array(groups)
        if case .object(let events) = hooks, events.isEmpty { root["hooks"] = nil } else { root["hooks"] = hooks }

        let after = root.text() + "\n"
        guard OrderedJSON(after) != nil else { throw Failure.unreadable }
        do {
            if manager.fileExists(atPath: file.path) {
                let copy = Paths.support.appendingPathComponent("claude-settings-backup.json")
                try Data(before.utf8).write(to: copy, options: .atomic)
                try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: copy.path)
            }
            let mode = (try? manager.attributesOfItem(atPath: file.path))?[.posixPermissions]
            try Data(after.utf8).write(to: file, options: .atomic)
            if let mode { try manager.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path) }
        } catch {
            throw Failure.unwritable
        }
    }
}
