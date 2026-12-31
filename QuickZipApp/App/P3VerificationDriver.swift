import AppKit
import ArchiveCore
import CryptoKit
import Darwin
import Foundation
import QuartzCore

/// Zero-overhead-by-default verification harness activated ONLY when launched with `--p3-driver <mode>`.
/// Exercises the real signed Release `Quick-zip.app` process (SwiftUI UI + App Sandbox + GlobalArchiveTaskCoordinator).
@MainActor
final class P3VerificationDriver {
    static let shared = P3VerificationDriver()

    private var started = false
    private weak var primaryModel: ArchiveWindowModel?

    private init() {}

    static var isEnabled: Bool {
        CommandLine.arguments.contains("--p3-driver")
    }

    func attachIfEnabled(model: ArchiveWindowModel) {
        guard Self.isEnabled else { return }
        primaryModel = model
        guard !started else { return }
        started = true

        let args = CommandLine.arguments
        guard let idx = args.firstIndex(of: "--p3-driver"), idx + 1 < args.count else { return }
        let mode = args[idx + 1]

        Task { @MainActor in
            // Allow initial window layout to settle
            try? await Task.sleep(for: .milliseconds(800))
            await run(mode: mode, args: args)
        }
    }

    // MARK: - Helpers

    private func argValue(_ args: [String], _ flag: String) -> String? {
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    private func currentFootprintBytes() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        return kr == KERN_SUCCESS ? UInt64(info.phys_footprint) : 0
    }

    private func currentCPUSeconds() -> Double {
        var ru = rusage()
        getrusage(RUSAGE_SELF, &ru)
        return Double(ru.ru_utime.tv_sec) + Double(ru.ru_utime.tv_usec) / 1e6
             + Double(ru.ru_stime.tv_sec) + Double(ru.ru_stime.tv_usec) / 1e6
    }

    private func openFDCount() -> Int {
        (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? 0
    }

    private func makeSandboxWorkDir(name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func resolveSandboxExchangeURL(_ pathOrName: String) -> URL {
        if pathOrName.hasPrefix("/") {
            return URL(fileURLWithPath: pathOrName)
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(pathOrName)
        try? FileManager.default.createDirectory(at: dir.deletingLastPathComponent(), withIntermediateDirectories: true)
        return dir
    }

    private func writeJSON(_ dict: Any, to path: String?) {
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys]) else { return }
        if let path {
            let target = resolveSandboxExchangeURL(path)
            try? data.write(to: target)
        }
        if let str = String(data: data, encoding: .utf8) {
            print("P3_RESULT_BEGIN\n\(str)\nP3_RESULT_END")
            fflush(stdout)
        }
    }

    private func waitForCoordinatorIdle(windowID: UUID) async -> TaskCapsuleState? {
        let coord = GlobalArchiveTaskCoordinator.shared
        while coord.isEngineBusy {
            try? await Task.sleep(for: .milliseconds(25))
        }
        return coord.capsuleState(for: windowID)
    }

    private func waitForArchiveLoaded(_ model: ArchiveWindowModel) async {
        while model.isLoadingArchive {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    // Matches P0 benchmark deterministic pattern generator for apples-to-apples CPU s/GiB comparison
    private nonisolated static func makeStructuredChunk(seed: UInt8, size: Int) -> Data {
        var out = Data()
        out.reserveCapacity(size + 256)
        var idx = 0
        while out.count < size {
            let line = "2026-12-30T16:30:\(String(format: "%02d", idx % 60)).\(String(format: "%03d", (idx * 137) % 1000))Z [INFO] worker=\(idx % 8) seed=\(seed) path=\"/api/v1/archives/item_\(idx % 256)\" bytes=\((idx * 4096) % 65536) status=200\n"
            out.append(contentsOf: line.utf8)
            idx += 1
        }
        return out.prefix(size)
    }

    private nonisolated static func makeEntropyChunk(seed: UInt64, size: Int) -> Data {
        var out = Data(count: size)
        out.withUnsafeMutableBytes { raw in
            guard let ptr = raw.bindMemory(to: UInt64.self).baseAddress else { return }
            let count = size / 8
            var x = seed ^ 0x9E37_79B9_7F4A_7C15
            for i in 0..<count {
                x ^= x << 13
                x ^= x >> 7
                x ^= x << 17
                ptr[i] = x
            }
        }
        return out
    }

    private nonisolated static func writeLargeFile(to url: URL, totalBytes: Int64, realisticMix: Bool) throws {
        let chunkSize = 4 * 1024 * 1024
        let t0 = makeStructuredChunk(seed: 0, size: chunkSize)
        let t1 = makeStructuredChunk(seed: 1, size: chunkSize)
        let t2 = makeStructuredChunk(seed: 2, size: chunkSize)
        let b3 = realisticMix ? makeEntropyChunk(seed: 0xABCD_1234, size: chunkSize) : makeStructuredChunk(seed: 3, size: chunkSize)
        let blocks = [t0, t1, t2, b3]

        FileManager.default.createFile(atPath: url.path, contents: nil)
        let fh = try FileHandle(forWritingTo: url)
        defer { try? fh.close() }
        var written: Int64 = 0
        var idx = 0
        while written < totalBytes {
            let blk = blocks[idx % blocks.count]
            let take = Int(min(Int64(blk.count), totalBytes - written))
            if take == blk.count {
                try fh.write(contentsOf: blk)
            } else {
                try fh.write(contentsOf: blk.prefix(take))
            }
            written += Int64(take)
            idx += 1
        }
    }

    // MARK: - Modes

    private func run(mode: String, args: [String]) async {
        let resultPath = argValue(args, "--result")
        switch mode {
        case "idle-lifecycle":
            await runIdleLifecycle(resultPath: resultPath)
        case "perf-suite":
            let run7z4G = !args.contains("--skip-7z-4g")
            await runPerfSuite(resultPath: resultPath, include7z4G: run7z4G)
        case "ui-hitch":
            let durationSec = Double(argValue(args, "--duration") ?? "12") ?? 12.0
            await runUIHitchWorkload(durationSec: durationSec, resultPath: resultPath)
        case "screenshots":
            if let outDir = argValue(args, "--out-dir") {
                let darkOnly = args.contains("--dark-only")
                await runScreenshotStaging(outDir: outDir, darkOnly: darkOnly)
            }
        case "leak-30":
            let rounds = Int(argValue(args, "--rounds") ?? "30") ?? 30
            let batches = Int(argValue(args, "--batches") ?? "2") ?? 2
            let settleSec = Int(argValue(args, "--settle-sec") ?? "30") ?? 30
            let syncDir = argValue(args, "--sync-dir")
            await runLeak30(rounds: rounds, batches: batches, settleSec: settleSec, syncDir: syncDir, resultPath: resultPath)
        default:
            fputs("Unknown --p3-driver mode: \(mode)\n", stderr)
            NSApp.terminate(nil)
        }
    }

    // 1. Open archive -> close -> miniaturize/restore -> idle memory & CPU
    private func runIdleLifecycle(resultPath: String?) async {
        guard let model = primaryModel else { NSApp.terminate(nil); return }
        do {
            let work = try makeSandboxWorkDir(name: "QuickZipP3Idle")
            defer { try? FileManager.default.removeItem(at: work) }

            let src = work.appendingPathComponent("sample", isDirectory: true)
            try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
            for i in 0..<200 {
                try Data("file-\(i)-payload\n".utf8).write(to: src.appendingPathComponent("item_\(i).txt"))
            }
            let z = try ArchiveEngine().create(CreateRequest(
                inputURLs: [src],
                destinationDirectory: work,
                baseName: "IdleCheck",
                format: .zip
            )).outputURL

            model.openArchive(at: z)
            await waitForArchiveLoaded(model)
            let fpWithArchiveOpen = Double(currentFootprintBytes()) / (1024 * 1024)

            // Close archive session & miniaturize/restore window
            model.closeArchiveSession()
            if let win = NSApp.windows.first(where: { $0.isVisible }) {
                win.miniaturize(nil)
                try? await Task.sleep(for: .seconds(1))
                win.deminiaturize(nil)
            }

            try? await Task.sleep(for: .seconds(15))
            let cpu0 = currentCPUSeconds()
            let t0 = Date()
            var maxFP: UInt64 = 0
            for _ in 0..<15 {
                let fp = currentFootprintBytes()
                if fp > maxFP { maxFP = fp }
                try? await Task.sleep(for: .seconds(1))
            }
            let dt = Date().timeIntervalSince(t0)
            let avgCPUPct = ((currentCPUSeconds() - cpu0) / max(0.1, dt)) * 100.0

            writeJSON([
                "fpWithArchiveOpenMiB": (fpWithArchiveOpen * 100).rounded() / 100,
                "postCloseRestoredIdleMaxFPMiB": (Double(maxFP) / (1024 * 1024) * 100).rounded() / 100,
                "postCloseRestoredAvgCPUPct": (avgCPUPct * 1000).rounded() / 1000,
                "openFDs": openFDCount(),
            ], to: resultPath)
        } catch {
            writeJSON(["error": "\(error)"], to: resultPath)
        }
        NSApp.terminate(nil)
    }

    // 2. Full in-app 4 GiB ZIP64 + 10,000-entry ZIP + 4 GiB 7z through GlobalArchiveTaskCoordinator + live UI capsule
    private func runPerfSuite(resultPath: String?, include7z4G: Bool) async {
        guard let model = primaryModel else { NSApp.terminate(nil); return }
        let coord = GlobalArchiveTaskCoordinator.shared

        final class PeakSampler: @unchecked Sendable {
            private let lock = NSLock()
            private var running = true
            private var peak: UInt64 = 0
            func start() {
                DispatchQueue.global(qos: .utility).async { [self] in
                    while true {
                        var info = task_vm_info_data_t()
                        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
                        let kr = withUnsafeMutablePointer(to: &info) { ptr in
                            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
                            }
                        }
                        let cur = kr == KERN_SUCCESS ? UInt64(info.phys_footprint) : 0
                        lock.lock()
                        let active = running
                        if cur > peak { peak = cur }
                        lock.unlock()
                        if !active { break }
                        usleep(25_000)
                    }
                }
            }
            func stop() -> UInt64 {
                lock.lock()
                running = false
                let p = peak
                lock.unlock()
                return p
            }
        }

        func measureTask(_ launch: () -> Void) async -> (wall: Double, cpu: Double, peakFPMiB: Double, outputURL: URL?, phase: String) {
            let sampler = PeakSampler()
            sampler.start()
            let t0 = DispatchTime.now().uptimeNanoseconds
            let c0 = currentCPUSeconds()
            launch()
            let state = await waitForCoordinatorIdle(windowID: model.windowID)
            let c1 = currentCPUSeconds()
            let t1 = DispatchTime.now().uptimeNanoseconds
            let peak = sampler.stop()
            let wall = Double(t1 - t0) / 1e9
            let cpu = max(0, c1 - c0)
            let peakMiB = (Double(peak) / (1024 * 1024) * 100).rounded() / 100
            coord.dismissCompletedCapsule(for: model.windowID)
            return (wall, cpu, peakMiB, state?.outputURL, state?.phase.rawValue ?? "nil")
        }

        func median(_ xs: [Double]) -> Double {
            let s = xs.sorted()
            guard !s.isEmpty else { return 0 }
            let m = s.count / 2
            return s.count % 2 == 1 ? s[m] : (s[m - 1] + s[m]) / 2.0
        }

        func summarize(_ runs: [(wall: Double, cpu: Double, peakFPMiB: Double, outputURL: URL?, phase: String)], bytes: Int64) -> [String: Any] {
            let gib = Double(bytes) / Double(1 << 30)
            let medWall = median(runs.map(\.wall))
            let medCPU = median(runs.map(\.cpu))
            let maxFP = runs.map(\.peakFPMiB).max() ?? 0
            return [
                "runs": runs.count,
                "medianWallSec": (medWall * 100).rounded() / 100,
                "medianCPUSec": (medCPU * 100).rounded() / 100,
                "medianCPUSecPerGiB": ((medCPU / gib) * 100).rounded() / 100,
                "medianThroughputMiBSec": (((Double(bytes) / (1024 * 1024)) / max(0.001, medWall)) * 100).rounded() / 100,
                "maxPeakFootprintMiB": maxFP,
                "allPhases": runs.map(\.phase),
            ]
        }

        var workDir: URL?
        do {
            let work = try makeSandboxWorkDir(name: "QuickZipP3Perf")
            workDir = work
            var outDict: [String: Any] = [:]

            // --- A. 4 GiB+1 MiB ZIP64 Standard (Warmup + 3 runs) ---
            let fourGiBPlus: Int64 = (4 * (1 << 30)) + (1 << 20)
            let bigFile = work.appendingPathComponent("payload_4gib.dat")
            try await Task.detached(priority: .userInitiated) {
                try Self.writeLargeFile(to: bigFile, totalBytes: fourGiBPlus, realisticMix: true)
            }.value

            // Warmup create + extract
            let warmZip = await measureTask {
                _ = coord.startCreate(ownerWindowID: model.windowID, inputURLs: [bigFile], destinationDirectory: work, baseName: "Zip4G", format: .zip, level: .standard, ignoreMacOSMetadata: true)
            }
            if let zURL = warmZip.outputURL {
                let warmEx = await measureTask {
                    _ = coord.startExtract(ownerWindowID: model.windowID, archiveURL: zURL, destinationDirectory: work, selectedEntryIDs: nil, encoding: .auto)
                }
                if let exURL = warmEx.outputURL { try? FileManager.default.removeItem(at: exURL) }
                try? FileManager.default.removeItem(at: zURL)
            }

            var zip4CreateRuns: [(wall: Double, cpu: Double, peakFPMiB: Double, outputURL: URL?, phase: String)] = []
            var zip4ExtractRuns: [(wall: Double, cpu: Double, peakFPMiB: Double, outputURL: URL?, phase: String)] = []
            for _ in 0..<3 {
                let cr = await measureTask {
                    _ = coord.startCreate(ownerWindowID: model.windowID, inputURLs: [bigFile], destinationDirectory: work, baseName: "Zip4G", format: .zip, level: .standard, ignoreMacOSMetadata: true)
                }
                zip4CreateRuns.append(cr)
                if let zURL = cr.outputURL {
                    let xr = await measureTask {
                        _ = coord.startExtract(ownerWindowID: model.windowID, archiveURL: zURL, destinationDirectory: work, selectedEntryIDs: nil, encoding: .auto)
                    }
                    zip4ExtractRuns.append(xr)
                    if let exURL = xr.outputURL { try? FileManager.default.removeItem(at: exURL) }
                    try? FileManager.default.removeItem(at: zURL)
                }
            }
            try? FileManager.default.removeItem(at: bigFile)
            outDict["app_zip_4GiB"] = [
                "inputBytes": fourGiBPlus,
                "create": summarize(zip4CreateRuns, bytes: fourGiBPlus),
                "extract": summarize(zip4ExtractRuns, bytes: fourGiBPlus),
            ]

            // --- B. 10,000-entry Mixed Directory ZIP Standard (Warmup + 3 runs) ---
            let dir10k = work.appendingPathComponent("mixed_10k", isDirectory: true)
            let bytes10k: Int64 = try await Task.detached(priority: .userInitiated) {
                try FileManager.default.createDirectory(at: dir10k, withIntermediateDirectories: true)
                let txt = Self.makeStructuredChunk(seed: 9, size: 8192)
                let bin = Self.makeEntropyChunk(seed: 0x55AA, size: 12288)
                var total: Int64 = 0
                for i in 0..<10000 {
                    let bucket = dir10k.appendingPathComponent("g_\(String(format: "%02d", i / 200))/s_\((i / 40) % 5)", isDirectory: true)
                    if i % 40 == 0 {
                        try FileManager.default.createDirectory(at: bucket, withIntermediateDirectories: true)
                    }
                    if i % 50 == 0 {
                        try Data().write(to: bucket.appendingPathComponent("空文件_\(i).txt"))
                    } else if i % 3 == 0 {
                        try bin.write(to: bucket.appendingPathComponent("media_\(i).bin"))
                        total += Int64(bin.count)
                    } else {
                        try txt.write(to: bucket.appendingPathComponent("文档_\(i).log"))
                        total += Int64(txt.count)
                    }
                }
                return total
            }.value

            // Warmup
            let warm10k = await measureTask {
                _ = coord.startCreate(ownerWindowID: model.windowID, inputURLs: [dir10k], destinationDirectory: work, baseName: "Zip10k", format: .zip, level: .standard, ignoreMacOSMetadata: true)
            }
            if let zURL = warm10k.outputURL {
                let wx = await measureTask {
                    _ = coord.startExtract(ownerWindowID: model.windowID, archiveURL: zURL, destinationDirectory: work, selectedEntryIDs: nil, encoding: .auto)
                }
                if let exURL = wx.outputURL { try? FileManager.default.removeItem(at: exURL) }
                try? FileManager.default.removeItem(at: zURL)
            }

            var c10kRuns: [(wall: Double, cpu: Double, peakFPMiB: Double, outputURL: URL?, phase: String)] = []
            var x10kRuns: [(wall: Double, cpu: Double, peakFPMiB: Double, outputURL: URL?, phase: String)] = []
            for _ in 0..<3 {
                let cr = await measureTask {
                    _ = coord.startCreate(ownerWindowID: model.windowID, inputURLs: [dir10k], destinationDirectory: work, baseName: "Zip10k", format: .zip, level: .standard, ignoreMacOSMetadata: true)
                }
                c10kRuns.append(cr)
                if let zURL = cr.outputURL {
                    let xr = await measureTask {
                        _ = coord.startExtract(ownerWindowID: model.windowID, archiveURL: zURL, destinationDirectory: work, selectedEntryIDs: nil, encoding: .auto)
                    }
                    x10kRuns.append(xr)
                    if let exURL = xr.outputURL { try? FileManager.default.removeItem(at: exURL) }
                    try? FileManager.default.removeItem(at: zURL)
                }
            }
            try? FileManager.default.removeItem(at: dir10k)
            outDict["app_zip_10k_mixed"] = [
                "inputBytes": bytes10k,
                "create": summarize(c10kRuns, bytes: bytes10k),
                "extract": summarize(x10kRuns, bytes: bytes10k),
            ]

            // --- C. 4 GiB Single File 7z Standard Single-Thread (Create + Warmup + 3 Extract runs) ---
            if include7z4G {
                let fourGiBExact: Int64 = 4 * (1 << 30)
                let big7zIn = work.appendingPathComponent("payload_4gib_7z.log")
                try await Task.detached(priority: .userInitiated) {
                    try Self.writeLargeFile(to: big7zIn, totalBytes: fourGiBExact, realisticMix: false)
                }.value

                let cr7 = await measureTask {
                    _ = coord.startCreate(ownerWindowID: model.windowID, inputURLs: [big7zIn], destinationDirectory: work, baseName: "Seven4G", format: .sevenZip, level: .standard, ignoreMacOSMetadata: true)
                }
                try? FileManager.default.removeItem(at: big7zIn)

                var x7Runs: [(wall: Double, cpu: Double, peakFPMiB: Double, outputURL: URL?, phase: String)] = []
                if let z7URL = cr7.outputURL {
                    // Warmup extract
                    let wx7 = await measureTask {
                        _ = coord.startExtract(ownerWindowID: model.windowID, archiveURL: z7URL, destinationDirectory: work, selectedEntryIDs: nil, encoding: .auto)
                    }
                    if let exURL = wx7.outputURL { try? FileManager.default.removeItem(at: exURL) }

                    for _ in 0..<3 {
                        let xr = await measureTask {
                            _ = coord.startExtract(ownerWindowID: model.windowID, archiveURL: z7URL, destinationDirectory: work, selectedEntryIDs: nil, encoding: .auto)
                        }
                        x7Runs.append(xr)
                        if let exURL = xr.outputURL { try? FileManager.default.removeItem(at: exURL) }
                    }
                    try? FileManager.default.removeItem(at: z7URL)
                }

                outDict["app_7z_4GiB"] = [
                    "inputBytes": fourGiBExact,
                    "create": summarize([cr7], bytes: fourGiBExact),
                    "extract": summarize(x7Runs, bytes: fourGiBExact),
                ]
            }

            writeJSON(outDict, to: resultPath)
        } catch {
            writeJSON(["error": "\(error)"], to: resultPath)
        }
        if let workDir {
            try? FileManager.default.removeItem(at: workDir)
        }
        NSApp.terminate(nil)
    }

    // 3. Interactive workload for xctrace Animation Hitches: 10s scroll + 2 search switches + open/close sheet under active ZIP/7z load
    private func runUIHitchWorkload(durationSec: Double, resultPath: String?) async {
        guard let model = primaryModel else { NSApp.terminate(nil); return }
        let coord = GlobalArchiveTaskCoordinator.shared

        do {
            let work = try makeSandboxWorkDir(name: "QuickZipP3Hitch")
            defer { try? FileManager.default.removeItem(at: work) }

            // Create a 3,000-entry archive for rich table scrolling + a 384 MiB payload so active ZIP task runs throughout the 10s trace
            let tree = work.appendingPathComponent("Assets", isDirectory: true)
            let bigPayload = work.appendingPathComponent("stream_load.bin")
            try await Task.detached(priority: .userInitiated) {
                try FileManager.default.createDirectory(at: tree, withIntermediateDirectories: true)
                for i in 0..<2000 {
                    try Data("row-\(i)".utf8).write(to: tree.appendingPathComponent("Asset_\(String(format: "%04d", i)).txt"))
                }
                try Self.writeLargeFile(to: bigPayload, totalBytes: 512 * 1024 * 1024, realisticMix: true)
            }.value

            let browseZip = try ArchiveEngine().create(CreateRequest(
                inputURLs: [tree],
                destinationDirectory: work,
                baseName: "BrowseList",
                format: .zip,
                level: .fast
            )).outputURL

            model.openArchive(at: browseZip)
            await waitForArchiveLoaded(model)
            // Navigate into Assets folder so table has 2,000 scrollable rows
            model.selectedFolderPath = "Assets"
            NSApp.activate(ignoringOtherApps: true)
            let win = NSApp.windows.first(where: { $0.isVisible })
            win?.makeKeyAndOrderFront(nil)
            try? await Task.sleep(for: .milliseconds(500))

            // Start active background compression (high level -> runs > 12s showing animated Liquid Glass capsule)
            _ = coord.startCreate(
                ownerWindowID: model.windowID,
                inputURLs: [bigPayload],
                destinationDirectory: work,
                baseName: "LoadTask",
                format: .zip,
                level: .high,
                ignoreMacOSMetadata: true
            )

            // Wait until task enters running phase before measuring UI cadence
            try? await Task.sleep(for: .milliseconds(400))

            // Find NSScrollView of the SwiftUI Table
            func findTableScrollView(in view: NSView) -> NSScrollView? {
                if let sv = view as? NSScrollView, sv.documentView is NSTableView {
                    return sv
                }
                for sub in view.subviews {
                    if let found = findTableScrollView(in: sub) { return found }
                }
                return nil
            }

            let tableScroll = win?.contentView.flatMap { findTableScrollView(in: $0) }
            let refreshHz = Double(win?.screen?.maximumFramesPerSecond ?? 60)

            // Drive scroll directly inside 60 Hz CADisplayLink VSync callback (matching spec 60 Hz baseline)
            // and detect real missed deadlines by comparing `link.timestamp` against `prevTargetTimestamp`.
            final class FrameCadenceMonitor: NSObject {
                var prevTimestamp: CFTimeInterval = 0
                var prevTargetTimestamp: CFTimeInterval = 0
                var frameCount: Int = 0
                var hitchCount: Int = 0
                var totalHitchMs: Double = 0
                var maxFrameMs: Double = 0
                var maxScrollWorkMs: Double = 0
                var scrollSteps: Int = 0
                var scrollEnabled: Bool = true
                weak var tableScroll: NSScrollView?

                init(tableScroll: NSScrollView?) {
                    self.tableScroll = tableScroll
                }

                @objc func onFrame(_ link: CADisplayLink) {
                    let now = link.timestamp
                    if prevTimestamp > 0 {
                        let dtMs = (now - prevTimestamp) * 1000.0
                        if dtMs > maxFrameMs { maxFrameMs = dtMs }
                        // Real hitch = frame arrived meaningfully past the VSync deadline scheduled by CoreAnimation
                        let missedSec = now - prevTargetTimestamp
                        if missedSec > 0.008 { // > half a 60 Hz frame past scheduled targetTimestamp
                            hitchCount += 1
                            totalHitchMs += missedSec * 1000.0
                        }
                        frameCount += 1
                    }
                    prevTimestamp = now
                    prevTargetTimestamp = link.targetTimestamp

                    if scrollEnabled, let sv = tableScroll, let doc = sv.documentView {
                        let w0 = CACurrentMediaTime()
                        let maxY = max(0, doc.bounds.height - sv.contentView.bounds.height)
                        let progress = fmod(Double(scrollSteps) * 0.008, 1.0)
                        sv.contentView.scroll(to: NSPoint(x: 0, y: maxY * progress))
                        sv.reflectScrolledClipView(sv.contentView)
                        let workMs = (CACurrentMediaTime() - w0) * 1000.0
                        if workMs > maxScrollWorkMs { maxScrollWorkMs = workMs }
                        scrollSteps += 1
                    }
                }
            }

            let cadenceMonitor = FrameCadenceMonitor(tableScroll: tableScroll)
            let displayLink = win?.displayLink(target: cadenceMonitor, selector: #selector(FrameCadenceMonitor.onFrame(_:)))
            displayLink?.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
            displayLink?.add(to: .main, forMode: .common)

            let start = Date()
            // 6 seconds smooth VSync-synced continuous scrolling under active ZIP compression
            try? await Task.sleep(for: .seconds(min(6.0, durationSec * 0.55)))
            let scrollOnlyHitches = cadenceMonitor.hitchCount
            let scrollOnlyHitchMs = cadenceMonitor.totalHitchMs
            let scrollOnlyMaxWorkMs = cadenceMonitor.maxScrollWorkMs

            // Pause scroll briefly for 2 rapid search filter switches + Sheet open/close
            cadenceMonitor.scrollEnabled = false
            model.searchQuery = "05"
            try? await Task.sleep(for: .milliseconds(350))
            model.searchQuery = "12"
            try? await Task.sleep(for: .milliseconds(350))
            model.searchQuery = ""
            try? await Task.sleep(for: .milliseconds(300))

            model.presentNewArchiveSheet(initialInputs: [tree])
            try? await Task.sleep(for: .milliseconds(700))
            model.activeSheet = nil
            try? await Task.sleep(for: .milliseconds(300))

            // Resume smooth scrolling for remaining duration
            cadenceMonitor.scrollEnabled = true
            let remaining = max(0.5, durationSec - Date().timeIntervalSince(start))
            try? await Task.sleep(for: .seconds(remaining))

            displayLink?.invalidate()
            let elapsed = max(1.0, Date().timeIntervalSince(start))

            coord.cancelActiveTask()
            _ = await waitForCoordinatorIdle(windowID: model.windowID)
            model.closeArchiveSession()

            writeJSON([
                "displayRefreshHz": refreshHz,
                "measuredDurationSec": (elapsed * 100).rounded() / 100,
                "scrollFramesDriven": cadenceMonitor.scrollSteps,
                "displayLinkFrames": cadenceMonitor.frameCount,
                "scrollPhaseHitchCount": scrollOnlyHitches,
                "scrollPhaseHitchRatioMsPerSec": ((scrollOnlyHitchMs / 6.0) * 1000).rounded() / 1000,
                "maxScrollCallbackWorkMs": (scrollOnlyMaxWorkMs * 1000).rounded() / 1000,
                "totalHitchCount": cadenceMonitor.hitchCount,
                "totalHitchMs": (cadenceMonitor.totalHitchMs * 100).rounded() / 100,
                "hitchTimeRatioMsPerSec": ((cadenceMonitor.totalHitchMs / elapsed) * 1000).rounded() / 1000,
                "maxFrameIntervalMs": (cadenceMonitor.maxFrameMs * 100).rounded() / 100,
                "tableScrollFound": tableScroll != nil,
                "peakEndFootprintMiB": (Double(currentFootprintBytes()) / (1024 * 1024) * 100).rounded() / 100,
            ], to: resultPath)
        } catch {
            writeJSON(["error": "\(error)"], to: resultPath)
        }
        NSApp.terminate(nil)
    }

    // 4. Stage live UI states for real macOS window screenshots (Light + capsule, Dark browsing, New Archive sheet)
    private func runScreenshotStaging(outDir: String, darkOnly: Bool) async {
        guard let model = primaryModel else { NSApp.terminate(nil); return }
        let coord = GlobalArchiveTaskCoordinator.shared

        do {
            let work = try makeSandboxWorkDir(name: "QuickZipP3Shots")
            defer { try? FileManager.default.removeItem(at: work) }

            let root = work.appendingPathComponent("Project Assets", isDirectory: true)
            let docs = root.appendingPathComponent("Documents", isDirectory: true)
            let imgs = root.appendingPathComponent("Images", isDirectory: true)
            try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: imgs, withIntermediateDirectories: true)
            try Data(repeating: 0x25, count: 12_600_000).write(to: root.appendingPathComponent("Artwork.pdf"))
            try Data(repeating: 0x41, count: 4_200).write(to: root.appendingPathComponent("Readme.txt"))
            try Data(repeating: 0x89, count: 12_200_000).write(to: root.appendingPathComponent("Brand.png"))
            try Data("spec".utf8).write(to: docs.appendingPathComponent("Design.md"))
            try Data("hero".utf8).write(to: imgs.appendingPathComponent("Cover.png"))

            let archiveURL = try ArchiveEngine().create(CreateRequest(
                inputURLs: [
                    docs,
                    imgs,
                    root.appendingPathComponent("Artwork.pdf"),
                    root.appendingPathComponent("Readme.txt"),
                    root.appendingPathComponent("Brand.png"),
                ],
                destinationDirectory: work,
                baseName: "Project Assets",
                format: .sevenZip,
                level: .fast
            )).outputURL

            model.openArchive(at: archiveURL)
            await waitForArchiveLoaded(model)

            if let imgsRow = model.visibleRows.first(where: { $0.displayName == "Images" }) {
                model.selectedEntryIDs = [imgsRow.id]
            }
            NSApp.activate(ignoringOtherApps: true)
            guard let win = NSApp.windows.first(where: { $0.isVisible }) else { NSApp.terminate(nil); return }
            win.setContentSize(NSSize(width: 920, height: 620))
            win.center()
            win.makeKeyAndOrderFront(nil)

            let outFolder = resolveSandboxExchangeURL(outDir)
            try? FileManager.default.createDirectory(at: outFolder, withIntermediateDirectories: true)

            func saveWindowSnapshot(window: NSWindow, filename: String, contentOnly: Bool = false) {
                window.displayIfNeeded()
                let view = contentOnly ? window.contentView : (window.contentView?.superview ?? window.contentView)
                guard let view, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                view.cacheDisplay(in: view.bounds, to: rep)
                if let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: outFolder.appendingPathComponent(filename))
                }
            }

            // Shot 1: Light appearance + active Liquid Glass capsule (~50-65% progress)
            model.debugColorSchemeOverride = .light
            let slowSrc = work.appendingPathComponent("big_for_capsule.bin")
            try await Task.detached { try Self.writeLargeFile(to: slowSrc, totalBytes: 360 * 1024 * 1024, realisticMix: true) }.value
            _ = coord.startCreate(ownerWindowID: model.windowID, inputURLs: [slowSrc], destinationDirectory: work, baseName: "Preview", format: .zip, level: .high, ignoreMacOSMetadata: true)
            let waitLimit = Date().addingTimeInterval(4.0)
            while Date() < waitLimit {
                if let frac = coord.capsuleState(for: model.windowID)?.fractionCompleted, frac >= 0.45 {
                    break
                }
                try? await Task.sleep(for: .milliseconds(80))
            }
            saveWindowSnapshot(window: win, filename: "live_light_glass.png")
            coord.cancelActiveTask()
            _ = await waitForCoordinatorIdle(windowID: model.windowID)
            coord.dismissCompletedCapsule(for: model.windowID)

            // Shot 2: Dark appearance static browsing (using SwiftUI preferredColorScheme + contentView capture)
            model.debugColorSchemeOverride = .dark
            win.appearance = NSAppearance(named: .darkAqua)
            try? await Task.sleep(for: .milliseconds(550))
            saveWindowSnapshot(window: win, filename: "live_dark_browse.png", contentOnly: true)

            // Shot 3: Light appearance + New Archive Sheet
            model.debugColorSchemeOverride = .light
            win.appearance = NSAppearance(named: .aqua)
            model.presentNewArchiveSheet(initialInputs: [
                root.appendingPathComponent("Artwork.pdf"),
                root.appendingPathComponent("Brand.png"),
                docs,
            ])
            try? await Task.sleep(for: .milliseconds(600))
            if let sheetWin = win.attachedSheet {
                saveWindowSnapshot(window: sheetWin, filename: "live_new_sheet.png")
            } else {
                saveWindowSnapshot(window: win, filename: "live_new_sheet.png")
            }
            model.activeSheet = nil
            model.debugColorSchemeOverride = nil
            model.closeArchiveSession()
        } catch {
            fputs("Screenshot staging error: \(error)\n", stderr)
        }
        NSApp.terminate(nil)
    }

    // 5. Same-process 3 warmup + 2 x 30 mixed rounds with 30s settle checkpoints & external `leaks` handshake
    private func runLeak30(rounds: Int, batches: Int, settleSec: Int, syncDir: String?, resultPath: String?) async {
        guard let model = primaryModel else { NSApp.terminate(nil); return }
        let coord = GlobalArchiveTaskCoordinator.shared

        do {
            let work = try makeSandboxWorkDir(name: "QuickZipP3Leak30")
            defer { try? FileManager.default.removeItem(at: work) }

            let src = work.appendingPathComponent("src", isDirectory: true)
            let out = work.appendingPathComponent("out", isDirectory: true)
            try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            try Data(String(repeating: "Quick-zip 30-round leak verification line\n", count: 800).utf8)
                .write(to: src.appendingPathComponent("doc.txt"))
            try Data(repeating: 0x42, count: 64 * 1024)
                .write(to: src.appendingPathComponent("blob.bin"))

            // Build a broken truncated archive for failure branch
            let goodSeed = try ArchiveEngine().create(CreateRequest(inputURLs: [src], destinationDirectory: work, baseName: "Seed", format: .zip)).outputURL
            let brokenZip = work.appendingPathComponent("broken.zip")
            try Data(contentsOf: goodSeed).prefix(64).write(to: brokenZip)
            try? FileManager.default.removeItem(at: goodSeed)

            func executeMixedRound(_ r: Int) async {
                let fmt: WritableArchiveFormat = (r % 3 == 0) ? .zip : ((r % 3 == 1) ? .sevenZip : .tarGz)
                _ = coord.startCreate(
                    ownerWindowID: model.windowID,
                    inputURLs: [src],
                    destinationDirectory: out,
                    baseName: "Round_\(r)",
                    format: fmt,
                    level: .fast,
                    ignoreMacOSMetadata: true
                )
                let crState = await waitForCoordinatorIdle(windowID: model.windowID)
                coord.dismissCompletedCapsule(for: model.windowID)

                if let archiveURL = crState?.outputURL {
                    // Open & browse & search inside real ArchiveWindowModel
                    model.openArchive(at: archiveURL)
                    await waitForArchiveLoaded(model)
                    model.searchQuery = "doc"
                    try? await Task.sleep(for: .milliseconds(180))
                    model.searchQuery = ""

                    if r % 6 == 0 {
                        // Cancel branch
                        _ = coord.startExtract(ownerWindowID: model.windowID, archiveURL: archiveURL, destinationDirectory: out, selectedEntryIDs: nil, encoding: .auto)
                        coord.cancelActiveTask()
                        _ = await waitForCoordinatorIdle(windowID: model.windowID)
                    } else if r % 6 == 3 {
                        // Corrupted archive failure branch
                        _ = coord.startExtract(ownerWindowID: model.windowID, archiveURL: brokenZip, destinationDirectory: out, selectedEntryIDs: nil, encoding: .auto)
                        _ = await waitForCoordinatorIdle(windowID: model.windowID)
                    } else {
                        // Normal extract branch
                        _ = coord.startExtract(ownerWindowID: model.windowID, archiveURL: archiveURL, destinationDirectory: out, selectedEntryIDs: nil, encoding: .auto)
                        let exState = await waitForCoordinatorIdle(windowID: model.windowID)
                        if let exURL = exState?.outputURL {
                            try? FileManager.default.removeItem(at: exURL)
                        }
                    }
                    coord.dismissCompletedCapsule(for: model.windowID)
                    model.closeArchiveSession()
                    try? FileManager.default.removeItem(at: archiveURL)
                }
            }

            // 3 warmup rounds + settle
            for r in 0..<3 { await executeMixedRound(r) }
            try? await Task.sleep(for: .seconds(settleSec))
            let warmupFP = currentFootprintBytes()
            let warmupFDs = openFDCount()

            var batchReports: [[String: Any]] = []

            for b in 1...batches {
                var checkpoints: [[String: Any]] = []
                for r in 1...rounds {
                    await executeMixedRound(b * 100 + r)
                    if r == 10 || r == 20 || r == rounds {
                        try? await Task.sleep(for: .seconds(settleSec))
                        let fp = currentFootprintBytes()
                        let deltaBytes = Int64(fp) - Int64(warmupFP)
                        checkpoints.append([
                            "round": r,
                            "footprintMiB": (Double(fp) / (1024 * 1024) * 100).rounded() / 100,
                            "deltaFromWarmupMiB": (Double(deltaBytes) / (1024 * 1024) * 100).rounded() / 100,
                            "openFDs": openFDCount(),
                        ])
                    }
                }

                // Handshake with external driver to run `/usr/bin/leaks <pid>` at end of each batch
                if let syncDir {
                    let sdir = resolveSandboxExchangeURL(syncDir)
                    try? FileManager.default.createDirectory(at: sdir, withIntermediateDirectories: true)
                    try? "\(getpid())".write(to: sdir.appendingPathComponent("leaks_ready_b\(b).txt"), atomically: true, encoding: .utf8)
                    let doneFile = sdir.appendingPathComponent("leaks_done_b\(b).txt")
                    let deadline = Date().addingTimeInterval(120)
                    while !FileManager.default.fileExists(atPath: doneFile.path) && Date() < deadline {
                        try? await Task.sleep(for: .milliseconds(150))
                    }
                }

                batchReports.append([
                    "batch": b,
                    "checkpoints": checkpoints,
                ])
            }

            writeJSON([
                "pid": getpid(),
                "roundsPerBatch": rounds,
                "batches": batches,
                "settleSeconds": settleSec,
                "warmupFootprintMiB": (Double(warmupFP) / (1024 * 1024) * 100).rounded() / 100,
                "warmupOpenFDs": warmupFDs,
                "batchReports": batchReports,
            ], to: resultPath)
        } catch {
            writeJSON(["error": "\(error)"], to: resultPath)
        }
        NSApp.terminate(nil)
    }
}
