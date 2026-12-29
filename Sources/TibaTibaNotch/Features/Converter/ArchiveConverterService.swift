import Foundation

public enum ArchiveConverterService {
    private static let maxExtractedBytes: Int64 = 4 * 1024 * 1024 * 1024 // 4 GB

    public static func compress(
        inputURLs: [URL],
        outputURL: URL,
        targetFormat: FileFormat,
        preset: QualityPreset,
        customBinaryPaths: [String: String],
        registerProcess: (@Sendable (Process?) -> Void)? = nil
    ) async throws {
        try Task.checkCancellation()

        guard !inputURLs.isEmpty else {
            throw ConverterError.invalidInput("No input files provided for archiving.")
        }

        let fm = FileManager.default
        let normalizedInputPaths = Set(inputURLs.map { $0.standardizedFileURL.path })
        for url in inputURLs {
            guard fm.fileExists(atPath: url.path) else {
                throw ConverterError.inputFileNotFound(url)
            }
        }

        try fm.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: nil
        )

        if fm.fileExists(atPath: outputURL.path) {
            try fm.removeItem(at: outputURL)
        }

        var succeeded = false
        defer {
            if !succeeded && !normalizedInputPaths.contains(outputURL.standardizedFileURL.path) {
                try? fm.removeItem(at: outputURL)
            }
        }

        // Determine working directory and relative item names.
        // If inputs live in multiple directories, stage them in a temp directory using
        // hardlinks (falling back to copy) so tar -czf never needs -h symlink dereferencing.
        let uniqueParents = Set(inputURLs.map { $0.deletingLastPathComponent().standardizedFileURL.path })
        var tempStageDir: URL?
        defer {
            if let stageDir = tempStageDir {
                try? fm.removeItem(at: stageDir)
            }
        }

        let workingDir: URL
        let itemNames: [String]

        if uniqueParents.count == 1 {
            workingDir = inputURLs[0].deletingLastPathComponent()
            itemNames = inputURLs.map { $0.lastPathComponent }
        } else {
            let stageDir = fm.temporaryDirectory
                .appendingPathComponent("TibaTibaNotch-Archive-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: stageDir, withIntermediateDirectories: true, attributes: nil)
            tempStageDir = stageDir

            var names: [String] = []
            var usedNames: Set<String> = []
            for url in inputURLs {
                let candidate = uniqueEntryName(for: url.lastPathComponent, used: &usedNames)
                let stagedURL = stageDir.appendingPathComponent(candidate)
                do {
                    try fm.linkItem(at: url, to: stagedURL)
                } catch {
                    try fm.copyItem(at: url, to: stagedURL)
                }
                names.append(candidate)
            }
            workingDir = stageDir
            itemNames = names
        }

        switch targetFormat.id {
        case "zip":
            guard let zipPath = BinaryLocator.locate("zip", customPaths: customBinaryPaths) else {
                throw ConverterError.binaryMissing(
                    name: "zip",
                    hint: BinaryLocator.installHint(for: "zip")
                )
            }
            let levelFlag: String
            switch preset {
            case .lossless:
                levelFlag = "-9"
            case .balanced:
                levelFlag = "-6"
            case .webOptimized:
                levelFlag = "-9"
            }
            var args = [levelFlag, "-r", "-q", outputURL.path, "--"]
            args.append(contentsOf: itemNames.map { "./\($0)" })
            let result = try await ConverterProcessRunner.run(
                executablePath: zipPath,
                arguments: args,
                currentDirectoryURL: workingDir,
                registerProcess: registerProcess
            )
            if result.exitCode != 0 {
                throw ConverterError.processFailed(
                    tool: "zip",
                    exitCode: result.exitCode,
                    stderr: result.stderr.isEmpty ? result.stdout : result.stderr
                )
            }

        case "tar_gz":
            guard let tarPath = BinaryLocator.locate("tar", customPaths: customBinaryPaths) else {
                throw ConverterError.binaryMissing(
                    name: "tar",
                    hint: BinaryLocator.installHint(for: "tar")
                )
            }
            var args = ["-czf", outputURL.path, "--"]
            args.append(contentsOf: itemNames.map { "./\($0)" })
            let result = try await ConverterProcessRunner.run(
                executablePath: tarPath,
                arguments: args,
                currentDirectoryURL: workingDir,
                registerProcess: registerProcess
            )
            if result.exitCode != 0 {
                throw ConverterError.processFailed(
                    tool: "tar",
                    exitCode: result.exitCode,
                    stderr: result.stderr.isEmpty ? result.stdout : result.stderr
                )
            }

        case "7z":
            guard let sevenZPath = BinaryLocator.locate("7zz", customPaths: customBinaryPaths) else {
                throw ConverterError.binaryMissing(
                    name: "7zz",
                    hint: BinaryLocator.installHint(for: "7zz")
                )
            }
            let levelArg: String
            switch preset {
            case .lossless:
                levelArg = "-mx=9"
            case .balanced:
                levelArg = "-mx=5"
            case .webOptimized:
                levelArg = "-mx=9"
            }
            var args = ["a", levelArg, "-y", "-spd", "--", outputURL.path]
            args.append(contentsOf: itemNames)
            let result = try await ConverterProcessRunner.run(
                executablePath: sevenZPath,
                arguments: args,
                currentDirectoryURL: workingDir,
                registerProcess: registerProcess
            )
            if result.exitCode != 0 {
                throw ConverterError.processFailed(
                    tool: "7zz",
                    exitCode: result.exitCode,
                    stderr: result.stderr.isEmpty ? result.stdout : result.stderr
                )
            }

        default:
            throw ConverterError.unsupportedConversion(
                source: "files",
                target: targetFormat.displayName
            )
        }

        succeeded = true
    }

    public static func extract(
        archiveURL: URL,
        outputDirectory: URL,
        sourceFormat: FileFormat?,
        customBinaryPaths: [String: String],
        registerProcess: (@Sendable (Process?) -> Void)? = nil
    ) async throws -> URL {
        try Task.checkCancellation()

        let fm = FileManager.default
        guard fm.fileExists(atPath: archiveURL.path) else {
            throw ConverterError.inputFileNotFound(archiveURL)
        }

        let detected = sourceFormat ?? FormatRegistry.detectFormat(for: archiveURL)
        guard let format = detected else {
            throw ConverterError.unsupportedConversion(
                source: archiveURL.pathExtension.uppercased(),
                target: "Extract"
            )
        }

        let parentDir = outputDirectory.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true, attributes: nil)

        let stagingDir = parentDir
            .appendingPathComponent(".TibaTibaNotch-Extract-\(UUID().uuidString)", isDirectory: true)
        let outputExistedBefore = fm.fileExists(atPath: outputDirectory.path)
        var succeeded = false
        var movedEntries: [URL] = []

        defer {
            try? fm.removeItem(at: stagingDir)
            if !succeeded {
                if !outputExistedBefore {
                    try? fm.removeItem(at: outputDirectory)
                } else {
                    for moved in movedEntries {
                        try? fm.removeItem(at: moved)
                    }
                }
            }
        }

        switch format.id {
        case "zip":
            guard let unzipPath = BinaryLocator.locate("unzip", customPaths: customBinaryPaths) else {
                throw ConverterError.binaryMissing(
                    name: "unzip",
                    hint: BinaryLocator.installHint(for: "unzip")
                )
            }
            try await inspectZipArchive(
                unzipPath: unzipPath,
                archiveURL: archiveURL,
                registerProcess: registerProcess
            )
            try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true, attributes: nil)

            let result = try await ConverterProcessRunner.run(
                executablePath: unzipPath,
                arguments: ["-o", "-q", "--", archiveURL.path, "-d", stagingDir.path],
                registerProcess: registerProcess
            )
            // unzip exits with 1 for warnings (non-fatal) in some archives; >=2 is failure.
            if result.exitCode >= 2 {
                throw ConverterError.processFailed(
                    tool: "unzip",
                    exitCode: result.exitCode,
                    stderr: result.stderr.isEmpty ? result.stdout : result.stderr
                )
            }

        case "tar_gz":
            guard let tarPath = BinaryLocator.locate("tar", customPaths: customBinaryPaths) else {
                throw ConverterError.binaryMissing(
                    name: "tar",
                    hint: BinaryLocator.installHint(for: "tar")
                )
            }
            try await inspectTarArchive(
                tarPath: tarPath,
                archiveURL: archiveURL,
                registerProcess: registerProcess
            )
            try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true, attributes: nil)

            let result = try await ConverterProcessRunner.run(
                executablePath: tarPath,
                arguments: ["-xzf", archiveURL.path, "-C", stagingDir.path],
                registerProcess: registerProcess
            )
            if result.exitCode != 0 {
                throw ConverterError.processFailed(
                    tool: "tar",
                    exitCode: result.exitCode,
                    stderr: result.stderr.isEmpty ? result.stdout : result.stderr
                )
            }

        case "7z":
            guard let sevenZPath = BinaryLocator.locate("7zz", customPaths: customBinaryPaths) else {
                throw ConverterError.binaryMissing(
                    name: "7zz",
                    hint: BinaryLocator.installHint(for: "7zz")
                )
            }
            try await inspectSevenZArchive(
                sevenZPath: sevenZPath,
                archiveURL: archiveURL,
                registerProcess: registerProcess
            )
            try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true, attributes: nil)

            let result = try await ConverterProcessRunner.run(
                executablePath: sevenZPath,
                arguments: ["x", "-y", "-o\(stagingDir.path)", "--", archiveURL.path],
                registerProcess: registerProcess
            )
            if result.exitCode != 0 {
                throw ConverterError.processFailed(
                    tool: "7zz",
                    exitCode: result.exitCode,
                    stderr: result.stderr.isEmpty ? result.stdout : result.stderr
                )
            }

        default:
            throw ConverterError.unsupportedConversion(
                source: format.displayName,
                target: "Extract"
            )
        }

        try Task.checkCancellation()
        try validateExtractedTree(at: stagingDir, fileManager: fm)

        if !outputExistedBefore {
            try fm.moveItem(at: stagingDir, to: outputDirectory)
        } else {
            let existingChildren = (try? fm.contentsOfDirectory(atPath: outputDirectory.path)) ?? []
            if existingChildren.isEmpty {
                try fm.removeItem(at: outputDirectory)
                try fm.moveItem(at: stagingDir, to: outputDirectory)
            } else {
                let stagedChildren = try fm.contentsOfDirectory(at: stagingDir, includingPropertiesForKeys: nil)
                for child in stagedChildren {
                    let dest = outputDirectory.appendingPathComponent(child.lastPathComponent)
                    if fm.fileExists(atPath: dest.path) {
                        try fm.removeItem(at: dest)
                    }
                    try fm.moveItem(at: child, to: dest)
                    movedEntries.append(dest)
                }
            }
        }

        succeeded = true
        return outputDirectory
    }

    // MARK: - Archive Pre-Inspection & Safety Validation

    private static func inspectZipArchive(
        unzipPath: String,
        archiveURL: URL,
        registerProcess: (@Sendable (Process?) -> Void)?
    ) async throws {
        let namesResult = try await ConverterProcessRunner.run(
            executablePath: unzipPath,
            arguments: ["-Z1", "--", archiveURL.path],
            registerProcess: registerProcess
        )
        if namesResult.exitCode >= 2 {
            throw ConverterError.processFailed(
                tool: "unzip",
                exitCode: namesResult.exitCode,
                stderr: namesResult.stderr.isEmpty ? namesResult.stdout : namesResult.stderr
            )
        }

        for rawLine in namesResult.stdout.components(separatedBy: .newlines) {
            let entry = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            if entry.isEmpty { continue }
            try validateArchiveEntryPath(entry)
        }

        let verboseResult = try await ConverterProcessRunner.run(
            executablePath: unzipPath,
            arguments: ["-Z", "-v", "--", archiveURL.path],
            registerProcess: registerProcess
        )
        if verboseResult.exitCode >= 2 {
            throw ConverterError.processFailed(
                tool: "unzip",
                exitCode: verboseResult.exitCode,
                stderr: verboseResult.stderr.isEmpty ? verboseResult.stdout : verboseResult.stderr
            )
        }

        var totalBytes: Int64 = 0
        for line in verboseResult.stdout.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("uncompressed size:") {
                let digits = trimmed
                    .dropFirst("uncompressed size:".count)
                    .trimmingCharacters(in: .whitespaces)
                    .split(separator: " ")
                    .first
                    .flatMap { Int64($0) }
                if let size = digits, size > 0 {
                    totalBytes = totalBytes.addingReportingOverflow(size).partialValue
                    if totalBytes > maxExtractedBytes || totalBytes < 0 {
                        throw ConverterError.invalidInput("Archive uncompressed size exceeds the 4 GB safety limit.")
                    }
                }
            }
        }

        // Also parse summary line ("N files, M bytes uncompressed, ...")
        if let summaryMatch = verboseResult.stdout.range(
            of: #"\d+\s+bytes\s+uncompressed"#,
            options: [.regularExpression, .caseInsensitive]
        ) {
            let snippet = verboseResult.stdout[summaryMatch]
            if let numToken = snippet.split(whereSeparator: { $0.isWhitespace }).first,
               let declaredTotal = Int64(numToken),
               declaredTotal > maxExtractedBytes {
                throw ConverterError.invalidInput("Archive uncompressed size exceeds the 4 GB safety limit.")
            }
        }
    }

    private static func inspectTarArchive(
        tarPath: String,
        archiveURL: URL,
        registerProcess: (@Sendable (Process?) -> Void)?
    ) async throws {
        let result = try await ConverterProcessRunner.run(
            executablePath: tarPath,
            arguments: ["-tvzf", archiveURL.path],
            registerProcess: registerProcess
        )
        if result.exitCode != 0 {
            throw ConverterError.processFailed(
                tool: "tar",
                exitCode: result.exitCode,
                stderr: result.stderr.isEmpty ? result.stdout : result.stderr
            )
        }

        var totalBytes: Int64 = 0
        for rawLine in result.stdout.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            if line.isEmpty { continue }

            let parts = line.split(whereSeparator: { $0.isWhitespace })
            guard let mode = parts.first, let typeChar = mode.first else { continue }

            if typeChar == "c" || typeChar == "b" || typeChar == "p" || typeChar == "s" {
                throw ConverterError.invalidInput("Archive contains unsupported special file entry.")
            }

            // bsdtar -tvzf format: mode links owner group size month day time_or_year path [-> target | link to target]
            if parts.count >= 5, let size = Int64(parts[4]), size > 0 {
                totalBytes = totalBytes.addingReportingOverflow(size).partialValue
                if totalBytes > maxExtractedBytes || totalBytes < 0 {
                    throw ConverterError.invalidInput("Archive uncompressed size exceeds the 4 GB safety limit.")
                }
            }

            guard parts.count >= 9 else { continue }
            let pathStartRange = findTarEntryPathStart(in: line)
            guard let start = pathStartRange else { continue }
            let remainder = String(line[start...])

            if typeChar == "l", let arrowRange = remainder.range(of: " -> ") {
                let entryPath = String(remainder[..<arrowRange.lowerBound])
                let target = String(remainder[arrowRange.upperBound...])
                try validateArchiveEntryPath(entryPath)
                try validateLinkTarget(target, relativeToEntry: entryPath, isHardlink: false)
            } else if typeChar == "h", let linkRange = remainder.range(of: " link to ") {
                let entryPath = String(remainder[..<linkRange.lowerBound])
                let target = String(remainder[linkRange.upperBound...])
                try validateArchiveEntryPath(entryPath)
                try validateLinkTarget(target, relativeToEntry: entryPath, isHardlink: true)
            } else {
                try validateArchiveEntryPath(remainder)
            }
        }
    }

    private static func inspectSevenZArchive(
        sevenZPath: String,
        archiveURL: URL,
        registerProcess: (@Sendable (Process?) -> Void)?
    ) async throws {
        let result = try await ConverterProcessRunner.run(
            executablePath: sevenZPath,
            arguments: ["l", "-slt", "--", archiveURL.path],
            registerProcess: registerProcess
        )
        if result.exitCode != 0 {
            throw ConverterError.processFailed(
                tool: "7zz",
                exitCode: result.exitCode,
                stderr: result.stderr.isEmpty ? result.stdout : result.stderr
            )
        }

        let lines = result.stdout.components(separatedBy: .newlines)
        var inEntries = false
        var totalBytes: Int64 = 0
        var currentPath: String?
        var currentSize: Int64 = 0
        var currentSymlink: String?
        var currentHardlink: String?

        func flushEntry() throws {
            guard let path = currentPath, !path.isEmpty else {
                currentPath = nil
                currentSize = 0
                currentSymlink = nil
                currentHardlink = nil
                return
            }

            try validateArchiveEntryPath(path)
            if currentSize > 0 {
                totalBytes = totalBytes.addingReportingOverflow(currentSize).partialValue
                if totalBytes > maxExtractedBytes || totalBytes < 0 {
                    throw ConverterError.invalidInput("Archive uncompressed size exceeds the 4 GB safety limit.")
                }
            }
            if let symlink = currentSymlink, !symlink.isEmpty {
                try validateLinkTarget(symlink, relativeToEntry: path, isHardlink: false)
            }
            if let hardlink = currentHardlink, !hardlink.isEmpty {
                try validateLinkTarget(hardlink, relativeToEntry: path, isHardlink: true)
            }

            currentPath = nil
            currentSize = 0
            currentSymlink = nil
            currentHardlink = nil
        }

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            if !inEntries {
                if line.hasPrefix("----------") {
                    inEntries = true
                }
                continue
            }

            if line.isEmpty {
                try flushEntry()
                continue
            }

            if line.hasPrefix("Path = ") {
                currentPath = String(line.dropFirst("Path = ".count))
            } else if line.hasPrefix("Size = ") {
                currentSize = Int64(line.dropFirst("Size = ".count).trimmingCharacters(in: .whitespaces)) ?? 0
            } else if line.hasPrefix("Symbolic Link = ") {
                currentSymlink = String(line.dropFirst("Symbolic Link = ".count))
            } else if line.hasPrefix("Hard Link = ") {
                currentHardlink = String(line.dropFirst("Hard Link = ".count))
            }
        }
        try flushEntry()
    }

    private static func findTarEntryPathStart(in line: String) -> String.Index? {
        var idx = line.startIndex
        var tokenCount = 0
        var inWhitespace = true

        while idx < line.endIndex {
            let ch = line[idx]
            if ch.isWhitespace {
                inWhitespace = true
            } else if inWhitespace {
                tokenCount += 1
                inWhitespace = false
                if tokenCount == 9 {
                    return idx
                }
            }
            idx = line.index(after: idx)
        }
        return nil
    }

    private static func validateArchiveEntryPath(_ path: String) throws {
        if path.contains("\0") {
            throw ConverterError.invalidInput("Archive contains an invalid entry path.")
        }
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        if normalized.hasPrefix("/") {
            throw ConverterError.invalidInput("Archive contains an absolute path entry (\(path)) and was rejected for safety.")
        }
        let components = normalized.split(separator: "/", omittingEmptySubsequences: false)
        if components.contains("..") {
            throw ConverterError.invalidInput("Archive contains a path traversal entry (\(path)) and was rejected for safety.")
        }
    }

    private static func validateLinkTarget(_ target: String, relativeToEntry entryPath: String, isHardlink: Bool) throws {
        let normalizedTarget = target.replacingOccurrences(of: "\\", with: "/")
        if normalizedTarget.hasPrefix("/") {
            throw ConverterError.invalidInput("Archive contains a link pointing to an absolute path (\(target)).")
        }

        var depth = 0
        if !isHardlink {
            let entryNormalized = entryPath.replacingOccurrences(of: "\\", with: "/")
            let entryComponents = entryNormalized
                .split(separator: "/")
                .filter { !$0.isEmpty && $0 != "." }
            // Parent directory depth relative to archive root
            depth = max(0, entryComponents.count - 1)
        }

        for part in normalizedTarget.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." {
                continue
            } else if part == ".." {
                depth -= 1
                if depth < 0 {
                    throw ConverterError.invalidInput("Archive contains an escaping link target (\(target)) and was rejected for safety.")
                }
            } else {
                depth += 1
            }
        }
    }

    private static func validateExtractedTree(at stagingDir: URL, fileManager fm: FileManager) throws {
        let rootURL = stagingDir.resolvingSymlinksInPath().standardizedFileURL
        let rootPath = rootURL.path
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"

        guard let enumerator = fm.enumerator(
            at: stagingDir,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: []
        ) else {
            return
        }

        for case let itemURL as URL in enumerator {
            let standardizedItem = itemURL.standardizedFileURL.path
            if standardizedItem != rootPath && !standardizedItem.hasPrefix(rootPrefix) {
                throw ConverterError.invalidInput("Extracted file escaped staging directory.")
            }

            let values = try? itemURL.resourceValues(forKeys: [.isSymbolicLinkKey])
            if values?.isSymbolicLink == true {
                let rawDest = try fm.destinationOfSymbolicLink(atPath: itemURL.path)
                if rawDest.hasPrefix("/") {
                    throw ConverterError.invalidInput("Extracted archive contains an absolute symlink (\(rawDest)).")
                }
                let parentURL = itemURL.deletingLastPathComponent().resolvingSymlinksInPath()
                let resolvedTarget = URL(fileURLWithPath: rawDest, relativeTo: parentURL)
                    .standardizedFileURL
                    .resolvingSymlinksInPath()
                    .standardizedFileURL
                    .path
                if resolvedTarget != rootPath && !resolvedTarget.hasPrefix(rootPrefix) {
                    throw ConverterError.invalidInput("Extracted archive contains an escaping symlink (\(rawDest)).")
                }
            }
        }
    }

    private static func uniqueEntryName(for original: String, used: inout Set<String>) -> String {
        if !used.contains(original) {
            used.insert(original)
            return original
        }

        let ns = original as NSString
        let ext = ns.pathExtension
        let stem = ext.isEmpty ? original : ns.deletingPathExtension
        var counter = 2
        while true {
            let candidate = ext.isEmpty ? "\(stem) (\(counter))" : "\(stem) (\(counter)).\(ext)"
            if !used.contains(candidate) {
                used.insert(candidate)
                return candidate
            }
            counter += 1
        }
    }
}
