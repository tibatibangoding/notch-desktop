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
        let fm = FileManager.default

        if let rawCustom = customPaths[name]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawCustom.isEmpty {
            let expanded = NSString(string: rawCustom).expandingTildeInPath
            if fm.isExecutableFile(atPath: expanded) {
                return expanded
            }
        }

        for dir in searchDirectories {
            let candidate = (dir as NSString).appendingPathComponent(name)
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }

        return nil
    }
}

// MARK: - Internal Subprocess Runner

struct ProcessResult: Sendable {
    let exitCode: Int32
    let stdout: String
    let stderr: String
}

private final class DataAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private var lineBuffer = Data()

    func append(_ chunk: Data, onLine: (@Sendable (String) -> Void)? = nil) {
        guard !chunk.isEmpty else { return }
        var linesToEmit: [String] = []

        lock.lock()
        data.append(chunk)
        if onLine != nil {
            lineBuffer.append(chunk)
            while let range = lineBuffer.firstRange(of: Data([0x0A])) ?? lineBuffer.firstRange(of: Data([0x0D])) {
                let lineData = lineBuffer.subdata(in: lineBuffer.startIndex..<range.lowerBound)
                lineBuffer.removeSubrange(lineBuffer.startIndex..<range.upperBound)
                if let line = String(data: lineData, encoding: .utf8), !line.isEmpty {
                    linesToEmit.append(line)
                }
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
            remainder = String(data: lineBuffer, encoding: .utf8)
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
        return String(data: data, encoding: .utf8) ?? ""
    }
}

private final class ProcessBox: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    func set(_ process: Process?) {
        let shouldTerminate: Bool
        lock.lock()
        self.process = process
        shouldTerminate = cancelled && process != nil
        lock.unlock()

        if shouldTerminate, let process = process, process.isRunning {
            process.terminate()
        }
    }

    func cancel() {
        let proc: Process?
        lock.lock()
        cancelled = true
        proc = process
        lock.unlock()

        if let proc = proc, proc.isRunning {
            proc.terminate()
        }
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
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
                DispatchQueue.global(qos: .userInitiated).async {
                    if box.isCancelled || Task.isCancelled {
                        continuation.resume(throwing: ConverterError.cancelled)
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

                    let stdoutBuffer = DataAccumulator()
                    let stderrBuffer = DataAccumulator()

                    stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                        let chunk = handle.availableData
                        if chunk.isEmpty {
                            handle.readabilityHandler = nil
                            return
                        }
                        stdoutBuffer.append(chunk, onLine: onStdoutLine)
                    }

                    stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                        let chunk = handle.availableData
                        if chunk.isEmpty {
                            handle.readabilityHandler = nil
                            return
                        }
                        stderrBuffer.append(chunk)
                    }

                    let resumeOnce = OnceResumer(continuation: continuation)

                    process.terminationHandler = { proc in
                        stdoutPipe.fileHandleForReading.readabilityHandler = nil
                        stderrPipe.fileHandleForReading.readabilityHandler = nil

                        // Drain any remaining bytes buffered in the pipes.
                        let remainingOut = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                        if !remainingOut.isEmpty {
                            stdoutBuffer.append(remainingOut, onLine: onStdoutLine)
                        }
                        stdoutBuffer.flushRemainingLines(onLine: onStdoutLine)

                        let remainingErr = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                        if !remainingErr.isEmpty {
                            stderrBuffer.append(remainingErr)
                        }

                        box.set(nil)
                        registerProcess?(nil)

                        if box.isCancelled || Task.isCancelled {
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

                    do {
                        box.set(process)
                        registerProcess?(process)
                        try process.run()
                        if box.isCancelled && process.isRunning {
                            process.terminate()
                        }
                    } catch {
                        stdoutPipe.fileHandleForReading.readabilityHandler = nil
                        stderrPipe.fileHandleForReading.readabilityHandler = nil
                        box.set(nil)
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
