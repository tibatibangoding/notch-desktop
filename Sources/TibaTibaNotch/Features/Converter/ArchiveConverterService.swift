import Foundation

public enum ArchiveConverterService {
    public static func compress(
        inputURLs: [URL],
        outputURL: URL,
        targetFormat: FileFormat,
        preset: QualityPreset,
        customBinaryPaths: [String: String]
    ) async throws {
        try Task.checkCancellation()

        guard !inputURLs.isEmpty else {
            throw ConverterError.invalidInput("No input files provided for archiving.")
        }

        let fm = FileManager.default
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

        // Determine working directory and relative item names.
        // If inputs live in multiple directories, stage lightweight symlinks in a temp directory.
        let uniqueParents = Set(inputURLs.map { $0.deletingLastPathComponent().standardizedFileURL.path })
        var tempStageDir: URL?
        defer {
            if let stageDir = tempStageDir {
                try? fm.removeItem(at: stageDir)
            }
        }

        let workingDir: URL
        let itemNames: [String]
        var usedSymlinkStaging = false

        if uniqueParents.count == 1 {
            workingDir = inputURLs[0].deletingLastPathComponent()
            itemNames = inputURLs.map { $0.lastPathComponent }
        } else {
            let stageDir = fm.temporaryDirectory
                .appendingPathComponent("TibaTibaNotch-Archive-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: stageDir, withIntermediateDirectories: true, attributes: nil)
            tempStageDir = stageDir
            usedSymlinkStaging = true

            var names: [String] = []
            var usedNames: Set<String> = []
            for url in inputURLs {
                let candidate = uniqueEntryName(for: url.lastPathComponent, used: &usedNames)
                let linkURL = stageDir.appendingPathComponent(candidate)
                try fm.createSymbolicLink(at: linkURL, withDestinationURL: url)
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
            var args = [levelFlag, "-r", "-q", outputURL.path]
            args.append(contentsOf: itemNames)
            let result = try await ConverterProcessRunner.run(
                executablePath: zipPath,
                arguments: args,
                currentDirectoryURL: workingDir
            )
            if result.exitCode != 0 {
                try? fm.removeItem(at: outputURL)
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
            var args = usedSymlinkStaging ? ["-chzf", outputURL.path] : ["-czf", outputURL.path]
            args.append(contentsOf: itemNames)
            let result = try await ConverterProcessRunner.run(
                executablePath: tarPath,
                arguments: args,
                currentDirectoryURL: workingDir
            )
            if result.exitCode != 0 {
                try? fm.removeItem(at: outputURL)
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
            var args = ["a", levelArg, "-y", outputURL.path]
            args.append(contentsOf: itemNames)
            let result = try await ConverterProcessRunner.run(
                executablePath: sevenZPath,
                arguments: args,
                currentDirectoryURL: workingDir
            )
            if result.exitCode != 0 {
                try? fm.removeItem(at: outputURL)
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
    }

    public static func extract(
        archiveURL: URL,
        outputDirectory: URL,
        sourceFormat: FileFormat?,
        customBinaryPaths: [String: String]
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

        try fm.createDirectory(
            at: outputDirectory,
            withIntermediateDirectories: true,
            attributes: nil
        )

        switch format.id {
        case "zip":
            guard let unzipPath = BinaryLocator.locate("unzip", customPaths: customBinaryPaths) else {
                throw ConverterError.binaryMissing(
                    name: "unzip",
                    hint: BinaryLocator.installHint(for: "unzip")
                )
            }
            let result = try await ConverterProcessRunner.run(
                executablePath: unzipPath,
                arguments: ["-o", "-q", archiveURL.path, "-d", outputDirectory.path]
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
            let result = try await ConverterProcessRunner.run(
                executablePath: tarPath,
                arguments: ["-xzf", archiveURL.path, "-C", outputDirectory.path]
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
            let result = try await ConverterProcessRunner.run(
                executablePath: sevenZPath,
                arguments: ["x", archiveURL.path, "-o\(outputDirectory.path)", "-y"]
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

        return outputDirectory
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
