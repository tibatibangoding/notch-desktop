import Foundation

public struct BinaryStatus: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let path: String?
    public let isAvailable: Bool
    public let installHint: String
    public let isOptional: Bool

    public init(
        id: String,
        name: String,
        path: String?,
        isAvailable: Bool,
        installHint: String,
        isOptional: Bool
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.isAvailable = isAvailable
        self.installHint = installHint
        self.isOptional = isOptional
    }
}

public enum ConverterError: LocalizedError, Sendable {
    case binaryMissing(name: String, hint: String)
    case unsupportedConversion(source: String, target: String)
    case inputFileNotFound(URL)
    case invalidInput(String)
    case outputWriteFailed(String)
    case processFailed(tool: String, exitCode: Int32, stderr: String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case let .binaryMissing(name, hint):
            return "\(name) binary not found. \(hint)"
        case let .unsupportedConversion(source, target):
            return "Conversion from \(source) to \(target) is not supported."
        case let .inputFileNotFound(url):
            return "Input file not found: \(url.lastPathComponent)"
        case let .invalidInput(reason):
            return reason
        case let .outputWriteFailed(reason):
            return "Failed to write output: \(reason)"
        case let .processFailed(tool, exitCode, stderr):
            let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "\(tool) failed with exit code \(exitCode)."
            }
            let snippet = trimmed.count > 220 ? String(trimmed.suffix(220)) : trimmed
            return "\(tool) failed (\(exitCode)): \(snippet)"
        case .cancelled:
            return "Conversion cancelled."
        }
    }
}

public enum BinaryLocator {
    public static let searchDirectories: [String] = [
        "/opt/homebrew/bin",
        "/usr/local/bin",
        "/usr/bin",
        "/bin"
    ]

    public static let trackedBinaries: [String] = [
        "ffmpeg",
        "ffprobe",
        "pandoc",
        "7zz",
        "magick",
        "sips",
        "textutil",
        "zip",
        "unzip",
        "tar",
        "python3"
    ]

    private static let pathCache = BinaryPathCache()
    private static let encodersCache = FFmpegEncodersCache()

    public static func invalidateCache() {
        pathCache.clear()
        encodersCache.clear()
    }

    public static func locate(_ name: String, customPaths: [String: String] = [:]) -> String? {
        if let resolved = locateSingle(name, customPaths: customPaths) {
            return resolved
        }

        // For 7zz, automatically fall back to 7z.
        if name == "7zz" {
            return locateSingle("7z", customPaths: customPaths)
        }

        return nil
    }

    static func ffmpegEncoders(
        ffmpegPath: String,
        registerProcess: (@Sendable (Process?) -> Void)? = nil
    ) async -> Set<String> {
        let modDate = (try? FileManager.default.attributesOfItem(atPath: ffmpegPath)[.modificationDate]) as? Date
        let key = FFmpegEncodersCacheKey(ffmpegPath: ffmpegPath, modificationDate: modDate)
        if let cached = encodersCache.get(key) {
            return cached
        }

        guard let result = try? await ConverterProcessRunner.run(
            executablePath: ffmpegPath,
            arguments: ["-hide_banner", "-encoders"],
            registerProcess: registerProcess
        ), result.exitCode == 0 else {
            return []
        }

        var encoders: Set<String> = []
        let lines = (result.stdout + "\n" + result.stderr).split(separator: "\n")
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            // Format: " V..... libx264  description..."
            let parts = trimmed.split(whereSeparator: { $0.isWhitespace })
            if parts.count >= 2 && parts[0].count == 6 {
                encoders.insert(String(parts[1]))
            }
        }

        encodersCache.set(encoders, for: key)
        return encoders
    }

    public static func statuses(customPaths: [String: String] = [:]) -> [BinaryStatus] {
        trackedBinaries.map { name in
            let resolved = locate(name, customPaths: customPaths)
            return BinaryStatus(
                id: name,
                name: name,
                path: resolved,
                isAvailable: resolved != nil,
                installHint: installHint(for: name),
                isOptional: isOptionalBinary(name)
            )
        }
    }

    public static func installHint(for name: String) -> String {
        switch name {
        case "ffmpeg", "ffprobe":
            return "Install via: brew install ffmpeg or set path in Settings -> Converter."
        case "pandoc":
            return "Install via: brew install pandoc or set path in Settings -> Converter."
        case "7zz", "7z":
            return "Install via: brew install sevenzip or set path in Settings -> Converter."
        case "magick":
            return "Install via: brew install imagemagick or set path in Settings -> Converter."
        case "python3":
            return "Install via: brew install python or Xcode Command Line Tools."
        case "sips", "textutil", "zip", "unzip", "tar":
            return "Included with macOS."
        default:
            return "Install \(name) or set path in Settings -> Converter."
        }
    }

    private static func isOptionalBinary(_ name: String) -> Bool {
        switch name {
        case "pandoc", "7zz", "magick", "ffmpeg", "ffprobe":
            return true
        default:
            return false
        }
    }

    private static func locateSingle(_ name: String, customPaths: [String: String]) -> String? {
        let key = BinaryCacheKey(name: name, customPaths: customPaths)
        if let cached = pathCache.get(key) {
            return cached
        }

        let fm = FileManager.default
        var resolved: String?

        if let rawCustom = customPaths[name]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawCustom.isEmpty {
            let expanded = NSString(string: rawCustom).expandingTildeInPath
            if isValidExecutable(at: expanded, fileManager: fm) {
                resolved = expanded
            }
        }

        if resolved == nil {
            for dir in searchDirectories {
                let candidate = (dir as NSString).appendingPathComponent(name)
                if candidate == "/usr/bin/python3", !isDeveloperPythonInstalled(fileManager: fm) {
                    continue
                }
                if isValidExecutable(at: candidate, fileManager: fm) {
                    resolved = candidate
                    break
                }
            }
        }

        pathCache.set(resolved, for: key)
        return resolved
    }

    private static func isValidExecutable(at path: String, fileManager fm: FileManager) -> Bool {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir),
              !isDir.boolValue,
              fm.isExecutableFile(atPath: path) else {
            return false
        }
        return true
    }

    private static func isDeveloperPythonInstalled(fileManager fm: FileManager) -> Bool {
        var candidates = [
            "/Library/Developer/CommandLineTools/usr/bin/python3",
            "/Applications/Xcode.app/Contents/Developer/usr/bin/python3",
            "/Applications/Xcode-beta.app/Contents/Developer/usr/bin/python3"
        ]
        if let devDir = ProcessInfo.processInfo.environment["DEVELOPER_DIR"], !devDir.isEmpty {
            candidates.insert((devDir as NSString).appendingPathComponent("usr/bin/python3"), at: 0)
        }
        if let linkTarget = try? fm.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link") {
            let resolved = (linkTarget as NSString).appendingPathComponent("usr/bin/python3")
            candidates.insert(resolved, at: 0)
        }
        return candidates.contains { isValidExecutable(at: $0, fileManager: fm) }
    }
}

// MARK: - Thread-Safe Caches

private struct BinaryCacheKey: Hashable, Sendable {
    let name: String
    let customPaths: [String: String]
}

private enum CachedBinaryPath: Sendable {
    case found(String)
    case missing
}

private final class BinaryPathCache: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [BinaryCacheKey: CachedBinaryPath] = [:]

    func get(_ key: BinaryCacheKey) -> String?? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[key] else { return nil }
        switch entry {
        case let .found(path): return .some(path)
        case .missing: return .some(nil)
        }
    }

    func set(_ path: String?, for key: BinaryCacheKey) {
        lock.lock()
        entries[key] = path.map(CachedBinaryPath.found) ?? .missing
        lock.unlock()
    }

    func clear() {
        lock.lock()
        entries.removeAll()
        lock.unlock()
    }
}

private struct FFmpegEncodersCacheKey: Hashable, Sendable {
    let ffmpegPath: String
    let modificationDate: Date?
}

private final class FFmpegEncodersCache: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [FFmpegEncodersCacheKey: Set<String>] = [:]

    func get(_ key: FFmpegEncodersCacheKey) -> Set<String>? {
        lock.lock()
        defer { lock.unlock() }
        return entries[key]
    }

    func set(_ encoders: Set<String>, for key: FFmpegEncodersCacheKey) {
        lock.lock()
        entries[key] = encoders
        lock.unlock()
    }

    func clear() {
        lock.lock()
        entries.removeAll()
        lock.unlock()
    }
}

// MARK: - Internal Subprocess Runner

struct ProcessResult: Sendable {
    let exitCode: Int32
    let stdout: String
    let stderr: String
}

private final class DataAccumulator: @unchecked Sendable {
    private static let maxCapturedBytes = 256 * 1024 // 256 KB rolling tail

    private let lock = NSLock()
    private var data = Data()
    private var lineBuffer = Data()

    func append(_ chunk: Data, onLine: (@Sendable (String) -> Void)? = nil) {
        guard !chunk.isEmpty else { return }
        var linesToEmit: [String] = []

        lock.lock()
        if chunk.count >= Self.maxCapturedBytes {
            data = Data(chunk.suffix(Self.maxCapturedBytes))
        } else {
            data.append(chunk)
            if data.count > Self.maxCapturedBytes {
                data = Data(data.suffix(Self.maxCapturedBytes))
            }
        }

        if onLine != nil {
            lineBuffer.append(chunk)
            while let breakIndex = Self.nextLineBreakIndex(in: lineBuffer) {
                let lineData = lineBuffer[lineBuffer.startIndex..<breakIndex]
                var removeEnd = lineBuffer.index(after: breakIndex)
                if lineBuffer[breakIndex] == 0x0D,
                   removeEnd < lineBuffer.endIndex,
                   lineBuffer[removeEnd] == 0x0A {
                    removeEnd = lineBuffer.index(after: removeEnd)
                }
                let line = String(decoding: lineData, as: UTF8.self)
                lineBuffer.removeSubrange(lineBuffer.startIndex..<removeEnd)
                if !line.isEmpty {
                    linesToEmit.append(line)
                }
            }

            if lineBuffer.count > Self.maxCapturedBytes {
                lineBuffer = Data(lineBuffer.suffix(Self.maxCapturedBytes))
            }
        }
        lock.unlock()

        if let onLine = onLine {
            for line in linesToEmit {
                onLine(line)
            }
        }
    }

    func flushRemainingLines(onLine: (@Sendable (String) -> Void)?) {
        guard let onLine = onLine else { return }
        var remainder: String?
        lock.lock()
        if !lineBuffer.isEmpty {
            remainder = String(decoding: lineBuffer, as: UTF8.self)
            lineBuffer.removeAll()
        }
        lock.unlock()
        if let remainder = remainder, !remainder.isEmpty {
            onLine(remainder)
        }
    }

    func string() -> String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self)
    }

    private static func nextLineBreakIndex(in buffer: Data) -> Data.Index? {
        let lf = buffer.firstIndex(of: 0x0A)
        let cr = buffer.firstIndex(of: 0x0D)
        switch (lf, cr) {
        case let (a?, b?):
            return min(a, b)
        case let (a?, nil):
            return a
        case let (nil, b?):
            return b
        case (nil, nil):
            return nil
        }
    }
}

private final class PipeStreamState: @unchecked Sendable {
    private let lock = NSLock()
    private let handle: FileHandle
    private var closed = false

    init(handle: FileHandle) {
        self.handle = handle
    }

    func readAvailableChunk() -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return nil }
        let chunk = handle.availableData
        if chunk.isEmpty {
            handle.readabilityHandler = nil
            return nil
        }
        return chunk
    }

    func drainAndClose() -> Data {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return Data() }
        handle.readabilityHandler = nil
        let remaining = (try? handle.readToEnd()) ?? Data()
        try? handle.close()
        closed = true
        return remaining
    }

    func closeOnly() {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        handle.readabilityHandler = nil
        try? handle.close()
        closed = true
    }
}

private final class ProcessBox: @unchecked Sendable {
    private enum State {
        case pending
        case starting(Process)
        case running(Process)
        case finished
    }

    private let lock = NSLock()
    private var state: State = .pending
    private var cancelled = false
    private var killWorkItem: DispatchWorkItem?

    /// Transitions `pending` -> `starting(process)`. Returns `false` if already cancelled or finished.
    func beginStarting(_ process: Process) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !cancelled, case .pending = state else {
            return false
        }
        state = .starting(process)
        return true
    }

    /// Transitions `starting(process)` -> `running(process)`.
    /// If cancellation occurred while `process.run()` was executing, triggers SIGTERM + SIGKILL escalation.
    func markRunning() {
        let shouldTerminate: Bool
        let proc: Process?
        var workToSchedule: DispatchWorkItem?

        lock.lock()
        switch state {
        case let .starting(current):
            state = .running(current)
            if cancelled {
                shouldTerminate = true
                proc = current
                workToSchedule = makeKillEscalationLocked(for: current)
            } else {
                shouldTerminate = false
                proc = nil
            }
        case .pending, .running, .finished:
            shouldTerminate = false
            proc = nil
        }
        lock.unlock()

        if shouldTerminate, let proc = proc, proc.isRunning {
            proc.terminate()
        }
        if let work = workToSchedule {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2.0, execute: work)
        }
    }

    /// Transitions any state -> `finished`, cancels any pending SIGKILL escalation, and returns whether cancelled.
    func finish() -> Bool {
        lock.lock()
        let wasCancelled = cancelled
        let work = killWorkItem
        killWorkItem = nil
        state = .finished
        lock.unlock()

        work?.cancel()
        return wasCancelled
    }

    func cancel() {
        let procToTerminate: Process?
        var workToSchedule: DispatchWorkItem?

        lock.lock()
        cancelled = true
        switch state {
        case let .running(proc):
            procToTerminate = proc
            workToSchedule = makeKillEscalationLocked(for: proc)
        case .pending, .starting, .finished:
            procToTerminate = nil
        }
        lock.unlock()

        if let proc = procToTerminate, proc.isRunning {
            proc.terminate()
        }
        if let work = workToSchedule {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2.0, execute: work)
        }
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    private func makeKillEscalationLocked(for process: Process) -> DispatchWorkItem? {
        guard killWorkItem == nil else { return nil }
        let pid = process.processIdentifier
        guard pid > 0 else { return nil }
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            let stillRunning: Bool
            self.lock.lock()
            if case let .running(current) = self.state, current.processIdentifier == pid {
                stillRunning = current.isRunning
            } else {
                stillRunning = false
            }
            self.lock.unlock()

            if stillRunning {
                kill(pid, SIGKILL)
            }
        }
        killWorkItem = work
        return work
    }
}

enum ConverterProcessRunner {
    static func run(
        executablePath: String,
        arguments: [String],
        currentDirectoryURL: URL? = nil,
        environment: [String: String]? = nil,
        onStdoutLine: (@Sendable (String) -> Void)? = nil,
        registerProcess: (@Sendable (Process?) -> Void)? = nil
    ) async throws -> ProcessResult {
        try Task.checkCancellation()

        let box = ProcessBox()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let resumeOnce = OnceResumer(continuation: continuation)

                DispatchQueue.global(qos: .userInitiated).async {
                    if box.isCancelled {
                        resumeOnce.resume(throwing: ConverterError.cancelled)
                        return
                    }

                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: executablePath)
                    process.arguments = arguments
                    if let currentDirectoryURL = currentDirectoryURL {
                        process.currentDirectoryURL = currentDirectoryURL
                    }
                    if let environment = environment {
                        process.environment = environment
                    }

                    let stdoutPipe = Pipe()
                    let stderrPipe = Pipe()
                    process.standardOutput = stdoutPipe
                    process.standardError = stderrPipe
                    process.standardInput = FileHandle.nullDevice

                    let stdoutReader = PipeStreamState(handle: stdoutPipe.fileHandleForReading)
                    let stderrReader = PipeStreamState(handle: stderrPipe.fileHandleForReading)
                    let stdoutWrite = stdoutPipe.fileHandleForWriting
                    let stderrWrite = stderrPipe.fileHandleForWriting

                    let stdoutBuffer = DataAccumulator()
                    let stderrBuffer = DataAccumulator()

                    stdoutPipe.fileHandleForReading.readabilityHandler = { _ in
                        guard let chunk = stdoutReader.readAvailableChunk() else { return }
                        stdoutBuffer.append(chunk, onLine: onStdoutLine)
                    }

                    stderrPipe.fileHandleForReading.readabilityHandler = { _ in
                        guard let chunk = stderrReader.readAvailableChunk() else { return }
                        stderrBuffer.append(chunk)
                    }

                    process.terminationHandler = { proc in
                        let remainingOut = stdoutReader.drainAndClose()
                        if !remainingOut.isEmpty {
                            stdoutBuffer.append(remainingOut, onLine: onStdoutLine)
                        }
                        stdoutBuffer.flushRemainingLines(onLine: onStdoutLine)

                        let remainingErr = stderrReader.drainAndClose()
                        if !remainingErr.isEmpty {
                            stderrBuffer.append(remainingErr)
                        }

                        try? stdoutWrite.close()
                        try? stderrWrite.close()

                        let wasCancelled = box.finish()
                        registerProcess?(nil)

                        if wasCancelled {
                            resumeOnce.resume(throwing: ConverterError.cancelled)
                            return
                        }

                        let result = ProcessResult(
                            exitCode: proc.terminationStatus,
                            stdout: stdoutBuffer.string(),
                            stderr: stderrBuffer.string()
                        )
                        resumeOnce.resume(returning: result)
                    }

                    guard box.beginStarting(process) else {
                        stdoutReader.closeOnly()
                        stderrReader.closeOnly()
                        try? stdoutWrite.close()
                        try? stderrWrite.close()
                        _ = box.finish()
                        resumeOnce.resume(throwing: ConverterError.cancelled)
                        return
                    }

                    do {
                        try process.run()
                        try? stdoutWrite.close()
                        try? stderrWrite.close()
                        registerProcess?(process)
                        box.markRunning()
                    } catch {
                        stdoutReader.closeOnly()
                        stderrReader.closeOnly()
                        try? stdoutWrite.close()
                        try? stderrWrite.close()
                        _ = box.finish()
                        registerProcess?(nil)
                        resumeOnce.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            box.cancel()
        }
    }
}

private final class OnceResumer: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<ProcessResult, Error>?

    init(continuation: CheckedContinuation<ProcessResult, Error>) {
        self.continuation = continuation
    }

    func resume(returning value: ProcessResult) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(returning: value)
    }

    func resume(throwing error: Error) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(throwing: error)
    }
}
