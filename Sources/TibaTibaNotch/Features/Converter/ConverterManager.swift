import AppKit
import Combine
import Foundation

@MainActor
public final class ConverterManager: ObservableObject {
    @Published public private(set) var stagedURLs: [URL] = []
    @Published public private(set) var jobs: [ConversionJob] = []
    @Published public var selectedTargetFormat: FileFormat? = nil
    @Published public var selectedPreset: QualityPreset = .balanced
    @Published public private(set) var isConverting: Bool = false
    @Published public private(set) var availableTargets: [FileFormat] = []
    @Published public private(set) var binaryStatuses: [BinaryStatus] = []

    private let settingsStore: SettingsStore
    private let maxConcurrentJobs = 3
    private let maxFinishedJobs = 100
    private var runningTasks: [UUID: Task<Void, Never>] = [:]
    private var runningTaskTokens: [UUID: UUID] = [:]
    private var pendingQueue: [UUID] = []
    private var reservedOutputPaths: Set<String> = []
    private var jobOutputPaths: [UUID: String] = [:]
    private var lastProgressUpdates: [UUID: (value: Double, time: CFAbsoluteTime)] = [:]
    private var binaryStatusTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []
    private let processRegistry = ActiveProcessRegistry()

    public init(settingsStore: SettingsStore) {
        self.settingsStore = settingsStore
        self.selectedPreset = settingsStore.settings.defaultQualityPreset

        settingsStore.$settings
            .map(\.defaultQualityPreset)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] preset in
                self?.selectedPreset = preset
            }
            .store(in: &cancellables)

        refreshBinaryStatuses()
    }

    public func shutdown() {
        binaryStatusTask?.cancel()
        binaryStatusTask = nil
        cancellables.removeAll()

        let activeIDs = Set(runningTasks.keys).union(pendingQueue)
        pendingQueue.removeAll()

        processRegistry.terminateAll()
        for (_, task) in runningTasks {
            task.cancel()
        }
        runningTasks.removeAll()
        runningTaskTokens.removeAll()
        reservedOutputPaths.removeAll()
        jobOutputPaths.removeAll()
        lastProgressUpdates.removeAll()

        for id in activeIDs {
            if let index = jobs.firstIndex(where: { $0.id == id }) {
                switch jobs[index].status {
                case .pending, .running:
                    jobs[index].status = .cancelled
                case .completed, .failed, .cancelled:
                    break
                }
            }
        }

        updateConvertingState()
    }

    // MARK: - Staging

    public func stageFiles(_ urls: [URL]) {
        let fm = FileManager.default
        var updated = stagedURLs
        var seenPaths = Set(updated.map { $0.standardizedFileURL.path })

        for url in urls {
            let standardized = url.standardizedFileURL
            guard fm.fileExists(atPath: standardized.path),
                  seenPaths.insert(standardized.path).inserted else {
                continue
            }
            updated.append(standardized)
        }

        stagedURLs = updated
        recomputeAvailableTargets()
    }

    public func removeStagedFile(_ url: URL) {
        let targetPath = url.standardizedFileURL.path
        stagedURLs.removeAll { $0.standardizedFileURL.path == targetPath }
        recomputeAvailableTargets()
    }

    public func clearStaged() {
        stagedURLs.removeAll()
        availableTargets.removeAll()
        selectedTargetFormat = nil
    }

    // MARK: - Batch Conversion & Queue Management

    public func startBatchConversion() {
        guard !stagedURLs.isEmpty else { return }

        let urlsToProcess = stagedURLs
        let target = selectedTargetFormat ?? availableTargets.first
        guard let resolvedTarget = target else { return }
        let preset = selectedPreset

        clearStaged()
        enqueue(urls: urlsToProcess, targetFormat: resolvedTarget, preset: preset)
    }

    public func convertImmediately(
        _ urls: [URL],
        to targetFormat: FileFormat,
        preset: QualityPreset? = nil
    ) {
        let fm = FileManager.default
        let validURLs = urls
            .map { $0.standardizedFileURL }
            .filter { fm.fileExists(atPath: $0.path) }
        guard !validURLs.isEmpty else { return }

        enqueue(
            urls: validURLs,
            targetFormat: targetFormat,
            preset: preset ?? selectedPreset
        )
    }

    public func cancelJob(_ id: UUID) {
        pendingQueue.removeAll { $0 == id }
        processRegistry.terminate(for: id)
        runningTasks[id]?.cancel()
        runningTasks.removeValue(forKey: id)
        runningTaskTokens.removeValue(forKey: id)
        lastProgressUpdates.removeValue(forKey: id)
        if let reserved = jobOutputPaths.removeValue(forKey: id) {
            reservedOutputPaths.remove(reserved)
        }

        if let index = jobs.firstIndex(where: { $0.id == id }) {
            switch jobs[index].status {
            case .pending, .running:
                jobs[index].status = .cancelled
            case .completed, .failed, .cancelled:
                break
            }
        }

        trimFinishedJobsIfNeeded()
        updateConvertingState()
        drainQueue()
    }

    public func retryJob(_ id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        switch jobs[index].status {
        case .failed, .cancelled:
            lastProgressUpdates.removeValue(forKey: id)
            jobs[index].status = .pending
            jobs[index].outputURL = nil
            if !pendingQueue.contains(id) {
                pendingQueue.append(id)
            }
            drainQueue()
        case .pending, .running, .completed:
            break
        }
    }

    public func clearCompletedJobs() {
        jobs.removeAll { job in
            switch job.status {
            case .completed, .failed, .cancelled:
                return true
            case .pending, .running:
                return false
            }
        }
    }

    // MARK: - Output Actions

    public func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    public func copyFileToPasteboard(_ url: URL) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([url as NSURL])
    }

    public func refreshBinaryStatuses() {
        let customPaths = settingsStore.settings.customBinaryPaths
        binaryStatusTask?.cancel()
        binaryStatusTask = Task { @MainActor [weak self] in
            let statuses = await Task.detached(priority: .utility) {
                BinaryLocator.statuses(customPaths: customPaths)
            }.value
            guard !Task.isCancelled, let self = self else { return }
            self.binaryStatuses = statuses
        }
    }

    public func resolveOutputURL(
        for sourceURL: URL,
        targetFormat: FileFormat,
        isExtract: Bool
    ) throws -> URL {
        let fm = FileManager.default
        let baseDirectory: URL

        switch settingsStore.settings.converterOutputLocation {
        case .sameAsSource:
            baseDirectory = sourceURL.deletingLastPathComponent()
        case let .custom(rawPath):
            let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                baseDirectory = sourceURL.deletingLastPathComponent()
            } else {
                let expanded = NSString(string: trimmed).expandingTildeInPath
                baseDirectory = URL(fileURLWithPath: expanded, isDirectory: true)
            }
        }

        try fm.createDirectory(
            at: baseDirectory,
            withIntermediateDirectories: true,
            attributes: nil
        )

        let stem = stripSourceExtension(from: sourceURL)

        if isExtract {
            let folderName = stem.isEmpty ? "Extracted" : stem
            return uniqueURL(
                in: baseDirectory,
                stem: folderName,
                fileExtension: "",
                isDirectory: true
            )
        }

        let ext = targetFormat.fileExtension
        let fileStem = stem.isEmpty ? "converted" : stem
        return uniqueURL(
            in: baseDirectory,
            stem: fileStem,
            fileExtension: ext,
            isDirectory: false
        )
    }

    // MARK: - Internal Queue & Execution

    private func enqueue(urls: [URL], targetFormat: FileFormat, preset: QualityPreset) {
        let isExtract = (targetFormat.id == FormatRegistry.extractFormat.id)
        var newJobs: [ConversionJob] = []

        for url in urls {
            let sourceFormat = FormatRegistry.detectFormat(for: url)
            let job = ConversionJob(
                sourceURL: url,
                sourceFormat: sourceFormat,
                targetFormat: targetFormat,
                preset: preset,
                isExtractAction: isExtract,
                status: .pending
            )
            newJobs.append(job)
            pendingQueue.append(job.id)
        }

        // Insert newest jobs at the top for immediate visibility in the notch list.
        jobs.insert(contentsOf: newJobs, at: 0)
        drainQueue()
    }

    private func drainQueue() {
        while runningTasks.count < maxConcurrentJobs, !pendingQueue.isEmpty {
            let jobID = pendingQueue.removeFirst()
            guard let job = jobs.first(where: { $0.id == jobID }) else { continue }
            guard job.status == .pending else { continue }
            startJob(job)
        }
        updateConvertingState()
    }

    private func startJob(_ job: ConversionJob) {
        let jobID = job.id
        let taskToken = UUID()
        let customPaths = settingsStore.settings.customBinaryPaths
        let outputURL: URL

        do {
            outputURL = try resolveOutputURL(
                for: job.sourceURL,
                targetFormat: job.targetFormat,
                isExtract: job.isExtractAction
            )
        } catch {
            updateJob(id: jobID, status: .failed(error.localizedDescription), outputURL: nil)
            trimFinishedJobsIfNeeded()
            drainQueue()
            return
        }

        let normalizedOutputPath = outputURL.standardizedFileURL.path
        reservedOutputPaths.insert(normalizedOutputPath)
        jobOutputPaths[jobID] = normalizedOutputPath
        runningTaskTokens[jobID] = taskToken
        lastProgressUpdates.removeValue(forKey: jobID)

        updateJob(id: jobID, status: .running(0.05), outputURL: nil)

        let registry = self.processRegistry
        let task = Task { [weak self] in
            guard let self = self else { return }

            do {
                let finalURL = try await Self.executeJob(
                    job,
                    outputURL: outputURL,
                    customBinaryPaths: customPaths,
                    onProgress: { [weak self] progress in
                        Task { @MainActor [weak self] in
                            guard let self = self else { return }
                            self.updateRunningProgress(id: jobID, token: taskToken, progress: progress)
                        }
                    },
                    registerProcess: { process in
                        registry.set(process, for: jobID, token: taskToken)
                    }
                )

                registry.set(nil, for: jobID, token: taskToken)

                if Task.isCancelled {
                    self.finishJob(id: jobID, token: taskToken, status: .cancelled, outputURL: nil)
                } else {
                    self.finishJob(id: jobID, token: taskToken, status: .completed(finalURL), outputURL: finalURL)
                }
            } catch is CancellationError {
                registry.set(nil, for: jobID, token: taskToken)
                self.finishJob(id: jobID, token: taskToken, status: .cancelled, outputURL: nil)
            } catch let error as ConverterError {
                registry.set(nil, for: jobID, token: taskToken)
                if case .cancelled = error {
                    self.finishJob(id: jobID, token: taskToken, status: .cancelled, outputURL: nil)
                } else {
                    self.finishJob(
                        id: jobID,
                        token: taskToken,
                        status: .failed(error.errorDescription ?? error.localizedDescription),
                        outputURL: nil
                    )
                }
            } catch {
                registry.set(nil, for: jobID, token: taskToken)
                self.finishJob(id: jobID, token: taskToken, status: .failed(error.localizedDescription), outputURL: nil)
            }
        }

        runningTasks[jobID] = task
        updateConvertingState()
    }

    private nonisolated static func executeJob(
        _ job: ConversionJob,
        outputURL: URL,
        customBinaryPaths: [String: String],
        onProgress: @escaping @Sendable (Double) -> Void,
        registerProcess: @escaping @Sendable (Process?) -> Void
    ) async throws -> URL {
        try Task.checkCancellation()

        // Archive extract action
        if job.isExtractAction || job.targetFormat.id == FormatRegistry.extractFormat.id {
            onProgress(0.2)
            let extractedDir = try await ArchiveConverterService.extract(
                archiveURL: job.sourceURL,
                outputDirectory: outputURL,
                sourceFormat: job.sourceFormat,
                customBinaryPaths: customBinaryPaths,
                registerProcess: registerProcess
            )
            onProgress(1.0)
            return extractedDir
        }

        // Archive-to-different-archive conversion: extract to temp dir and re-compress contents
        // instead of double-wrapping the source archive.
        if job.targetFormat.category == .archive {
            let sourceCategory = job.sourceFormat?.category
            if sourceCategory == .archive, job.sourceFormat?.id != job.targetFormat.id {
                let fm = FileManager.default
                let tempExtractDir = fm.temporaryDirectory
                    .appendingPathComponent("TibaTibaNotch-Recompress-\(UUID().uuidString)", isDirectory: true)
                defer { try? fm.removeItem(at: tempExtractDir) }

                onProgress(0.15)
                _ = try await ArchiveConverterService.extract(
                    archiveURL: job.sourceURL,
                    outputDirectory: tempExtractDir,
                    sourceFormat: job.sourceFormat,
                    customBinaryPaths: customBinaryPaths,
                    registerProcess: registerProcess
                )

                try Task.checkCancellation()
                let contents = try fm.contentsOfDirectory(
                    at: tempExtractDir,
                    includingPropertiesForKeys: nil,
                    options: []
                )
                guard !contents.isEmpty else {
                    throw ConverterError.invalidInput("Archive is empty and cannot be re-compressed.")
                }

                onProgress(0.55)
                try await ArchiveConverterService.compress(
                    inputURLs: contents,
                    outputURL: outputURL,
                    targetFormat: job.targetFormat,
                    preset: job.preset,
                    customBinaryPaths: customBinaryPaths,
                    registerProcess: registerProcess
                )
                onProgress(1.0)
                return outputURL
            }

            onProgress(0.2)
            try await ArchiveConverterService.compress(
                inputURLs: [job.sourceURL],
                outputURL: outputURL,
                targetFormat: job.targetFormat,
                preset: job.preset,
                customBinaryPaths: customBinaryPaths,
                registerProcess: registerProcess
            )
            onProgress(1.0)
            return outputURL
        }

        let sourceCategory = job.sourceFormat?.category

        // Video or Audio conversion / extraction via ffmpeg
        if sourceCategory == .video || sourceCategory == .audio
            || job.targetFormat.category == .video || job.targetFormat.category == .audio {
            try await MediaFileConverterService.convert(
                inputURL: job.sourceURL,
                outputURL: outputURL,
                sourceFormat: job.sourceFormat,
                targetFormat: job.targetFormat,
                preset: job.preset,
                customBinaryPaths: customBinaryPaths,
                onProgress: onProgress,
                registerProcess: registerProcess
            )
            return outputURL
        }

        // Image conversion (including Image -> PDF)
        if sourceCategory == .image {
            onProgress(0.25)
            try await ImageConverterService.convert(
                inputURL: job.sourceURL,
                outputURL: outputURL,
                sourceFormat: job.sourceFormat,
                targetFormat: job.targetFormat,
                preset: job.preset,
                customBinaryPaths: customBinaryPaths,
                registerProcess: registerProcess
            )
            onProgress(1.0)
            return outputURL
        }

        // Document conversion
        if sourceCategory == .document || job.targetFormat.category == .document {
            onProgress(0.25)
            try await DocumentConverterService.convert(
                inputURL: job.sourceURL,
                outputURL: outputURL,
                sourceFormat: job.sourceFormat,
                targetFormat: job.targetFormat,
                customBinaryPaths: customBinaryPaths,
                registerProcess: registerProcess
            )
            onProgress(1.0)
            return outputURL
        }

        throw ConverterError.unsupportedConversion(
            source: job.sourceFormat?.displayName ?? job.sourceURL.pathExtension.uppercased(),
            target: job.targetFormat.displayName
        )
    }

    private func updateRunningProgress(id: UUID, token: UUID, progress: Double) {
        guard runningTaskTokens[id] == token else { return }
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        guard case .running = jobs[index].status else { return }

        let clamped = progress >= 1.0 ? 1.0 : min(0.99, max(0.02, progress))
        let now = CFAbsoluteTimeGetCurrent()
        if let last = lastProgressUpdates[id], clamped < 1.0 {
            let delta = abs(clamped - last.value)
            let elapsed = now - last.time
            if delta < 0.01 && elapsed < 0.066 {
                return
            }
        }

        lastProgressUpdates[id] = (value: clamped, time: now)
        jobs[index].status = .running(clamped >= 1.0 ? 0.99 : clamped)
    }

    private func updateJob(id: UUID, status: ConversionStatus, outputURL: URL?) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[index].status = status
        jobs[index].outputURL = outputURL
    }

    private func finishJob(id: UUID, token: UUID, status: ConversionStatus, outputURL: URL?) {
        // Ignore stale completions/errors from cancelled tasks superseded by a retry.
        guard runningTaskTokens[id] == token else { return }

        runningTaskTokens.removeValue(forKey: id)
        runningTasks.removeValue(forKey: id)
        lastProgressUpdates.removeValue(forKey: id)
        if let reserved = jobOutputPaths.removeValue(forKey: id) {
            reservedOutputPaths.remove(reserved)
        }

        if let index = jobs.firstIndex(where: { $0.id == id }) {
            // Do not overwrite explicit cancellation with a late error.
            if case .cancelled = jobs[index].status {
                // Already cancelled
            } else {
                jobs[index].status = status
                jobs[index].outputURL = outputURL
            }
        }
        trimFinishedJobsIfNeeded()
        updateConvertingState()
        drainQueue()
    }

    private func trimFinishedJobsIfNeeded() {
        var finishedCount = 0
        for job in jobs {
            switch job.status {
            case .completed, .failed, .cancelled:
                finishedCount += 1
            case .pending, .running:
                break
            }
        }

        guard finishedCount > maxFinishedJobs else { return }
        var toRemove = finishedCount - maxFinishedJobs
        var idx = jobs.count - 1
        while idx >= 0 && toRemove > 0 {
            switch jobs[idx].status {
            case .completed, .failed, .cancelled:
                jobs.remove(at: idx)
                toRemove -= 1
            case .pending, .running:
                break
            }
            idx -= 1
        }
    }

    private func updateConvertingState() {
        isConverting = !runningTasks.isEmpty || !pendingQueue.isEmpty
    }

    // MARK: - Helpers

    private func recomputeAvailableTargets() {
        guard !stagedURLs.isEmpty else {
            availableTargets = []
            selectedTargetFormat = nil
            return
        }

        let detected = stagedURLs.map { FormatRegistry.detectFormat(for: $0) }
        let firstFormat = detected.first ?? nil
        let categories = Set(detected.compactMap { $0?.category })

        var targets: [FileFormat]
        if categories.count == 1, let category = categories.first {
            // Homogeneous category: start from first file's targets,
            // and if multiple distinct source formats exist in the same category, ensure valid shared targets.
            let uniqueIDs = Set(detected.compactMap { $0?.id })
            if uniqueIDs.count == 1 {
                targets = FormatRegistry.targetFormats(for: firstFormat)
            } else if category == .archive {
                targets = [FormatRegistry.extractFormat, FormatRegistry.zip, FormatRegistry.tarGz, FormatRegistry.sevenZ]
            } else {
                var merged: [FileFormat] = []
                var seen: Set<String> = []
                for format in detected {
                    for candidate in FormatRegistry.targetFormats(for: format) {
                        if seen.insert(candidate.id).inserted {
                            merged.append(candidate)
                        }
                    }
                }
                targets = merged
            }
        } else {
            // Mixed categories: always offer archive compression targets alongside detected union.
            targets = [FormatRegistry.zip, FormatRegistry.tarGz, FormatRegistry.sevenZ]
        }

        availableTargets = targets

        if let current = selectedTargetFormat, targets.contains(where: { $0.id == current.id }) {
            return
        }
        if categories.count == 1, let defaultTarget = FormatRegistry.defaultTarget(for: firstFormat),
           targets.contains(where: { $0.id == defaultTarget.id }) {
            selectedTargetFormat = defaultTarget
        } else {
            selectedTargetFormat = targets.first
        }
    }

    private func stripSourceExtension(from url: URL) -> String {
        let name = url.lastPathComponent
        let lower = name.lowercased()
        if lower.hasSuffix(".tar.gz") {
            return String(name.dropLast(".tar.gz".count))
        }
        return url.deletingPathExtension().lastPathComponent
    }

    private func uniqueURL(
        in directory: URL,
        stem: String,
        fileExtension: String,
        isDirectory: Bool
    ) -> URL {
        let fm = FileManager.default
        let baseName = fileExtension.isEmpty ? stem : "\(stem).\(fileExtension)"
        let candidate = directory.appendingPathComponent(baseName, isDirectory: isDirectory)
        let candidatePath = candidate.standardizedFileURL.path
        if !fm.fileExists(atPath: candidate.path) && !reservedOutputPaths.contains(candidatePath) {
            return candidate
        }

        var counter = 2
        while counter < 10_000 {
            let numberedName = fileExtension.isEmpty
                ? "\(stem) (\(counter))"
                : "\(stem) (\(counter)).\(fileExtension)"
            let numberedURL = directory.appendingPathComponent(numberedName, isDirectory: isDirectory)
            let numberedPath = numberedURL.standardizedFileURL.path
            if !fm.fileExists(atPath: numberedURL.path) && !reservedOutputPaths.contains(numberedPath) {
                return numberedURL
            }
            counter += 1
        }
        return directory.appendingPathComponent(
            fileExtension.isEmpty ? "\(stem)-\(UUID().uuidString.prefix(6))" : "\(stem)-\(UUID().uuidString.prefix(6)).\(fileExtension)",
            isDirectory: isDirectory
        )
    }
}

private final class ActiveProcessRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var processes: [UUID: (token: UUID, process: Process)] = [:]

    func set(_ process: Process?, for id: UUID, token: UUID) {
        lock.lock()
        if let process = process {
            processes[id] = (token: token, process: process)
        } else if processes[id]?.token == token {
            processes.removeValue(forKey: id)
        }
        lock.unlock()
    }

    func terminate(for id: UUID) {
        lock.lock()
        let entry = processes.removeValue(forKey: id)
        lock.unlock()
        if let proc = entry?.process, proc.isRunning {
            proc.terminate()
        }
    }

    func terminateAll() {
        lock.lock()
        let all = Array(processes.values.map(\.process))
        processes.removeAll()
        lock.unlock()
        for proc in all where proc.isRunning {
            proc.terminate()
        }
    }
}
