import Foundation

public enum MediaFileConverterService {
    public static func convert(
        inputURL: URL,
        outputURL: URL,
        sourceFormat: FileFormat?,
        targetFormat: FileFormat,
        preset: QualityPreset,
        customBinaryPaths: [String: String],
        onProgress: @escaping @Sendable (Double) -> Void,
        registerProcess: (@Sendable (Process?) -> Void)? = nil
    ) async throws {
        try Task.checkCancellation()

        let fm = FileManager.default
        guard fm.fileExists(atPath: inputURL.path) else {
            throw ConverterError.inputFileNotFound(inputURL)
        }

        guard let ffmpegPath = BinaryLocator.locate("ffmpeg", customPaths: customBinaryPaths) else {
            throw ConverterError.binaryMissing(
                name: "ffmpeg",
                hint: BinaryLocator.installHint(for: "ffmpeg")
            )
        }

        try fm.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: nil
        )

        let duration = await probeDuration(
            inputURL: inputURL,
            customBinaryPaths: customBinaryPaths
        )

        // Probe available ffmpeg encoders for graceful fallbacks (e.g., libvorbis -> libopus).
        let encoders = await queryAvailableEncoders(ffmpegPath: ffmpegPath)

        // Special 2-pass palette Video -> GIF workflow
        if targetFormat.id == "gif" {
            try await convertToGIF(
                ffmpegPath: ffmpegPath,
                inputURL: inputURL,
                outputURL: outputURL,
                preset: preset,
                duration: duration,
                onProgress: onProgress,
                registerProcess: registerProcess
            )
            return
        }

        let arguments = buildArguments(
            inputURL: inputURL,
            outputURL: outputURL,
            sourceFormat: sourceFormat,
            targetFormat: targetFormat,
            preset: preset,
            encoders: encoders
        )

        onProgress(0.02)

        let result = try await ConverterProcessRunner.run(
            executablePath: ffmpegPath,
            arguments: arguments,
            onStdoutLine: { line in
                if let progress = parseProgress(line: line, duration: duration) {
                    onProgress(progress)
                }
            },
            registerProcess: registerProcess
        )

        if result.exitCode != 0 {
            try? fm.removeItem(at: outputURL)
            throw ConverterError.processFailed(
                tool: "ffmpeg",
                exitCode: result.exitCode,
                stderr: result.stderr.isEmpty ? result.stdout : result.stderr
            )
        }

        onProgress(1.0)
    }

    // MARK: - 2-Pass Palette GIF

    private static func convertToGIF(
        ffmpegPath: String,
        inputURL: URL,
        outputURL: URL,
        preset: QualityPreset,
        duration: Double?,
        onProgress: @escaping @Sendable (Double) -> Void,
        registerProcess: (@Sendable (Process?) -> Void)?
    ) async throws {
        let fm = FileManager.default
        let paletteURL = fm.temporaryDirectory
            .appendingPathComponent("TibaTibaNotch-Palette-\(UUID().uuidString).png")
        defer {
            try? fm.removeItem(at: paletteURL)
        }

        let fps: Int
        let width: Int
        switch preset {
        case .lossless:
            fps = 15
            width = 720
        case .balanced:
            fps = 12
            width = 540
        case .webOptimized:
            fps = 10
            width = 400
        }

        let filterBase = "fps=\(fps),scale=\(width):-1:flags=lanczos"

        // Pass 1: Palette generation (0% -> 40%)
        onProgress(0.02)
        let pass1Args = [
            "-y",
            "-i", inputURL.path,
            "-vf", "\(filterBase),palettegen=stats_mode=diff",
            "-progress", "pipe:1",
            "-nostats",
            paletteURL.path
        ]

        let pass1 = try await ConverterProcessRunner.run(
            executablePath: ffmpegPath,
            arguments: pass1Args,
            onStdoutLine: { line in
                if let progress = parseProgress(line: line, duration: duration) {
                    onProgress(min(0.39, progress * 0.4))
                }
            },
            registerProcess: registerProcess
        )

        if pass1.exitCode != 0 {
            throw ConverterError.processFailed(
                tool: "ffmpeg (palettegen)",
                exitCode: pass1.exitCode,
                stderr: pass1.stderr.isEmpty ? pass1.stdout : pass1.stderr
            )
        }

        try Task.checkCancellation()
        onProgress(0.4)

        // Pass 2: Palette application (40% -> 100%)
        let pass2Args = [
            "-y",
            "-i", inputURL.path,
            "-i", paletteURL.path,
            "-lavfi", "\(filterBase) [x]; [x][1:v] paletteuse=dither=bayer:bayer_scale=5:diff_mode=rectangle",
            "-progress", "pipe:1",
            "-nostats",
            outputURL.path
        ]

        let pass2 = try await ConverterProcessRunner.run(
            executablePath: ffmpegPath,
            arguments: pass2Args,
            onStdoutLine: { line in
                if let progress = parseProgress(line: line, duration: duration) {
                    onProgress(min(0.99, 0.4 + progress * 0.6))
                }
            },
            registerProcess: registerProcess
        )

        if pass2.exitCode != 0 {
            try? fm.removeItem(at: outputURL)
            throw ConverterError.processFailed(
                tool: "ffmpeg (paletteuse)",
                exitCode: pass2.exitCode,
                stderr: pass2.stderr.isEmpty ? pass2.stdout : pass2.stderr
            )
        }

        onProgress(1.0)
    }

    // MARK: - Command Builder

    private static func buildArguments(
        inputURL: URL,
        outputURL: URL,
        sourceFormat: FileFormat?,
        targetFormat: FileFormat,
        preset: QualityPreset,
        encoders: Set<String>
    ) -> [String] {
        var args: [String] = [
            "-y",
            "-i", inputURL.path
        ]

        let isSourceGIF = (sourceFormat?.id == "gif") || inputURL.pathExtension.lowercased() == "gif"

        switch targetFormat.id {
        // Video Targets
        case "mp4":
            let vCodec = encoders.contains("libx264") ? "libx264" : (encoders.contains("h264_videotoolbox") ? "h264_videotoolbox" : "mpeg4")
            let aCodec = encoders.contains("aac") ? "aac" : "aac_at"
            args.append(contentsOf: ["-c:v", vCodec])
            if vCodec == "libx264" {
                let crf = preset == .lossless ? "17" : (preset == .balanced ? "23" : "28")
                let speed = preset == .webOptimized ? "fast" : "medium"
                args.append(contentsOf: ["-crf", crf, "-preset", speed])
            } else if vCodec == "h264_videotoolbox" {
                let bitrate = preset == .lossless ? "8M" : (preset == .balanced ? "4M" : "2M")
                args.append(contentsOf: ["-b:v", bitrate])
            }
            if isSourceGIF {
                args.append(contentsOf: ["-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2"])
            }
            args.append(contentsOf: [
                "-pix_fmt", "yuv420p",
                "-movflags", "+faststart",
                "-c:a", aCodec,
                "-b:a", audioBitrate(for: preset, high: "256k", mid: "160k", low: "128k")
            ])

        case "mp4_hevc":
            let vCodec = encoders.contains("libx265") ? "libx265" : (encoders.contains("hevc_videotoolbox") ? "hevc_videotoolbox" : "libx264")
            let aCodec = encoders.contains("aac") ? "aac" : "aac_at"
            args.append(contentsOf: ["-c:v", vCodec])
            if vCodec == "libx265" {
                let crf = preset == .lossless ? "18" : (preset == .balanced ? "26" : "30")
                args.append(contentsOf: ["-crf", crf, "-preset", "medium", "-tag:v", "hvc1"])
            } else if vCodec == "hevc_videotoolbox" {
                let bitrate = preset == .lossless ? "7M" : (preset == .balanced ? "3500k" : "1800k")
                args.append(contentsOf: ["-b:v", bitrate, "-tag:v", "hvc1"])
            }
            if isSourceGIF {
                args.append(contentsOf: ["-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2"])
            }
            args.append(contentsOf: [
                "-pix_fmt", "yuv420p",
                "-movflags", "+faststart",
                "-c:a", aCodec,
                "-b:a", audioBitrate(for: preset, high: "256k", mid: "160k", low: "128k")
            ])

        case "mov":
            let vCodec = encoders.contains("libx264") ? "libx264" : "h264_videotoolbox"
            let aCodec = encoders.contains("aac") ? "aac" : "aac_at"
            args.append(contentsOf: ["-c:v", vCodec])
            if vCodec == "libx264" {
                let crf = preset == .lossless ? "16" : (preset == .balanced ? "22" : "28")
                args.append(contentsOf: ["-crf", crf, "-preset", "medium"])
            }
            if isSourceGIF {
                args.append(contentsOf: ["-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2"])
            }
            args.append(contentsOf: [
                "-pix_fmt", "yuv420p",
                "-c:a", aCodec,
                "-b:a", audioBitrate(for: preset, high: "256k", mid: "192k", low: "128k")
            ])

        case "webm":
            if encoders.contains("libvpx-vp9") {
                let crf = preset == .lossless ? "20" : (preset == .balanced ? "32" : "38")
                args.append(contentsOf: ["-c:v", "libvpx-vp9", "-crf", crf, "-b:v", "0", "-row-mt", "1"])
            } else {
                let bitrate = preset == .lossless ? "4M" : (preset == .balanced ? "2M" : "1M")
                args.append(contentsOf: ["-c:v", "libvpx", "-b:v", bitrate])
            }
            if encoders.contains("libopus") {
                args.append(contentsOf: [
                    "-c:a", "libopus",
                    "-b:a", audioBitrate(for: preset, high: "192k", mid: "128k", low: "96k")
                ])
            } else if encoders.contains("libvorbis") {
                args.append(contentsOf: ["-c:a", "libvorbis", "-q:a", preset == .lossless ? "7" : (preset == .balanced ? "5" : "3")])
            }

        case "mkv":
            let vCodec = encoders.contains("libx264") ? "libx264" : "mpeg4"
            args.append(contentsOf: ["-c:v", vCodec])
            if vCodec == "libx264" {
                let crf = preset == .lossless ? "16" : (preset == .balanced ? "22" : "28")
                args.append(contentsOf: ["-crf", crf, "-preset", "medium"])
            }
            if preset == .lossless && encoders.contains("flac") {
                args.append(contentsOf: ["-c:a", "flac"])
            } else {
                args.append(contentsOf: [
                    "-c:a", encoders.contains("aac") ? "aac" : "aac_at",
                    "-b:a", audioBitrate(for: preset, high: "256k", mid: "160k", low: "128k")
                ])
            }

        case "avi":
            let qv = preset == .lossless ? "2" : (preset == .balanced ? "5" : "8")
            args.append(contentsOf: [
                "-c:v", "mpeg4",
                "-q:v", qv,
                "-c:a", encoders.contains("libmp3lame") ? "libmp3lame" : "mp3",
                "-b:a", audioBitrate(for: preset, high: "256k", mid: "160k", low: "128k")
            ])

        // Audio Targets (strip video track via -vn)
        case "mp3":
            args.append(contentsOf: ["-vn", "-c:a", encoders.contains("libmp3lame") ? "libmp3lame" : "mp3"])
            switch preset {
            case .lossless:
                args.append(contentsOf: ["-q:a", "0"])
            case .balanced:
                args.append(contentsOf: ["-b:a", "192k"])
            case .webOptimized:
                args.append(contentsOf: ["-b:a", "128k"])
            }

        case "wav":
            args.append(contentsOf: [
                "-vn",
                "-c:a", preset == .lossless ? "pcm_s24le" : "pcm_s16le"
            ])

        case "flac":
            let level = preset == .lossless ? "8" : (preset == .balanced ? "5" : "3")
            args.append(contentsOf: ["-vn", "-c:a", "flac", "-compression_level", level])

        case "m4a":
            args.append(contentsOf: [
                "-vn",
                "-c:a", encoders.contains("aac") ? "aac" : "aac_at",
                "-b:a", audioBitrate(for: preset, high: "256k", mid: "192k", low: "128k")
            ])

        case "ogg":
            args.append("-vn")
            if encoders.contains("libvorbis") {
                let quality = preset == .lossless ? "8" : (preset == .balanced ? "5" : "3")
                args.append(contentsOf: ["-c:a", "libvorbis", "-q:a", quality])
            } else if encoders.contains("libopus") {
                args.append(contentsOf: [
                    "-c:a", "libopus",
                    "-b:a", audioBitrate(for: preset, high: "192k", mid: "128k", low: "96k")
                ])
            } else {
                args.append(contentsOf: ["-c:a", "vorbis", "-strict", "-2"])
            }

        case "opus":
            args.append(contentsOf: [
                "-vn",
                "-c:a", encoders.contains("libopus") ? "libopus" : "opus",
                "-b:a", audioBitrate(for: preset, high: "192k", mid: "128k", low: "96k")
            ])

        default:
            break
        }

        args.append(contentsOf: [
            "-progress", "pipe:1",
            "-nostats",
            outputURL.path
        ])

        return args
    }

    private static func audioBitrate(
        for preset: QualityPreset,
        high: String,
        mid: String,
        low: String
    ) -> String {
        switch preset {
        case .lossless: return high
        case .balanced: return mid
        case .webOptimized: return low
        }
    }

    // MARK: - Probing & Progress Parsing

    private static func probeDuration(
        inputURL: URL,
        customBinaryPaths: [String: String]
    ) async -> Double? {
        guard let ffprobePath = BinaryLocator.locate("ffprobe", customPaths: customBinaryPaths) else {
            return nil
        }

        let result = try? await ConverterProcessRunner.run(
            executablePath: ffprobePath,
            arguments: [
                "-v", "error",
                "-show_entries", "format=duration",
                "-of", "default=noprint_wrappers=1:nokey=1",
                inputURL.path
            ]
        )

        guard let output = result?.stdout.trimmingCharacters(in: .whitespacesAndNewlines),
              let seconds = Double(output),
              seconds.isFinite,
              seconds > 0 else {
            return nil
        }

        return seconds
    }

    private static func queryAvailableEncoders(ffmpegPath: String) async -> Set<String> {
        guard let result = try? await ConverterProcessRunner.run(
            executablePath: ffmpegPath,
            arguments: ["-hide_banner", "-encoders"]
        ) else {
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
        return encoders
    }

    private static func parseProgress(line: String, duration: Double?) -> Double? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "progress=end" {
            return 1.0
        }

        guard let duration = duration, duration > 0 else {
            return nil
        }

        if trimmed.hasPrefix("out_time_us=") {
            let valueStr = trimmed.dropFirst("out_time_us=".count)
            if let micros = Double(valueStr), micros >= 0 {
                return min(0.99, max(0.0, (micros / 1_000_000.0) / duration))
            }
        } else if trimmed.hasPrefix("out_time_ms=") {
            // Note: ffmpeg writes microseconds in out_time_ms as well.
            let valueStr = trimmed.dropFirst("out_time_ms=".count)
            if let micros = Double(valueStr), micros >= 0 {
                return min(0.99, max(0.0, (micros / 1_000_000.0) / duration))
            }
        }

        return nil
    }
}
