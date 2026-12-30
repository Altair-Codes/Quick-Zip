import ArchiveCore
import Darwin
import Foundation

struct ProbeMetrics: Codable {
    let wallSeconds: Double
    let userCPUSeconds: Double
    let sysCPUSeconds: Double
    let totalCPUSeconds: Double
    let peakFootprintBytes: UInt64
    let peakRSSBytes: UInt64
}

func currentPhysicalFootprintBytes() -> UInt64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) { ptr in
        ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
        }
    }
    return kr == KERN_SUCCESS ? UInt64(info.phys_footprint) : 0
}

func currentRusage() -> (user: Double, sys: Double, maxRSS: UInt64) {
    var ru = rusage()
    getrusage(RUSAGE_SELF, &ru)
    let u = Double(ru.ru_utime.tv_sec) + Double(ru.ru_utime.tv_usec) / 1_000_000.0
    let s = Double(ru.ru_stime.tv_sec) + Double(ru.ru_stime.tv_usec) / 1_000_000.0
    return (u, s, UInt64(ru.ru_maxrss))
}

final class PeakFootprintMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private var peak: UInt64
    private var running = true

    init() {
        self.peak = currentPhysicalFootprintBytes()
    }

    func start() {
        DispatchQueue(label: "quickzip.probe.footprint").async { [self] in
            while true {
                lock.lock()
                let active = running
                if active {
                    let cur = currentPhysicalFootprintBytes()
                    if cur > peak { peak = cur }
                }
                lock.unlock()
                if !active { break }
                usleep(20_000)
            }
        }
    }

    func stop() -> UInt64 {
        lock.lock()
        let cur = currentPhysicalFootprintBytes()
        if cur > peak { peak = cur }
        running = false
        let captured = peak
        lock.unlock()
        return captured
    }
}

func measure<T>(_ work: () throws -> T) throws -> (result: T, metrics: ProbeMetrics) {
    let monitor = PeakFootprintMonitor()
    monitor.start()

    let t0 = DispatchTime.now().uptimeNanoseconds
    let ru0 = currentRusage()
    let result: T
    do {
        result = try work()
    } catch {
        _ = monitor.stop()
        throw error
    }
    let ru1 = currentRusage()
    let t1 = DispatchTime.now().uptimeNanoseconds
    let capturedPeak = monitor.stop()

    let wall = Double(t1 - t0) / 1_000_000_000.0
    let user = max(0, ru1.user - ru0.user)
    let sys = max(0, ru1.sys - ru0.sys)
    let metrics = ProbeMetrics(
        wallSeconds: wall,
        userCPUSeconds: user,
        sysCPUSeconds: sys,
        totalCPUSeconds: user + sys,
        peakFootprintBytes: capturedPeak,
        peakRSSBytes: ru1.maxRSS
    )
    return (result, metrics)
}

func printJSON<T: Encodable>(_ value: T) {
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    if let data = try? enc.encode(value), let str = String(data: data, encoding: .utf8) {
        print(str)
    }
}

func parseFlag(_ args: [String], name: String) -> String? {
    guard let idx = args.firstIndex(of: name), idx + 1 < args.count else { return nil }
    return args[idx + 1]
}

func hasFlag(_ args: [String], name: String) -> Bool {
    args.contains(name)
}

let args = Array(CommandLine.arguments.dropFirst())
guard let cmd = args.first else {
    fputs("Usage: QuickZipProbe <version|inspect|list|extract|create> [options]\n", stderr)
    exit(2)
}

let memLimitMB = UInt64(parseFlag(args, name: "--memlimit-mb") ?? "128") ?? 128
let bufKB = Int(parseFlag(args, name: "--buf-kb") ?? "256") ?? 256
let engine = ArchiveEngine(config: ArchiveEngineConfig(
    decoderMemoryLimitBytes: memLimitMB * 1024 * 1024,
    ioBufferSize: bufKB * 1024
))

do {
    switch cmd {
    case "version":
        printJSON(ArchiveEngine.versions())

    case "inspect":
        guard args.count >= 2 else { throw ArchiveError.internalError("Missing archive path") }
        let url = URL(fileURLWithPath: args[1])
        let info = try engine.inspect(url: url)
        printJSON(info)

    case "list":
        guard args.count >= 2 else { throw ArchiveError.internalError("Missing archive path") }
        let url = URL(fileURLWithPath: args[1])
        let encName = parseFlag(args, name: "--encoding") ?? "auto"
        let encoding = FilenameEncoding(rawValue: encName) ?? .auto
        let password = parseFlag(args, name: "--password")
        let (entries, metrics) = try measure {
            try engine.list(url: url, encoding: encoding, password: password)
        }
        struct ListReport: Codable {
            let count: Int
            let entries: [ArchiveEntry]
            let metrics: ProbeMetrics
        }
        printJSON(ListReport(count: entries.count, entries: entries, metrics: metrics))

    case "extract":
        guard args.count >= 2 else { throw ArchiveError.internalError("Missing archive path") }
        let url = URL(fileURLWithPath: args[1])
        let toPath = parseFlag(args, name: "--to") ?? "/tmp/quickzip-probe-out"
        let encName = parseFlag(args, name: "--encoding") ?? "auto"
        let encoding = FilenameEncoding(rawValue: encName) ?? .auto
        let password = parseFlag(args, name: "--password")
        let discard = hasFlag(args, name: "--discard")
        let idsArg = parseFlag(args, name: "--ids")
        let selectedIDs: Set<UInt64>? = idsArg.map {
            Set($0.split(separator: ",").compactMap { UInt64($0) })
        }

        let inspected = try? engine.inspect(url: url)
        let (summary, metrics) = try measure {
            try engine.extractRawForProbe(
                url: url,
                to: URL(fileURLWithPath: toPath),
                selectedIDs: selectedIDs,
                encoding: encoding,
                password: password,
                singleFileOutputName: inspected?.suggestedSingleFileName,
                discardOutputToDevNull: discard
            )
        }
        struct ExtractReport: Codable {
            let summary: ExtractSummary
            let metrics: ProbeMetrics
        }
        printJSON(ExtractReport(summary: summary, metrics: metrics))

    case "create":
        let fmtStr = parseFlag(args, name: "--format") ?? "zip"
        guard let fmt = WritableArchiveFormat(rawValue: fmtStr) else {
            throw ArchiveError.unsupportedFormat("Invalid format: \(fmtStr)")
        }
        guard let outPath = parseFlag(args, name: "--out") else {
            throw ArchiveError.internalError("Missing --out")
        }
        let level: Int32
        if let rawLvl = parseFlag(args, name: "--raw-level"), let parsed = Int32(rawLvl) {
            level = parsed
        } else {
            let lvlName = parseFlag(args, name: "--level") ?? "standard"
            let cLevel = CompressionLevel(rawValue: lvlName) ?? .standard
            level = cLevel.engineLevel(for: fmt)
        }
        let storeOnly = hasFlag(args, name: "--store")
        let includeMeta = hasFlag(args, name: "--keep-macos-meta")

        var inputs: [URL] = []
        var i = 1
        while i < args.count {
            let a = args[i]
            if ["--format", "--out", "--level", "--raw-level", "--memlimit-mb", "--buf-kb"].contains(a) {
                i += 2
            } else if ["--store", "--keep-macos-meta"].contains(a) {
                i += 1
            } else {
                inputs.append(URL(fileURLWithPath: a))
                i += 1
            }
        }
        guard !inputs.isEmpty else { throw ArchiveError.internalError("No input paths") }

        let (summary, metrics) = try measure {
            try engine.createArchiveForProbe(
                inputs: inputs,
                outputURL: URL(fileURLWithPath: outPath),
                format: fmt,
                compressionLevel: level,
                zipStoreOnly: storeOnly,
                ignoreMacOSMetadata: !includeMeta
            )
        }
        struct CreateReport: Codable {
            let format: String
            let level: Int32
            let storeOnly: Bool
            let bufferKB: Int
            let summary: CreateSummary
            let metrics: ProbeMetrics
        }
        printJSON(CreateReport(
            format: fmt.rawValue,
            level: level,
            storeOnly: storeOnly,
            bufferKB: bufKB,
            summary: summary,
            metrics: metrics
        ))

    case "leak-loop":
        let rounds = Int(parseFlag(args, name: "--rounds") ?? "30") ?? 30
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuickZipLeakLoop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let srcDir = tmpRoot.appendingPathComponent("src", isDirectory: true)
        let outDir = tmpRoot.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        try Data(String(repeating: "Quick-zip leak loop test line 0123456789\n", count: 800).utf8)
            .write(to: srcDir.appendingPathComponent("doc.txt"))
        try Data(repeating: 0x5A, count: 64 * 1024)
            .write(to: srcDir.appendingPathComponent("blob.bin"))

        func runRound(_ r: Int) throws {
            try autoreleasepool {
                let fmt: WritableArchiveFormat = (r % 3 == 0) ? .zip : ((r % 3 == 1) ? .sevenZip : .tarGz)
                let created = try engine.create(CreateRequest(
                    inputURLs: [srcDir],
                    destinationDirectory: outDir,
                    baseName: "Loop_\(r)",
                    format: fmt,
                    level: .fast
                ))
                _ = try engine.inspect(url: created.outputURL)
                _ = try engine.list(url: created.outputURL)

                if r % 6 == 0 {
                    // Cancelled extract branch
                    let tok = CancellationToken()
                    tok.cancel()
                    _ = try? engine.extract(ExtractRequest(archiveURL: created.outputURL, destinationDirectory: outDir), cancellation: tok)
                } else if r % 6 == 3 {
                    // Corrupted truncated archive branch
                    let badURL = tmpRoot.appendingPathComponent("broken_\(r).zip")
                    let raw = try Data(contentsOf: created.outputURL)
                    try raw.prefix(max(16, raw.count / 3)).write(to: badURL)
                    _ = try? engine.extract(ExtractRequest(archiveURL: badURL, destinationDirectory: outDir))
                    try? FileManager.default.removeItem(at: badURL)
                } else {
                    let extracted = try engine.extract(ExtractRequest(archiveURL: created.outputURL, destinationDirectory: outDir))
                    try FileManager.default.removeItem(at: extracted.outputURL)
                }
                try FileManager.default.removeItem(at: created.outputURL)
            }
        }

        func openFDs() -> Int {
            (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? 0
        }

        for r in 0..<3 { try runRound(r) }
        let warmupFP = currentPhysicalFootprintBytes()
        let warmupFD = openFDs()

        var checkpoints: [[String: Double]] = []
        for r in 1...rounds {
            try runRound(r + 3)
            if r == 10 || r == 20 || r == rounds {
                let fp = currentPhysicalFootprintBytes()
                checkpoints.append([
                    "round": Double(r),
                    "footprintMiB": (Double(fp) / (1024 * 1024) * 100).rounded() / 100,
                    "deltaMiB": (Double(Int64(fp) - Int64(warmupFP)) / (1024 * 1024) * 100).rounded() / 100,
                    "openFDs": Double(openFDs()),
                ])
            }
        }

        struct LeakLoopReport: Codable {
            let rounds: Int
            let warmupFootprintMiB: Double
            let warmupOpenFDs: Int
            let checkpoints: [[String: Double]]
        }
        printJSON(LeakLoopReport(
            rounds: rounds,
            warmupFootprintMiB: (Double(warmupFP) / (1024 * 1024) * 100).rounded() / 100,
            warmupOpenFDs: warmupFD,
            checkpoints: checkpoints
        ))

    default:
        fputs("Unknown command: \(cmd)\n", stderr)
        exit(2)
    }
} catch let err as ArchiveError {
    fputs("ARCHIVE_ERROR: \(err.description)\n", stderr)
    exit(1)
} catch {
    fputs("ERROR: \(error)\n", stderr)
    exit(1)
}
