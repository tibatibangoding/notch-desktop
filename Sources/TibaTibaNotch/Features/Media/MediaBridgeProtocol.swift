import Foundation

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
            private let lock = NSLock()
            private var hasResumed = false
            private var stdoutData = Data()
            private var stderrData = Data()
            private var process: Process?
            private var stdoutHandle: FileHandle?
            private var stderrHandle: FileHandle?
            private var continuation: CheckedContinuation<AppleScriptExecutionResult, Never>?
            private var timeoutWorkItem: DispatchWorkItem?

            func configure(
                process: Process,
                stdoutHandle: FileHandle,
                stderrHandle: FileHandle,
                continuation: CheckedContinuation<AppleScriptExecutionResult, Never>
            ) {
                lock.lock()
                self.process = process
                self.stdoutHandle = stdoutHandle
                self.stderrHandle = stderrHandle
                self.continuation = continuation
                lock.unlock()
            }

            func appendStdout(_ data: Data) {
                guard !data.isEmpty else { return }
                lock.lock()
                stdoutData.append(data)
                lock.unlock()
            }

            func appendStderr(_ data: Data) {
                guard !data.isEmpty else { return }
                lock.lock()
                stderrData.append(data)
                lock.unlock()
            }

            func setTimeoutWorkItem(_ workItem: DispatchWorkItem) {
                lock.lock()
                if hasResumed {
                    lock.unlock()
                    workItem.cancel()
                    return
                }
                timeoutWorkItem = workItem
                lock.unlock()
            }

            func finish(result: AppleScriptExecutionResult) {
                lock.lock()
                guard !hasResumed else {
                    lock.unlock()
                    return
                }
                hasResumed = true
                let cont = continuation
                continuation = nil
                let outHandle = stdoutHandle
                let errHandle = stderrHandle
                let workItem = timeoutWorkItem
                stdoutHandle = nil
                stderrHandle = nil
                process = nil
                timeoutWorkItem = nil
                lock.unlock()

                workItem?.cancel()
                outHandle?.readabilityHandler = nil
                errHandle?.readabilityHandler = nil
                cont?.resume(returning: result)
            }

            func finishFromTermination(exitStatus: Int32) {
                lock.lock()
                guard !hasResumed else {
                    lock.unlock()
                    return
                }
                hasResumed = true
                let outHandle = stdoutHandle
                let errHandle = stderrHandle
                let workItem = timeoutWorkItem
                stdoutHandle = nil
                stderrHandle = nil
                process = nil
                timeoutWorkItem = nil
                let cont = continuation
                continuation = nil
                var finalStdout = stdoutData
                var finalStderr = stderrData
                lock.unlock()

                workItem?.cancel()
                outHandle?.readabilityHandler = nil
                errHandle?.readabilityHandler = nil

                if let remainingOut = outHandle?.readDataToEndOfFile(), !remainingOut.isEmpty {
                    finalStdout.append(remainingOut)
                }
                if let remainingErr = errHandle?.readDataToEndOfFile(), !remainingErr.isEmpty {
                    finalStderr.append(remainingErr)
                }

                let trimmedOut = Self.trimmedNonEmptyUTF8(finalStdout)
                let trimmedErr = Self.trimmedNonEmptyUTF8(finalStderr)

                cont?.resume(
                    returning: AppleScriptExecutionResult(
                        output: trimmedOut,
                        stderr: trimmedErr,
                        exitStatus: exitStatus,
                        timedOut: false
                    )
                )
            }

            func abort(timedOut: Bool) {
                lock.lock()
                let runningProcess = process
                let workItem = timeoutWorkItem
                timeoutWorkItem = nil
                let shouldFinish = !hasResumed
                let snapshotStderr = stderrData
                lock.unlock()

                workItem?.cancel()
                if let runningProcess = runningProcess, runningProcess.isRunning {
                    runningProcess.terminate()
                }
                if shouldFinish {
                    finish(
                        result: AppleScriptExecutionResult(
                            output: nil,
                            stderr: Self.trimmedNonEmptyUTF8(snapshotStderr),
                            exitStatus: -1,
                            timedOut: timedOut
                        )
                    )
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
                DispatchQueue.global(qos: dispatchQoS).async { [box] in
                    if Task.isCancelled {
                        continuation.resume(
                            returning: AppleScriptExecutionResult(
                                output: nil,
                                stderr: nil,
                                exitStatus: -1,
                                timedOut: false
                            )
                        )
                        return
                    }

                    let process = Process()
                    let stdoutPipe = Pipe()
                    let stderrPipe = Pipe()

                    process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                    process.arguments = ["-e", script]
                    process.standardOutput = stdoutPipe
                    process.standardError = stderrPipe
                    process.standardInput = FileHandle.nullDevice
                    process.qualityOfService = qualityOfService

                    let stdoutHandle = stdoutPipe.fileHandleForReading
                    let stderrHandle = stderrPipe.fileHandleForReading

                    box.configure(
                        process: process,
                        stdoutHandle: stdoutHandle,
                        stderrHandle: stderrHandle,
                        continuation: continuation
                    )

                    stdoutHandle.readabilityHandler = { handle in
                        let chunk = handle.availableData
                        if !chunk.isEmpty {
                            box.appendStdout(chunk)
                        }
                    }

                    stderrHandle.readabilityHandler = { handle in
                        let chunk = handle.availableData
                        if !chunk.isEmpty {
                            box.appendStderr(chunk)
                        }
                    }

                    process.terminationHandler = { terminated in
                        box.finishFromTermination(exitStatus: terminated.terminationStatus)
                    }

                    let timeoutWorkItem = DispatchWorkItem { [weak box] in
                        box?.abort(timedOut: true)
                    }
                    box.setTimeoutWorkItem(timeoutWorkItem)
                    DispatchQueue.global(qos: dispatchQoS).asyncAfter(
                        deadline: .now() + clampedTimeout,
                        execute: timeoutWorkItem
                    )

                    do {
                        try process.run()
                    } catch {
                        let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
                        box.finish(
                            result: AppleScriptExecutionResult(
                                output: nil,
                                stderr: message.isEmpty ? nil : message,
                                exitStatus: -1,
                                timedOut: false
                            )
                        )
                    }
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

    static func decodeAppleScriptRawData(_ raw: String) -> Data? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("«data "), trimmed.hasSuffix("»") else {
            return nil
        }

        let start = trimmed.index(trimmed.startIndex, offsetBy: 6)
        let end = trimmed.index(before: trimmed.endIndex)
        let body = trimmed[start..<end]

        // Format is «data XXXX<hex bytes>» where XXXX is a 4-char FourCC (e.g. JPEG, PNGf, TIFF).
        guard body.count > 4 else { return nil }
        let hexStart = body.index(body.startIndex, offsetBy: 4)
        let hex = body[hexStart...]
        guard hex.count % 2 == 0 else { return nil }

        var data = Data(capacity: hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let nextIndex = hex.index(index, offsetBy: 2)
            let byteString = hex[index..<nextIndex]
            guard let byte = UInt8(byteString, radix: 16) else {
                return nil
            }
            data.append(byte)
            index = nextIndex
        }

        return data.isEmpty ? nil : data
    }
}

actor MediaArtworkCache {
    static let shared = MediaArtworkCache()

    private let cache: NSCache<NSURL, NSData> = {
        let cache = NSCache<NSURL, NSData>()
        cache.countLimit = 40
        cache.totalCostLimit = 20 * 1024 * 1024
        return cache
    }()

    func cachedData(for url: URL) -> Data? {
        cache.object(forKey: url as NSURL) as Data?
    }

    func fetchData(from url: URL) async -> Data? {
        if let existing = cache.object(forKey: url as NSURL) as Data? {
            return existing
        }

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
            cache.setObject(data as NSData, forKey: url as NSURL, cost: data.count)
            return data
        } catch {
            return nil
        }
    }
}
