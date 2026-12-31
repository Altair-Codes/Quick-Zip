import AppKit
import Foundation
import Observation

public enum QuickZipUpdatePhase: Equatable, Sendable {
    case idle
    case checking
    case upToDate(currentVersion: String)
    case available(QuickZipUpdateManifestDTO, QuickZipUpdateAssetDTO)
    case downloading(progress: Double)
    case verifying
    case installing
    case failed(String)

    public var isBusy: Bool {
        switch self {
        case .checking, .downloading, .verifying, .installing:
            return true
        case .idle, .upToDate, .available, .failed:
            return false
        }
    }

    public var hasAvailableUpdate: Bool {
        if case .available = self { return true }
        return false
    }
}

private final class QuickZipDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private let onProgress: @Sendable (Double) -> Void
    private let onFinished: @Sendable (Result<URL, Error>) -> Void

    init(
        onProgress: @escaping @Sendable (Double) -> Void,
        onFinished: @escaping @Sendable (Result<URL, Error>) -> Void
    ) {
        self.onProgress = onProgress
        self.onFinished = onFinished
    }

    private func completeOnce(session: URLSession, result: Result<URL, Error>) {
        lock.lock()
        let shouldFire = !finished
        finished = true
        lock.unlock()
        if shouldFire {
            session.finishTasksAndInvalidate()
            onFinished(result)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let ratio = min(1.0, max(0.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
        onProgress(ratio)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let tmpZip = FileManager.default.temporaryDirectory
            .appendingPathComponent("quickzip-update-download-\(UUID().uuidString).zip")
        do {
            if FileManager.default.fileExists(atPath: tmpZip.path) {
                try FileManager.default.removeItem(at: tmpZip)
            }
            try FileManager.default.moveItem(at: location, to: tmpZip)
            completeOnce(session: session, result: .success(tmpZip))
        } catch {
            completeOnce(session: session, result: .failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            completeOnce(session: session, result: .failure(error))
        }
    }
}

@MainActor
@Observable
final class QuickZipUpdateManager {
    static let shared = QuickZipUpdateManager()

    var phase: QuickZipUpdatePhase = .idle
    var lastCheckedAt: Date?
    var autoCheckOnLaunch: Bool {
        didSet {
            UserDefaults.standard.set(autoCheckOnLaunch, forKey: autoCheckKey)
        }
    }

    let currentVersion: String
    let currentBuild: Int
    let currentArch: String
    let manifestURL: URL

    @ObservationIgnored
    private let autoCheckKey = "quickzip.updater.autoCheckOnLaunch"
    @ObservationIgnored
    private var didRunStartupCheck = false

    init(manifestURL: URL = QuickZipUpdateConstants.defaultManifestURL) {
        self.manifestURL = manifestURL
        let info = Bundle.main.infoDictionary
        self.currentVersion = (info?["CFBundleShortVersionString"] as? String) ?? "1.1.1"
        let buildStr = (info?["CFBundleVersion"] as? String) ?? "4"
        self.currentBuild = Int(buildStr) ?? 4
        self.currentArch = QuickZipUpdateSecurityValidator.currentArchitecture()

        if UserDefaults.standard.object(forKey: autoCheckKey) == nil {
            self.autoCheckOnLaunch = true
        } else {
            self.autoCheckOnLaunch = UserDefaults.standard.bool(forKey: autoCheckKey)
        }
    }

    func triggerStartupCheckIfNeeded() {
        let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        guard autoCheckOnLaunch, !didRunStartupCheck, !P3VerificationDriver.isEnabled, !isRunningTests else {
            return
        }
        didRunStartupCheck = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            await checkForUpdates(silent: true)
        }
    }

    func checkForUpdates(silent: Bool = false) async {
        guard !phase.isBusy else { return }
        if !silent {
            phase = .checking
        }

        do {
            var request = URLRequest(
                url: manifestURL,
                cachePolicy: .reloadIgnoringLocalCacheData,
                timeoutInterval: 15
            )
            request.setValue("application/json", forHTTPHeaderField: "Accept")

            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw QuickZipUpdaterError.network("未收到有效的 HTTP 响应。")
            }
            guard (200...299).contains(http.statusCode) else {
                throw QuickZipUpdaterError.network("检查更新失败（HTTP \(http.statusCode)）。")
            }

            let manifest = try JSONDecoder().decode(QuickZipUpdateManifestDTO.self, from: data)
            lastCheckedAt = Date()

            guard manifest.schemaVersion <= QuickZipUpdateConstants.supportedSchemaVersion else {
                throw QuickZipUpdaterError.invalidManifest("更新清单版本过高，请前往 GitHub Releases 手动查看。")
            }
            guard manifest.bundleIdentifier == QuickZipConstants.hostBundleIdentifier else {
                throw QuickZipUpdaterError.security("更新清单 Bundle ID 不匹配（\(manifest.bundleIdentifier)），已拦截。")
            }
            guard QuickZipUpdateSecurityValidator.satisfiesMinimumMacOS(manifest.minimumMacOS) else {
                phase = .upToDate(currentVersion: currentVersion)
                return
            }
            guard let asset = manifest.selectAsset(forArchitecture: currentArch) else {
                throw QuickZipUpdaterError.unsupported("当前更新未提供 Universal 通用架构包。")
            }

            if QuickZipSemanticVersion.isNewer(
                candidateVersion: manifest.version,
                candidateBuild: manifest.build,
                thanCurrentVersion: currentVersion,
                currentBuild: currentBuild
            ) {
                phase = .available(manifest, asset)
            } else {
                if !silent {
                    phase = .upToDate(currentVersion: currentVersion)
                } else {
                    phase = .idle
                }
            }
        } catch {
            if silent {
                if case .checking = phase {
                    phase = .idle
                }
            } else {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    func downloadAndInstallUpdate() async {
        guard case let .available(manifest, asset) = phase else { return }

        if GlobalArchiveTaskCoordinator.shared.isEngineBusy {
            phase = .failed("当前仍有压缩或解压任务正在运行，请等待完成后再执行应用内更新。")
            return
        }

        let targetAppURL = Bundle.main.bundleURL.standardizedFileURL
        guard targetAppURL.pathExtension == "app" else {
            phase = .failed("当前运行目标不是 .app 包，无法执行原地热更新。")
            return
        }

        let parentDir = targetAppURL.deletingLastPathComponent()
        if targetAppURL.path.hasPrefix("/Volumes/") {
            phase = .failed("当前正从只读 DMG 磁盘映像运行，请先将 QuickZip.app 拖入「应用程序」后再使用应用内更新。")
            return
        }

        guard let zipURL = URL(string: asset.zipUrl),
              QuickZipUpdateSecurityValidator.validateDownloadURL(zipURL) else {
            phase = .failed("更新下载地址未通过 HTTPS / GitHub 白名单校验，已取消。")
            return
        }

        phase = .downloading(progress: 0.0)

        do {
            let downloadedZip = try await downloadFileWithProgress(from: zipURL)
            defer { try? FileManager.default.removeItem(at: downloadedZip) }

            phase = .verifying
            let checksumOK = try QuickZipUpdateSecurityValidator.verifyChecksum(
                fileURL: downloadedZip,
                expectedSHA256: asset.sha256
            )
            guard checksumOK else {
                throw QuickZipUpdaterError.security("更新包 SHA-256 校验失败，文件可能已损坏或被篡改。")
            }

            let stagingDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("quickzip-update-stage-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)

            let dittoStatus = try await runProcess("/usr/bin/ditto", arguments: [
                "-xk",
                downloadedZip.path,
                stagingDir.path,
            ])
            guard dittoStatus == 0 else {
                try? FileManager.default.removeItem(at: stagingDir)
                throw QuickZipUpdaterError.install("解压更新包失败（ditto exit \(dittoStatus)）。")
            }

            guard let stagedAppURL = findExtractedApp(in: stagingDir) else {
                try? FileManager.default.removeItem(at: stagingDir)
                throw QuickZipUpdaterError.install("更新包内未找到 QuickZip.app。")
            }

            try verifyExtractedApp(stagedAppURL, expectedManifest: manifest)

            if !FileManager.default.isWritableFile(atPath: parentDir.path) {
                NSWorkspace.shared.activateFileViewerSelecting([stagedAppURL])
                phase = .failed("没有写入 \(parentDir.path) 的权限；已在 Finder 中为你定位校验通过的新版 QuickZip.app，请手动拖入「应用程序」替换。")
                return
            }

            phase = .installing
            try launchSwapScriptAndTerminate(
                stagedAppURL: stagedAppURL,
                targetAppURL: targetAppURL,
                stagingDir: stagingDir
            )
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func openReleasesPage() {
        NSWorkspace.shared.open(QuickZipUpdateConstants.defaultReleasesURL)
    }

    private func downloadFileWithProgress(from url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 600

            let delegate = QuickZipDownloadDelegate(
                onProgress: { [weak self] progress in
                    Task { @MainActor in
                        self?.phase = .downloading(progress: progress)
                    }
                },
                onFinished: { result in
                    continuation.resume(with: result)
                }
            )
            let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            session.downloadTask(with: url).resume()
        }
    }

    private func findExtractedApp(in directory: URL) -> URL? {
        let direct = directory.appendingPathComponent("QuickZip.app", isDirectory: true)
        if FileManager.default.fileExists(atPath: direct.path) {
            return direct
        }
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        ) else {
            return nil
        }
        return children.first { $0.pathExtension == "app" }
    }

    private func verifyExtractedApp(_ appURL: URL, expectedManifest: QuickZipUpdateManifestDTO) throws {
        guard let bundle = Bundle(url: appURL),
              bundle.bundleIdentifier == QuickZipConstants.hostBundleIdentifier else {
            throw QuickZipUpdaterError.security("解压后的应用 Bundle ID 与 QuickZip 不一致。")
        }

        let extractedVersion = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        if extractedVersion != expectedManifest.version {
            throw QuickZipUpdaterError.security("解压包版本（\(extractedVersion)）与清单（\(expectedManifest.version)）不符。")
        }

        let appexURL = appURL.appendingPathComponent("Contents/PlugIns/QuickZipFinder.appex", isDirectory: true)
        guard FileManager.default.fileExists(atPath: appexURL.path) else {
            throw QuickZipUpdaterError.install("新版应用缺少内嵌 Finder 扩展 QuickZipFinder.appex。")
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = ["--verify", "--deep", "--strict", appURL.path]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw QuickZipUpdaterError.security("新版应用代码签名完整性校验失败（exit \(process.terminationStatus)）。")
        }
    }

    private func launchSwapScriptAndTerminate(
        stagedAppURL: URL,
        targetAppURL: URL,
        stagingDir: URL
    ) throws {
        let pid = ProcessInfo.processInfo.processIdentifier
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("quickzip-apply-update-\(UUID().uuidString).sh")

        // All paths are passed via positional parameters ($1..$5) without shell interpolation.
        let scriptBody = """
        #!/bin/sh
        set -eu
        OLD_PID="$1"
        STAGED_APP="$2"
        TARGET_APP="$3"
        STAGING_DIR="$4"
        SELF_SCRIPT="$5"
        BACKUP_APP="${TARGET_APP}.quickzip-backup-${OLD_PID}"

        i=0
        while kill -0 "$OLD_PID" 2>/dev/null && [ "$i" -lt 60 ]; do
          sleep 0.25
          i=$((i + 1))
        done

        /usr/bin/xattr -dr com.apple.quarantine "$STAGED_APP" >/dev/null 2>&1 || true

        rm -rf "$BACKUP_APP"
        if [ -e "$TARGET_APP" ]; then
          mv "$TARGET_APP" "$BACKUP_APP"
        fi

        if ! mv "$STAGED_APP" "$TARGET_APP"; then
          if [ -e "$BACKUP_APP" ] && [ ! -e "$TARGET_APP" ]; then
            mv "$BACKUP_APP" "$TARGET_APP"
          fi
          exit 1
        fi

        rm -rf "$BACKUP_APP" "$STAGING_DIR"
        LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Versions/Current/Frameworks/LaunchServices.framework/Versions/Current/Support/lsregister"
        if [ -x "$LSREGISTER" ]; then
          "$LSREGISTER" -f -R "$TARGET_APP" >/dev/null 2>&1 || true
        fi
        /usr/bin/open -n "$TARGET_APP" >/dev/null 2>&1 || true
        rm -f "$SELF_SCRIPT"
        """

        try scriptBody.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = [
            scriptURL.path,
            String(pid),
            stagedAppURL.path,
            targetAppURL.path,
            stagingDir.path,
            scriptURL.path,
        ]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        task.standardInput = FileHandle.nullDevice
        try task.run()

        NSApp.terminate(nil)
    }

    private func runProcess(_ path: String, arguments: [String]) async throws -> Int32 {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: path)
                    process.arguments = arguments
                    process.standardOutput = Pipe()
                    process.standardError = Pipe()
                    try process.run()
                    process.waitUntilExit()
                    continuation.resume(returning: process.terminationStatus)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

private enum QuickZipUpdaterError: LocalizedError {
    case network(String)
    case invalidManifest(String)
    case security(String)
    case unsupported(String)
    case install(String)

    var errorDescription: String? {
        switch self {
        case let .network(msg),
             let .invalidManifest(msg),
             let .security(msg),
             let .unsupported(msg),
             let .install(msg):
            return msg
        }
    }
}
