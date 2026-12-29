import AppKit
import CryptoKit
import Darwin
import Foundation
import ImageIO

@MainActor
public protocol MediaProvider: AnyObject {
    var source: MediaSource { get }
    var currentTrack: MediaTrack? { get }
    var isAvailable: Bool { get }
    var onUpdate: ((MediaTrack?) -> Void)? { get set }

    func startObserving()
    func stopObserving()
    func refresh() async
    func send(_ command: MediaCommand) async
}

public struct AppleScriptExecutionResult: Sendable, Equatable {
    public let output: String?
    public let stderr: String?
    public let exitStatus: Int32
    public let timedOut: Bool

    public init(
        output: String?,
        stderr: String?,
        exitStatus: Int32,
        timedOut: Bool
    ) {
        self.output = output
        self.stderr = stderr
        self.exitStatus = exitStatus
        self.timedOut = timedOut
    }
}

public enum AppleScriptRunner {
    /// Returns `true` when `osascript` stderr indicates macOS Automation TCC denied access (`-1743`).
    public static func isAutomationDeniedError(stderr: String?) -> Bool {
        guard let stderr = stderr, !stderr.isEmpty else { return false }
        let lowered = stderr.lowercased()
        return lowered.contains("-1743")
            || lowered.contains("not authorized to send apple events")
    }

    /// Runs an AppleScript via `/usr/bin/osascript` off the main actor with non-blocking pipe
    /// draining, task cancellation support, and a hard timeout.
    public static func run(
        _ script: String,
        timeoutSeconds: TimeInterval = 2.0,
        qualityOfService: QualityOfService = .utility
    ) async -> String? {
        let result = await runDetailed(
            script,
            timeoutSeconds: timeoutSeconds,
            qualityOfService: qualityOfService
        )
        return result.exitStatus == 0 ? result.output : nil
    }

    /// Runs an AppleScript via `/usr/bin/osascript` and returns detailed stdout/stderr/exit/timeout info.
    public static func runDetailed(
        _ script: String,
        timeoutSeconds: TimeInterval = 2.0,
        qualityOfService: QualityOfService = .utility
    ) async -> AppleScriptExecutionResult {
        let clampedTimeout = max(0.1, timeoutSeconds)
        let dispatchQoS: DispatchQoS.QoSClass
        switch qualityOfService {
        case .userInteractive:
            dispatchQoS = .userInteractive
        case .userInitiated:
            dispatchQoS = .userInitiated
        case .background:
            dispatchQoS = .background
        case .utility, .default:
            dispatchQoS = .utility
        @unknown default:
            dispatchQoS = .utility
        }

        final class ExecutionBox: @unchecked Sendable {
            private enum State {
                case pending
                case running
                case finished
            }

            private let lock = NSLock()
            private var state: State = .pending
            private var isAborted = false
            private var abortTimedOut = false
            private var stdoutData = Data()
            private var stderrData = Data()
            private var process: Process?
            private var stdoutReadHandle: FileHandle?
            private var stdoutWriteHandle: FileHandle?
            private var stderrReadHandle: FileHandle?
            private var stderrWriteHandle: FileHandle?
            private var continuation: CheckedContinuation<AppleScriptExecutionResult, Never>?
            private var timeoutWorkItem: DispatchWorkItem?
            private var killWorkItem: DispatchWorkItem?

            /// Stores the continuation. Returns `false` if already aborted/cancelled (and resumes it immediately).
            func setContinuation(_ continuation: CheckedContinuation<AppleScriptExecutionResult, Never>) -> Bool {
                lock.lock()
                if isAborted || state == .finished {
                    state = .finished
                    let timedOut = abortTimedOut
                    let snapshotStderr = stderrData
                    lock.unlock()
                    continuation.resume(
                        returning: AppleScriptExecutionResult(
                            output: nil,
                            stderr: Self.trimmedNonEmptyUTF8(snapshotStderr),
                            exitStatus: -1,
                            timedOut: timedOut
                        )
                    )
                    return false
                }
                self.continuation = continuation
                lock.unlock()
                return true
            }

            /// Atomically checks abort state, attaches handles, installs EOF-safe readability handlers,
            /// schedules timeout, and spawns the process under the lock so cancel/timeout cannot race `run()`.
            func start(
                process: Process,
                stdoutPipe: Pipe,
                stderrPipe: Pipe,
                timeoutSeconds: TimeInterval,
                qos: DispatchQoS.QoSClass
            ) {
                let outRead = stdoutPipe.fileHandleForReading
                let outWrite = stdoutPipe.fileHandleForWriting
                let errRead = stderrPipe.fileHandleForReading
                let errWrite = stderrPipe.fileHandleForWriting

                lock.lock()
                if isAborted || state != .pending {
                    let cont = continuation
                    continuation = nil
                    let timedOut = abortTimedOut
                    let snapshotStderr = stderrData
                    state = .finished
                    lock.unlock()

                    Self.closeHandles(outRead, outWrite, errRead, errWrite)
                    cont?.resume(
                        returning: AppleScriptExecutionResult(
                            output: nil,
                            stderr: Self.trimmedNonEmptyUTF8(snapshotStderr),
                            exitStatus: -1,
                            timedOut: timedOut
                        )
                    )
                    return
                }

                self.process = process
                self.stdoutReadHandle = outRead
                self.stdoutWriteHandle = outWrite
                self.stderrReadHandle = errRead
                self.stderrWriteHandle = errWrite

                outRead.readabilityHandler = { [weak self] handle in
                    let chunk = handle.availableData
                    if chunk.isEmpty {
                        handle.readabilityHandler = nil
                        return
                    }
                    self?.appendStdout(chunk)
                }

                errRead.readabilityHandler = { [weak self] handle in
                    let chunk = handle.availableData
                    if chunk.isEmpty {
                        handle.readabilityHandler = nil
                        return
                    }
                    self?.appendStderr(chunk)
                }

                process.terminationHandler = { [weak self] terminated in
                    self?.finishFromTermination(exitStatus: terminated.terminationStatus)
                }

                do {
                    try process.run()
                    state = .running
                    let workItem = DispatchWorkItem { [weak self] in
                        self?.abort(timedOut: true)
                    }
                    self.timeoutWorkItem = workItem
                    lock.unlock()

                    DispatchQueue.global(qos: qos).asyncAfter(
                        deadline: .now() + timeoutSeconds,
                        execute: workItem
                    )
                } catch {
                    state = .finished
                    let cont = continuation
                    continuation = nil
                    self.process = nil
                    self.stdoutReadHandle = nil
                    self.stdoutWriteHandle = nil
                    self.stderrReadHandle = nil
                    self.stderrWriteHandle = nil
                    let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
                    lock.unlock()

                    outRead.readabilityHandler = nil
                    errRead.readabilityHandler = nil
                    Self.closeHandles(outRead, outWrite, errRead, errWrite)
                    cont?.resume(
                        returning: AppleScriptExecutionResult(
                            output: nil,
                            stderr: message.isEmpty ? nil : message,
                            exitStatus: -1,
                            timedOut: false
                        )
                    )
                }
            }

            func appendStdout(_ data: Data) {
                guard !data.isEmpty else { return }
                lock.lock()
                if state != .finished {
                    stdoutData.append(data)
                }
                lock.unlock()
            }

            func appendStderr(_ data: Data) {
                guard !data.isEmpty else { return }
                lock.lock()
                if state != .finished {
                    stderrData.append(data)
                }
                lock.unlock()
            }

            func finishFromTermination(exitStatus: Int32) {
                lock.lock()
                let killItem = killWorkItem
                killWorkItem = nil
                let workItem = timeoutWorkItem
                timeoutWorkItem = nil

                guard state != .finished else {
                    lock.unlock()
                    workItem?.cancel()
                    killItem?.cancel()
                    return
                }

                state = .finished
                let cont = continuation
                continuation = nil
                let outRead = stdoutReadHandle
                let outWrite = stdoutWriteHandle
                let errRead = stderrReadHandle
                let errWrite = stderrWriteHandle
                stdoutReadHandle = nil
                stdoutWriteHandle = nil
                stderrReadHandle = nil
                stderrWriteHandle = nil
                process = nil
                var finalStdout = stdoutData
                var finalStderr = stderrData
                lock.unlock()

                workItem?.cancel()
                killItem?.cancel()
                outRead?.readabilityHandler = nil
                errRead?.readabilityHandler = nil

                // Close parent write ends first so readToEnd() cannot block waiting for EOF.
                try? outWrite?.close()
                try? errWrite?.close()

                if let remainingOut = try? outRead?.readToEnd(), !remainingOut.isEmpty {
                    finalStdout.append(remainingOut)
                }
                if let remainingErr = try? errRead?.readToEnd(), !remainingErr.isEmpty {
                    finalStderr.append(remainingErr)
                }

                try? outRead?.close()
                try? errRead?.close()

                cont?.resume(
                    returning: AppleScriptExecutionResult(
                        output: Self.trimmedNonEmptyUTF8(finalStdout),
                        stderr: Self.trimmedNonEmptyUTF8(finalStderr),
                        exitStatus: exitStatus,
                        timedOut: false
                    )
                )
            }

            func abort(timedOut: Bool) {
                lock.lock()
                isAborted = true
                if timedOut {
                    abortTimedOut = true
                }
                let workItem = timeoutWorkItem
                timeoutWorkItem = nil

                guard state != .finished else {
                    lock.unlock()
                    workItem?.cancel()
                    return
                }

                let runningProcess = process
                let shouldTerminate = (state == .running && runningProcess != nil)
                let cont = continuation
                continuation = nil
                let outRead = stdoutReadHandle
                let outWrite = stdoutWriteHandle
                let errRead = stderrReadHandle
                let errWrite = stderrWriteHandle
                let snapshotStderr = stderrData

                state = .finished
                stdoutReadHandle = nil
                stdoutWriteHandle = nil
                stderrReadHandle = nil
                stderrWriteHandle = nil
                process = nil

                var scheduledKillItem: DispatchWorkItem?
                if shouldTerminate, let proc = runningProcess {
                    let pid = proc.processIdentifier
                    if pid > 0 {
                        let item = DispatchWorkItem { [weak proc] in
                            if let proc = proc, proc.isRunning {
                                kill(pid, SIGKILL)
                            }
                        }
                        killWorkItem = item
                        scheduledKillItem = item
                    }
                }
                lock.unlock()

                workItem?.cancel()
                outRead?.readabilityHandler = nil
                errRead?.readabilityHandler = nil
                Self.closeHandles(outRead, outWrite, errRead, errWrite)

                if let proc = runningProcess, proc.isRunning {
                    proc.terminate()
                }
                if let killItem = scheduledKillItem {
                    DispatchQueue.global(qos: .utility).asyncAfter(
                        deadline: .now() + 0.3,
                        execute: killItem
                    )
                }

                cont?.resume(
                    returning: AppleScriptExecutionResult(
                        output: nil,
                        stderr: Self.trimmedNonEmptyUTF8(snapshotStderr),
                        exitStatus: -1,
                        timedOut: timedOut
                    )
                )
            }

            private static func closeHandles(_ handles: FileHandle?...) {
                for handle in handles {
                    try? handle?.close()
                }
            }

            private static func trimmedNonEmptyUTF8(_ data: Data) -> String? {
                guard !data.isEmpty,
                      let raw = String(data: data, encoding: .utf8) else {
                    return nil
                }
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
        }

        let box = ExecutionBox()

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard box.setContinuation(continuation) else {
                    return
                }

                DispatchQueue.global(qos: dispatchQoS).async { [box] in
                    let process = Process()
                    let stdoutPipe = Pipe()
                    let stderrPipe = Pipe()

                    process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                    process.arguments = ["-e", script]
                    process.standardOutput = stdoutPipe
                    process.standardError = stderrPipe
                    process.standardInput = FileHandle.nullDevice
                    process.qualityOfService = qualityOfService

                    box.start(
                        process: process,
                        stdoutPipe: stdoutPipe,
                        stderrPipe: stderrPipe,
                        timeoutSeconds: clampedTimeout,
                        qos: dispatchQoS
                    )
                }
            }
        } onCancel: {
            box.abort(timedOut: false)
        }
    }
}

enum MediaParsing {
    static let fieldSeparator = "\u{1F}"

    static func parseDouble(_ raw: String?) -> Double {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return 0
        }
        if let value = Double(raw), value.isFinite {
            return value
        }
        let normalized = raw.replacingOccurrences(of: ",", with: ".")
        if let value = Double(normalized), value.isFinite {
            return value
        }
        return 0
    }

    static func formatPOSIXSeconds(_ seconds: TimeInterval) -> String {
        let clamped = max(0, seconds.isFinite ? seconds : 0)
        return String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), clamped)
    }

    static let maxDecodedArtworkBytes = 16 * 1024 * 1024

    static func decodeAppleScriptRawData(_ raw: String) -> Data? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("«data "), trimmed.hasSuffix("»") else {
            return nil
        }

        // UTF-8 byte lengths: "«data " = 7 bytes, "»" = 2 bytes, FourCC = 4 bytes.
        let utf8 = Array(trimmed.utf8)
        let prefixByteCount = 7
        let suffixByteCount = 2
        let fourCCByteCount = 4
        let hexStart = prefixByteCount + fourCCByteCount
        let hexEnd = utf8.count - suffixByteCount
        guard hexEnd > hexStart else { return nil }

        let hexCount = hexEnd - hexStart
        guard hexCount % 2 == 0 else { return nil }

        let decodedByteCount = hexCount / 2
        guard decodedByteCount > 0, decodedByteCount <= maxDecodedArtworkBytes else {
            return nil
        }

        var data = Data(count: decodedByteCount)
        let valid: Bool = data.withUnsafeMutableBytes { outBuffer in
            guard let outBase = outBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return false
            }
            var inIndex = hexStart
            var outIndex = 0
            while outIndex < decodedByteCount {
                guard let high = hexNibble(utf8[inIndex]),
                      let low = hexNibble(utf8[inIndex + 1]) else {
                    return false
                }
                outBase[outIndex] = (high << 4) | low
                inIndex += 2
                outIndex += 1
            }
            return true
        }

        return valid ? data : nil
    }

    @inline(__always)
    private static func hexNibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: return byte - 0x30       // '0'...'9'
        case 0x41...0x46: return byte - 0x41 + 10  // 'A'...'F'
        case 0x61...0x66: return byte - 0x61 + 10  // 'a'...'f'
        default: return nil
        }
    }
}

private final class DecodedImageCache: @unchecked Sendable {
    private let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 40
        cache.totalCostLimit = 16 * 1024 * 1024
        return cache
    }()

    func image(for data: Data, maxPixelSize: Int) -> NSImage? {
        guard !data.isEmpty else { return nil }
        let clampedSize = max(1, maxPixelSize)
        let digest = SHA256.hash(data: data)
        var keyString = String(clampedSize) + ":"
        keyString.reserveCapacity(72)
        for byte in digest {
            let hex = String(byte, radix: 16)
            if hex.count == 1 {
                keyString.append("0")
            }
            keyString.append(hex)
        }
        let key = keyString as NSString

        if let cached = cache.object(forKey: key) {
            return cached
        }

        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return nil
        }

        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: clampedSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            return nil
        }

        let image = NSImage(
            cgImage: cgImage,
            size: NSSize(width: cgImage.width, height: cgImage.height)
        )
        let cost = max(1, cgImage.bytesPerRow * cgImage.height)
        cache.setObject(image, forKey: key, cost: cost)
        return image
    }
}

private final class RawArtworkDataCache: @unchecked Sendable {
    private let cache: NSCache<NSURL, NSData> = {
        let cache = NSCache<NSURL, NSData>()
        cache.countLimit = 40
        cache.totalCostLimit = 20 * 1024 * 1024
        return cache
    }()

    func data(for url: URL) -> Data? {
        cache.object(forKey: url as NSURL) as Data?
    }

    func setData(_ data: Data, for url: URL) {
        cache.setObject(data as NSData, forKey: url as NSURL, cost: data.count)
    }
}

actor MediaArtworkCache {
    static let shared = MediaArtworkCache()

    private nonisolated let rawCache = RawArtworkDataCache()
    private nonisolated let decodedImages = DecodedImageCache()
    private var inFlightTasks: [URL: Task<Data?, Never>] = [:]

    func cachedData(for url: URL) -> Data? {
        rawCache.data(for: url)
    }

    nonisolated func cachedDataSync(for url: URL) -> Data? {
        rawCache.data(for: url)
    }

    nonisolated func decodedImage(for data: Data, maxPixelSize: Int) -> NSImage? {
        decodedImages.image(for: data, maxPixelSize: maxPixelSize)
    }

    func fetchData(from url: URL) async -> Data? {
        if let existing = rawCache.data(for: url) {
            return existing
        }

        if let existingTask = inFlightTasks[url] {
            return await existingTask.value
        }

        let task = Task<Data?, Never> {
            var request = URLRequest(url: url)
            request.timeoutInterval = 5.0
            request.cachePolicy = .returnCacheDataElseLoad

            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse,
                   !(200...299).contains(http.statusCode) {
                    return nil
                }
                guard !data.isEmpty, data.count <= 8 * 1024 * 1024 else {
                    return nil
                }
                return data
            } catch {
                return nil
            }
        }

        inFlightTasks[url] = task
        let data = await task.value
        inFlightTasks.removeValue(forKey: url)

        if let data = data {
            rawCache.setData(data, for: url)
        }
        return data
    }
}
