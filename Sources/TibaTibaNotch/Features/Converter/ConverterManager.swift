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
    private var runningTasks: [UUID: Task<Void, Never>] = [:]
    private var pendingQueue: [UUID] = []
    private var binaryStatusTask: Task<Void, Never>?
    private let processRegistry = ActiveProcessRegistry()

    public init(settingsStore: SettingsStore) {
        self.settingsStore = settingsStore
        self.selectedPreset = settingsStore.settings.defaultQualityPreset
        refreshBinaryStatuses()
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

        if let index = jobs.firstIndex(where: { $0.id == id }) {
            switch jobs[index].status {
            case .pending, .running:
                jobs[index].status = .cancelled
            case .completed, .failed, .cancelled:
                break
            }
        }

        updateConvertingState()
        drainQueue()
    }

    public func retryJob(_ id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        switch jobs[index].status {
        case .failed, .cancelled:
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
            drainQueue()
            return
        }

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
                            self.updateRunningProgress(id: jobID, progress: progress)
                        }
                    },
                    registerProcess: { process in
                        registry.set(process, for: jobID)
                    }
                )

                registry.set(nil, for: jobID)

                if Task.isCancelled {
                    self.finishJob(id: jobID, status: .cancelled, outputURL: nil)
                } else {
                    self.finishJob(id: jobID, status: .completed(finalURL), outputURL: finalURL)
                }
            } catch is CancellationError {
                registry.set(nil, for: jobID)
                self.finishJob(id: jobID, status: .cancelled, outputURL: nil)
            } catch let error as ConverterError {
                registry.set(nil, for: jobID)
                if case .cancelled = error {
                    self.finishJob(id: jobID, status: .cancelled, outputURL: nil)
                } else {
                    self.finishJob(
                        id: jobID,
                        status: .failed(error.errorDescription ?? error.localizedDescription),
                        outputURL: nil
                    )
                }
            } catch {
                registry.set(nil, for: jobID)
                self.finishJob(id: jobID, status: .failed(error.localizedDescription), outputURL: nil)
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
                customBinaryPaths: customBinaryPaths
            )
            onProgress(1.0)
            return extractedDir
        }

        // Archive compress action
        if job.targetFormat.category == .archive {
            onProgress(0.2)
            try await ArchiveConverterService.compress(
                inputURLs: [job.sourceURL],
                outputURL: outputURL,
                targetFormat: job.targetFormat,
                preset: job.preset,
                customBinaryPaths: customBinaryPaths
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
                customBinaryPaths: customBinaryPaths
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
                customBinaryPaths: customBinaryPaths
            )
            onProgress(1.0)
            return outputURL
        }

        throw ConverterError.unsupportedConversion(
            source: job.sourceFormat?.displayName ?? job.sourceURL.pathExtension.uppercased(),
            target: job.targetFormat.displayName
        )
    }

    private func updateRunningProgress(id: UUID, progress: Double) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        if case .running = jobs[index].status {
            let clamped = min(0.99, max(0.02, progress))
            jobs[index].status = .running(clamped)
        }
    }

    private func updateJob(id: UUID, status: ConversionStatus, outputURL: URL?) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[index].status = status
        jobs[index].outputURL = outputURL
    }

    private func finishJob(id: UUID, status: ConversionStatus, outputURL: URL?) {
        runningTasks.removeValue(forKey: id)
        if let index = jobs.firstIndex(where: { $0.id == id }) {
            // Do not overwrite explicit cancellation with a late error.
            if case .cancelled = jobs[index].status {
                // Already cancelled
            } else {
                jobs[index].status = status
                jobs[index].outputURL = outputURL
            }
        }
        updateConvertingState()
        drainQueue()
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
        if !fm.fileExists(atPath: candidate.path) {
            return candidate
        }

        var counter = 2
        while counter < 10_000 {
            let numberedName = fileExtension.isEmpty
                ? "\(stem) (\(counter))"
                : "\(stem) (\(counter)).\(fileExtension)"
            let numberedURL = directory.appendingPathComponent(numberedName, isDirectory: isDirectory)
            if !fm.fileExists(atPath: numberedURL.path) {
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
    private var processes: [UUID: Process] = [:]

    func set(_ process: Process?, for id: UUID) {
        lock.lock()
        if let process = process {
            processes[id] = process
        } else {
            processes.removeValue(forKey: id)
        }
        lock.unlock()
    }

    func terminate(for id: UUID) {
        lock.lock()
        let proc = processes.removeValue(forKey: id)
        lock.unlock()
        if let proc = proc, proc.isRunning {
            proc.terminate()
        }
    }
}
