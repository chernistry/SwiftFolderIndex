import Darwin
import Foundation

public struct FolderIndex: Codable, Equatable, Sendable {
    public enum Mode: Sendable { case inventory, outline }

    public struct Options: Sendable {
        public let root: URL
        public let kind: Mode
        public let filter: String

        public init(root: URL, kind: Mode = .inventory, filter: String = "") throws {
            guard root.isFileURL, !root.path.utf8.contains(0),
                  root.host == nil || root.host == "" || root.host == "localhost",
                  let resolved = realpath(root.path, nil) else { throw IndexError("Choose a local folder.") }
            defer { free(resolved) }
            self.init(canonicalRoot: URL(fileURLWithPath: String(cString: resolved), isDirectory: true),
                      kind: kind, filter: filter)
        }

        /// For callers that already resolved the root. Reject unresolved links during traversal.
        public init(canonicalRoot: URL, kind: Mode = .inventory, filter: String = "") {
            self.root = canonicalRoot
            self.kind = kind
            self.filter = filter
        }
    }

    public struct IndexError: LocalizedError {
        public let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    public struct Entry: Codable, Equatable, Sendable {
        public let path: String
        public let size: Int64
        public let headings: [Heading]

        public init(path: String, size: Int64, headings: [Heading]) {
            self.path = path
            self.size = size
            self.headings = headings
        }
    }

    public struct Heading: Codable, Equatable, Sendable {
        public let line: Int
        public let level: Int
        public let text: String

        public init(line: Int, level: Int, text: String) {
            self.line = line
            self.level = level
            self.text = text
        }
    }

    public let entries: [Entry]
    public init(entries: [Entry]) { self.entries = entries }

    public static func collect(_ request: Options, checkStop: () throws -> Void = {}) throws -> FolderIndex {
        try checkStop()
        guard request.root.isFileURL, request.root.host == nil || request.root.host == "" || request.root.host == "localhost",
              request.root.path != "/", !request.root.path.utf8.contains(0) else {
            throw IndexError("Choose a local subfolder.")
        }
        let root = open(request.root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard root >= 0 else { throw IndexError("Choose a readable folder without unresolved links.") }
        var scanner = Scanner(request: request)
        try scanner.walk(root, prefix: "", depth: 0, checkStop: checkStop)
        try checkStop()
        return FolderIndex(entries: scanner.entries.sorted { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) })
    }

    private struct Scanner {
        static let ignored = ["node_modules", "vendor", "build", "deriveddata", "dist", "target",
                              "pods", "carthage", "coverage", "__pycache__", "venv"]
        let request: Options
        var entries: [Entry] = []
        var visited = 0
        var remainingBytes: Int64 = 32 * 1024 * 1024
        var remainingText = 1024 * 1024
        var remainingHeadings = 10_000

        // Takes ownership of fd. Descendants are always opened relative to a pinned parent.
        mutating func walk(_ fd: Int32, prefix: String, depth: Int, checkStop: () throws -> Void) throws {
            guard let directory = fdopendir(fd) else {
                close(fd)
                throw IndexError("Cannot list the folder \(prefix). Check permissions.")
            }
            defer { closedir(directory) }
            while true {
                try checkStop()
                errno = 0
                guard let item = readdir(directory) else {
                    guard errno == 0 else { throw IndexError("Could not finish listing \(prefix). Try again.") }
                    break
                }
                let length = Int(item.pointee.d_namlen)
                guard let name = withUnsafeBytes(of: &item.pointee.d_name, {
                    String(bytes: $0.prefix(length), encoding: .utf8)
                }) else { throw IndexError("A filename is not valid UTF-8. Rename it and try again.") }
                if name == "." || name == ".." { continue }
                visited += 1
                guard visited <= 50_000 else { throw IndexError("Over 50,000 entries. Choose a smaller folder.") }
                if name.utf8.first == 0x2E { continue }
                let path = prefix + name
                var info = stat()
                guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                    throw IndexError("Cannot inspect \(path). Check permissions or retry after changes finish.")
                }
                if info.st_flags & UInt32(UF_HIDDEN) != 0 { continue }
                let type = info.st_mode & S_IFMT
                if type == S_IFDIR {
                    let lower = name.lowercased()
                    if Self.ignored.contains(lower) || lower.hasSuffix(".app") { continue }
                    guard depth < 64 else { throw IndexError("More than 64 levels deep. Choose a subfolder.") }
                    let child = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC)
                    guard child >= 0 else { throw IndexError("Cannot open folder \(path). Check permissions.") }
                    try walk(child, prefix: path + "/", depth: depth + 1, checkStop: checkStop)
                } else if type == S_IFREG {
                    guard request.filter.isEmpty ||
                        name.range(of: request.filter, options: .caseInsensitive) != nil else { continue }
                    if request.kind == .outline && !["md", "markdown"].contains((name as NSString).pathExtension.lowercased()) {
                        continue
                    }
                    guard entries.count < 2_000 else {
                        throw IndexError("More than 2,000 matching files. Narrow the filename filter.")
                    }
                    try reserveText(path)
                    try collectFile(fd, name: name, path: path, info: info, checkStop: checkStop)
                }
            }
        }

        mutating func reserveText(_ text: String) throws {
            remainingText -= text.utf8.count
            guard remainingText >= 0 else {
                throw IndexError("Paths and headings exceed 1 MiB. Narrow the filename filter.")
            }
        }

        mutating func collectFile(_ parent: Int32, name: String, path: String, info: stat,
                                  checkStop: () throws -> Void) throws {
            let fd = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw IndexError("Cannot open \(path). Check read permissions.") }
            defer { close(fd) }
            var current = stat()
            guard fstat(fd, &current) == 0, current.st_mode & S_IFMT == S_IFREG,
                  current.st_dev == info.st_dev, current.st_ino == info.st_ino,
                  current.st_size == info.st_size else {
                throw IndexError("The file \(path) changed during scanning. Try again.")
            }
            var headings: [Heading] = []
            if request.kind == .outline {
                guard info.st_size <= 4 * 1024 * 1024 else {
                    throw IndexError("\(path) exceeds 4 MiB. Filter out large Markdown files.")
                }
                remainingBytes -= info.st_size
                guard remainingBytes >= 0 else {
                    throw IndexError("Markdown input exceeds 32 MiB. Narrow the filename filter.")
                }
                var data = Data()
                var buffer = [UInt8](repeating: 0, count: 64 * 1024)
                while true {
                    try checkStop()
                    let count = read(fd, &buffer, buffer.count)
                    guard count >= 0, data.count + count <= info.st_size else {
                        throw IndexError("Cannot read a stable copy of \(path). Try again.")
                    }
                    if count == 0 { break }
                    data.append(contentsOf: buffer.prefix(count))
                }
                guard data.count == info.st_size, let text = String(data: data, encoding: .utf8) else {
                    throw IndexError("Cannot read \(path) as UTF-8. Check the file and retry.")
                }
                headings = try outline(text, checkStop: checkStop)
            }
            entries.append(Entry(path: path, size: info.st_size, headings: headings))
        }

        mutating func outline(_ text: String, checkStop: () throws -> Void) throws -> [Heading] {
            var result: [Heading] = []
            var rest = text[...]
            if rest.first == "\u{FEFF}" { rest = rest.dropFirst() }
            var number = 0
            // indent is the content column of a fence opened on a list-marker line, otherwise 0.
            var fence: (mark: Character, length: Int, indent: Int)?
            while !rest.isEmpty {
                if number % 128 == 0 { try checkStop() }
                number += 1
                let end = rest.firstIndex(where: \.isNewline) ?? rest.endIndex
                var line = rest[..<end]
                rest = rest[end...].dropFirst()
                let spaces = line.prefix(while: { $0 == " " }).count
                // A less indented line ends the list item, and an unclosed fence with it.
                if let indent = fence?.indent, spaces < indent,
                   let next = line.dropFirst(spaces).first, next != "\t" { fence = nil }
                line = line.dropFirst(min(spaces, 3 + (fence?.indent ?? 0)))
                var indent = 0
                if fence == nil, let content = Self.listItemContent(line) {
                    // Deeper content is indented 4 or more, where no heading or fence is read anyway.
                    let column = spaces + line[..<content.startIndex].count
                    if column <= 3 { (line, indent) = (content, column) }
                }
                guard let first = line.first else { continue }
                if first == "`" || first == "~" {
                    let width = line.prefix(while: { $0 == first }).count
                    let tail = line.dropFirst(width)
                    if let active = fence {
                        if active.mark == first, width >= active.length, tail.allSatisfy({ $0 == " " || $0 == "\t" }) {
                            fence = nil
                        }
                    } else if width >= 3, first != "`" || !tail.contains("`") {
                        fence = (first, width, indent)
                    }
                    continue
                }
                guard fence == nil, indent == 0, first == "#" else { continue }
                let level = line.prefix(while: { $0 == "#" }).count
                let body = line.dropFirst(level)
                guard level <= 6, body.isEmpty || body.first == " " || body.first == "\t" else { continue }
                var title = body.trimmingCharacters(in: .whitespaces)
                if title.last == "#" {
                    let suffix = title.reversed().prefix(while: { $0 == "#" }).count
                    let before = title.dropLast(suffix)
                    if before.isEmpty || before.last == " " || before.last == "\t" {
                        title = before.trimmingCharacters(in: .whitespaces)
                    }
                }
                remainingHeadings -= 1
                guard remainingHeadings >= 0 else {
                    throw IndexError("More than 10,000 headings. Narrow the filename filter.")
                }
                try reserveText(title)
                result.append(Heading(line: number, level: level, text: title))
            }
            return result
        }

        // The text after a single "-", "*", "+", "1." or "1)" marker.
        static func listItemContent(_ line: Substring) -> Substring? {
            var rest = line.dropFirst()
            if let first = line.first, first.isASCII, first.isNumber {
                guard rest.first == "." || rest.first == ")" else { return nil }
                rest = rest.dropFirst()
            } else if line.first != "-", line.first != "*", line.first != "+" {
                return nil
            }
            guard rest.first == " " else { return nil }
            return rest.drop(while: { $0 == " " })
        }
    }
}
