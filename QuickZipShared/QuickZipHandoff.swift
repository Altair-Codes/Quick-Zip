import Darwin
import Foundation

public enum QuickZipActionKind: String, Codable, Equatable, Sendable {
    case compressHere
    case compressToFolder
    case compressCustom
    case extractHere
    case extractToSubfolder
    case extractToFolder
    case browseArchive
    case openSettings
}

public struct QuickZipHandoffCommand: Codable, Equatable, Sendable {
    public let requestId: String
    public let issuedAtEpochMs: UInt64
    public let maxAgeMs: UInt64
    public let action: QuickZipActionKind
    public let targetPaths: [String]
    public let containerPath: String?
    public let source: String

    public init(
        requestId: String = UUID().uuidString,
        issuedAtEpochMs: UInt64 = UInt64(Date().timeIntervalSince1970 * 1000),
        maxAgeMs: UInt64 = QuickZipConstants.requestMaxAgeMs,
        action: QuickZipActionKind,
        targetPaths: [String] = [],
        containerPath: String? = nil,
        source: String = "finderSync"
    ) {
        self.requestId = requestId
        self.issuedAtEpochMs = issuedAtEpochMs
        self.maxAgeMs = maxAgeMs
        self.action = action
        self.targetPaths = targetPaths
        self.containerPath = containerPath
        self.source = source
    }
}

public final class QuickZipHandoffQueue {
    private let store: QuickZipSharedStore

    public init(store: QuickZipSharedStore) {
        self.store = store
    }

    public func enqueue(_ command: QuickZipHandoffCommand) throws {
        let reqDir = try store.requestsDirectoryURL()
        let finalURL = reqDir.appendingPathComponent("\(command.requestId).json")
        let tmpURL = reqDir.appendingPathComponent(".\(command.requestId).tmp-\(UUID().uuidString)")
        let data = try JSONEncoder().encode(command)
        try data.write(to: tmpURL)
        if Darwin.rename(tmpURL.path, finalURL.path) != 0 {
            let code = errno
            try? FileManager.default.removeItem(at: tmpURL)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
    }

    public func isRequestPending(requestId: String) -> Bool {
        guard let reqDir = try? store.requestsDirectoryURL() else { return false }
        return FileManager.default.fileExists(atPath: reqDir.appendingPathComponent("\(requestId).json").path)
    }

    public func claim(requestId: String, now: Date = Date()) -> QuickZipHandoffCommand? {
        guard UUID(uuidString: requestId) != nil,
              let reqDir = try? store.requestsDirectoryURL(),
              let claimedDir = try? store.claimedDirectoryURL() else {
            return nil
        }

        let src = reqDir.appendingPathComponent("\(requestId).json")
        let dst = claimedDir.appendingPathComponent("\(requestId).json")
        guard Darwin.rename(src.path, dst.path) == 0 else {
            return nil
        }
        defer { try? FileManager.default.removeItem(at: dst) }

        guard let data = try? Data(contentsOf: dst),
              let cmd = try? JSONDecoder().decode(QuickZipHandoffCommand.self, from: data) else {
            return nil
        }

        let nowMs = UInt64(now.timeIntervalSince1970 * 1000)
        if nowMs < cmd.issuedAtEpochMs || (nowMs - cmd.issuedAtEpochMs) > cmd.maxAgeMs {
            return nil
        }
        return cmd
    }

    public func pendingRequestIDs() -> [String] {
        guard let reqDir = try? store.requestsDirectoryURL(),
              let files = try? FileManager.default.contentsOfDirectory(at: reqDir, includingPropertiesForKeys: nil) else {
            return []
        }
        return files
            .filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasPrefix(".") }
            .map { $0.deletingPathExtension().lastPathComponent }
            .filter { UUID(uuidString: $0) != nil }
            .sorted()
    }

    public func sweepExpiredRequests(now: Date = Date()) {
        let nowMs = UInt64(now.timeIntervalSince1970 * 1000)
        if let claimedDir = try? store.claimedDirectoryURL(),
           let files = try? FileManager.default.contentsOfDirectory(at: claimedDir, includingPropertiesForKeys: nil) {
            for f in files { try? FileManager.default.removeItem(at: f) }
        }
        guard let reqDir = try? store.requestsDirectoryURL(),
              let files = try? FileManager.default.contentsOfDirectory(at: reqDir, includingPropertiesForKeys: nil) else {
            return
        }
        for f in files {
            if f.lastPathComponent.hasPrefix(".") {
                try? FileManager.default.removeItem(at: f)
                continue
            }
            guard let data = try? Data(contentsOf: f),
                  let cmd = try? JSONDecoder().decode(QuickZipHandoffCommand.self, from: data) else {
                try? FileManager.default.removeItem(at: f)
                continue
            }
            if nowMs < cmd.issuedAtEpochMs || (nowMs - cmd.issuedAtEpochMs) > cmd.maxAgeMs {
                try? FileManager.default.removeItem(at: f)
            }
        }
    }

    /// Parses a direct `quickzip://action?...` cross-app URL (such as from QuickExtensions).
    public static func parseActionURL(_ url: URL) -> QuickZipHandoffCommand? {
        guard url.scheme?.lowercased() == QuickZipConstants.urlScheme,
              url.host?.lowercased() == QuickZipConstants.actionHost,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems else {
            return nil
        }

        var params: [String: String] = [:]
        for item in items {
            if let val = item.value {
                params[item.name] = val
            }
        }

        guard let kindRaw = params["kind"],
              let kind = QuickZipActionKind(rawValue: kindRaw) else {
            return nil
        }

        var targetPaths: [String] = []
        if let encodedTargets = params["targets"],
           let jsonData = decodeBase64URL(encodedTargets),
           let decoded = try? JSONDecoder().decode([String].self, from: jsonData) {
            targetPaths = decoded
        } else if let singlePath = params["path"], !singlePath.isEmpty {
            targetPaths = [singlePath]
        }

        var containerPath: String? = nil
        if let encodedContainer = params["container"],
           let data = decodeBase64URL(encodedContainer),
           let str = String(data: data, encoding: .utf8), !str.isEmpty {
            containerPath = str
        }

        let source = params["source"] ?? "externalURL"
        return QuickZipHandoffCommand(
            action: kind,
            targetPaths: targetPaths,
            containerPath: containerPath,
            source: source
        )
    }

    public static func decodeBase64URL(_ input: String) -> Data? {
        var base64 = input
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = base64.count % 4
        if rem > 0 {
            base64 += String(repeating: "=", count: 4 - rem)
        }
        return Data(base64Encoded: base64)
    }
}

public final class QuickZipRequestsWatcher {
    private var source: DispatchSourceFileSystemObject?
    private let queue = DispatchQueue(label: "com.altair.quickzip.requests-watcher", qos: .userInitiated)

    public init() {}

    deinit {
        stop()
    }

    public func start(directoryURL: URL, onWrite: @escaping @Sendable () -> Void) {
        stop()
        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let fd = Darwin.open(directoryURL.path, O_EVTONLY)
        guard fd >= 0 else { return }

        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename],
            queue: queue
        )
        src.setEventHandler {
            onWrite()
        }
        src.setCancelHandler {
            Darwin.close(fd)
        }
        src.resume()
        self.source = src
    }

    public func stop() {
        source?.cancel()
        source = nil
    }
}
