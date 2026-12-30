import Foundation

public struct SafeRelativePath: Sendable, Hashable {
    public let components: [String]
    public let isDirectory: Bool

    public var relativePath: String {
        components.joined(separator: "/")
    }

    public init(components: [String], isDirectory: Bool) {
        self.components = components
        self.isDirectory = isDirectory
    }
}

public enum SafePathValidator {
    public static let defaultMaxDepth: Int = 64
    public static let maxComponentUTF8Bytes: Int = 255

    /// Validates and normalizes an archive entry path into safe relative components.
    /// Rejects absolute paths, drive prefixes, NUL bytes, `.`/`..` traversal, overly long names, and excessive depth.
    public static func validate(
        rawPath: String,
        isDirectory: Bool,
        maxDepth: Int = defaultMaxDepth
    ) throws -> SafeRelativePath {
        if rawPath.utf8.contains(0) {
            throw ArchiveError.unsafeEntry("Path contains NUL byte")
        }

        // Normalize Windows separators if present in legacy archives, while strictly blocking traversal/drives.
        let normalizedSlashes = rawPath.replacingOccurrences(of: "\\", with: "/")

        if normalizedSlashes.hasPrefix("/") {
            throw ArchiveError.unsafeEntry("Absolute path is not allowed: \(rawPath)")
        }

        // Reject Windows drive prefix like "C:" or "C:/..."
        if normalizedSlashes.count >= 2 {
            let chars = Array(normalizedSlashes.prefix(2))
            if chars[1] == ":" && chars[0].isASCII && chars[0].isLetter {
                throw ArchiveError.unsafeEntry("Drive-prefixed path is not allowed: \(rawPath)")
            }
        }

        // Strip trailing slashes for directories; reject empty segments inside path (like "a//b")?
        // Some archives emit "dir/" or "./dir/file" — reject explicit "." or ".." components strictly.
        var trimmed = normalizedSlashes
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }

        if trimmed.isEmpty {
            if isDirectory {
                return SafeRelativePath(components: [], isDirectory: true)
            }
            throw ArchiveError.unsafeEntry("Empty file path")
        }

        let rawParts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        var components: [String] = []
        components.reserveCapacity(rawParts.count)

        for partSub in rawParts {
            let part = String(partSub)
            if part.isEmpty {
                // Consecutive slashes like "a//b" — ignore harmless duplicate slash if not leading
                continue
            }
            if part == "." || part == ".." {
                throw ArchiveError.unsafeEntry("Path traversal component '\(part)' in: \(rawPath)")
            }
            if part.utf8.count > maxComponentUTF8Bytes {
                throw ArchiveError.unsafeEntry("Path component exceeds 255 UTF-8 bytes: \(part)")
            }
            // Control characters (0x00..0x1F) in filenames are rejected
            if part.unicodeScalars.contains(where: { $0.value < 0x20 }) {
                throw ArchiveError.unsafeEntry("Control character in path: \(rawPath)")
            }
            components.append(part)
        }

        if components.isEmpty {
            if isDirectory {
                return SafeRelativePath(components: [], isDirectory: true)
            }
            throw ArchiveError.unsafeEntry("Path resolves to empty components: \(rawPath)")
        }

        if components.count > maxDepth {
            throw ArchiveError.budgetExceeded("Directory depth \(components.count) exceeds limit \(maxDepth): \(rawPath)")
        }

        return SafeRelativePath(components: components, isDirectory: isDirectory)
    }

    /// Canonical case-insensitive & Unicode-normalized key matching macOS APFS collision semantics (NFC/NFD + case folding).
    public static func canonicalCollisionKey(for components: [String]) -> String {
        components
            .map { $0.precomposedStringWithCanonicalMapping.lowercased() }
            .joined(separator: "/")
    }
}

/// Tracks normalized paths during an extraction session to prevent case/NFC-NFD duplicates and file-vs-directory collisions.
public final class ExtractionNamespaceTracker {
    private enum NodeKind {
        case file(originalPath: String)
        case directory(originalPath: String)
    }

    private var nodes: [String: NodeKind] = [:]

    public init() {}

    public func register(_ safePath: SafeRelativePath) throws {
        guard !safePath.components.isEmpty else { return }

        // Ensure every ancestor prefix is a directory and does not collide with an already registered file.
        if safePath.components.count > 1 {
            for depth in 1..<safePath.components.count {
                let prefix = Array(safePath.components.prefix(depth))
                let prefixKey = SafePathValidator.canonicalCollisionKey(for: prefix)
                let prefixDisplay = prefix.joined(separator: "/")
                if let existing = nodes[prefixKey] {
                    switch existing {
                    case .file(let orig):
                        throw ArchiveError.pathCollision("Directory '\(prefixDisplay)' collides with file '\(orig)'")
                    case .directory(let orig):
                        // If spelling differs only by case or NFC/NFD, flag collision
                        if orig != prefixDisplay {
                            throw ArchiveError.pathCollision("Directory '\(prefixDisplay)' collides with '\(orig)' (case or Unicode normalization conflict)")
                        }
                    }
                } else {
                    nodes[prefixKey] = .directory(originalPath: prefixDisplay)
                }
            }
        }

        let key = SafePathValidator.canonicalCollisionKey(for: safePath.components)
        let display = safePath.relativePath

        if let existing = nodes[key] {
            switch (existing, safePath.isDirectory) {
            case (.file(let orig), false):
                throw ArchiveError.pathCollision("File '\(display)' collides with '\(orig)'")
            case (.file(let orig), true):
                throw ArchiveError.pathCollision("Directory '\(display)' collides with file '\(orig)'")
            case (.directory(let orig), false):
                throw ArchiveError.pathCollision("File '\(display)' collides with directory '\(orig)'")
            case (.directory(let orig), true):
                if orig != display {
                    throw ArchiveError.pathCollision("Directory '\(display)' collides with '\(orig)' (case or Unicode normalization conflict)")
                }
                // Identical explicit directory entry repeated -> idempotent
            }
        } else {
            nodes[key] = safePath.isDirectory
                ? .directory(originalPath: display)
                : .file(originalPath: display)
        }
    }
}
