import AppKit
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum ImageConverterService {
    private static let ciContext = CIContext(options: nil)
    private static let magickLimits: [String] = [
        "-limit", "memory", "512MiB",
        "-limit", "map", "1GiB",
        "-limit", "time", "60"
    ]

    public static func convert(
        inputURL: URL,
        outputURL: URL,
        sourceFormat: FileFormat?,
        targetFormat: FileFormat,
        preset: QualityPreset,
        customBinaryPaths: [String: String],
        registerProcess: (@Sendable (Process?) -> Void)? = nil
    ) async throws {
        try Task.checkCancellation()

        let fm = FileManager.default
        guard fm.fileExists(atPath: inputURL.path) else {
            throw ConverterError.inputFileNotFound(inputURL)
        }

        try fm.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: nil
        )

        var succeeded = false
        defer {
            if !succeeded && outputURL.standardizedFileURL.path != inputURL.standardizedFileURL.path {
                try? fm.removeItem(at: outputURL)
            }
        }

        let source = sourceFormat ?? FormatRegistry.detectFormat(for: inputURL)
        let ext = inputURL.pathExtension.lowercased()
        let isSVGSource = (source?.id == "svg") || ext == "svg" || ext == "svgz"
        let isHEICSource = (source?.id == "heic") || ext == "heic" || ext == "heif"
        let compression = compressionFactor(for: preset)

        // Special output: Image -> PDF (thread-safe CGPDFContext)
        if targetFormat.id == "pdf" {
            let cgImage = try await loadCGImage(
                from: inputURL,
                isSVG: isSVGSource,
                customBinaryPaths: customBinaryPaths,
                registerProcess: registerProcess
            )
            try writePDF(cgImage: cgImage, to: outputURL)
            succeeded = true
            return
        }

        // Special output: Image -> ICO (native binary header wrapping PNG frame up to 256x256)
        if targetFormat.id == "ico" {
            let cgImage = try await loadCGImage(
                from: inputURL,
                isSVG: isSVGSource,
                customBinaryPaths: customBinaryPaths,
                registerProcess: registerProcess
            )
            try writeICO(cgImage: cgImage, to: outputURL)
            succeeded = true
            return
        }

        // WebP & AVIF: check native ImageIO support first, then fall back to ffmpeg / magick
        if targetFormat.id == "webp" || targetFormat.id == "avif" {
            let candidateUTIs = targetFormat.id == "webp"
                ? ["org.webmproject.webp", "public.webp"]
                : ["public.avif", "org.aomedia.avif"]

            let supportedTypes = (CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? []
            if let nativeUTI = candidateUTIs.first(where: { supportedTypes.contains($0) }) {
                let cgImage = try await loadCGImage(
                    from: inputURL,
                    isSVG: isSVGSource,
                    customBinaryPaths: customBinaryPaths,
                    registerProcess: registerProcess
                )
                if writeWithImageIO(
                    cgImage: cgImage,
                    to: outputURL,
                    typeIdentifier: nativeUTI,
                    quality: compression,
                    flattenAlpha: targetFormat.id == "avif"
                ) {
                    succeeded = true
                    return
                }
                try? fm.removeItem(at: outputURL)
            }

            try await convertWebPOrAVIFWithCLI(
                inputURL: inputURL,
                outputURL: outputURL,
                isSVGSource: isSVGSource,
                isHEICSource: isHEICSource,
                targetFormat: targetFormat,
                preset: preset,
                customBinaryPaths: customBinaryPaths,
                registerProcess: registerProcess
            )
            succeeded = true
            return
        }

        // Native ImageIO targets: PNG, JPG, HEIC, TIFF, BMP
        guard let utTypeIdentifier = imageIOTargetIdentifier(for: targetFormat.id) else {
            throw ConverterError.unsupportedConversion(
                source: source?.displayName ?? inputURL.pathExtension.uppercased(),
                target: targetFormat.displayName
            )
        }

        let cgImage = try await loadCGImage(
            from: inputURL,
            isSVG: isSVGSource,
            customBinaryPaths: customBinaryPaths,
            registerProcess: registerProcess
        )
        let flattenAlpha = (targetFormat.id == "jpg" || targetFormat.id == "bmp")

        if writeWithImageIO(
            cgImage: cgImage,
            to: outputURL,
            typeIdentifier: utTypeIdentifier,
            quality: compression,
            flattenAlpha: flattenAlpha
        ) {
            succeeded = true
            return
        }
        try? fm.removeItem(at: outputURL)

        // Fallback via NSBitmapImageRep
        if writeWithBitmapRep(
            cgImage: cgImage,
            to: outputURL,
            targetID: targetFormat.id,
            quality: compression,
            flattenAlpha: flattenAlpha
        ) {
            succeeded = true
            return
        }
        try? fm.removeItem(at: outputURL)

        // Final fallback via magick if available
        if let magickPath = BinaryLocator.locate("magick", customPaths: customBinaryPaths) {
            let qualityArg = String(Int((compression * 100).rounded()))
            var args = magickLimits + [inputURL.path, "-auto-orient"]
            if flattenAlpha {
                args.append(contentsOf: ["-background", "white", "-alpha", "remove", "-alpha", "off"])
            }
            args.append(contentsOf: ["-quality", qualityArg, outputURL.path])
            let result = try await ConverterProcessRunner.run(
                executablePath: magickPath,
                arguments: args,
                registerProcess: registerProcess
            )
            if result.exitCode == 0 {
                succeeded = true
                return
            }
        }

        throw ConverterError.outputWriteFailed(
            "Unable to encode image as \(targetFormat.displayName)."
        )
    }

    // MARK: - Loading, EXIF Orientation & SVG Rasterization

    private static func loadCGImage(
        from inputURL: URL,
        isSVG: Bool,
        customBinaryPaths: [String: String],
        registerProcess: (@Sendable (Process?) -> Void)?
    ) async throws -> CGImage {
        if isSVG {
            return try await rasterizeSVG(
                inputURL: inputURL,
                customBinaryPaths: customBinaryPaths,
                registerProcess: registerProcess
            )
        }

        let imageIODecoded: CGImage? = autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(inputURL as CFURL, nil),
                  let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                return nil
            }
            let orientation = exifOrientation(from: source)
            return applyEXIFOrientation(cgImage, orientation: orientation)
        }
        if let imageIODecoded = imageIODecoded {
            return imageIODecoded
        }

        // Try CoreImage for formats like some HEIC/RAW variants (applies orientation property).
        let coreImageDecoded: CGImage? = autoreleasepool {
            guard let ciImage = CIImage(contentsOf: inputURL, options: [.applyOrientationProperty: true]) else {
                return nil
            }
            return ciContext.createCGImage(ciImage, from: ciImage.extent)
        }
        if let coreImageDecoded = coreImageDecoded {
            return coreImageDecoded
        }

        // Main-actor NSImage fallback
        if let nsDecoded = await loadCGImageViaNSImage(from: inputURL) {
            return nsDecoded
        }

        // Fallback via magick -> temp PNG
        if let magickPath = BinaryLocator.locate("magick", customPaths: customBinaryPaths) {
            let tempPNG = FileManager.default.temporaryDirectory
                .appendingPathComponent("TibaTibaNotch-Img-\(UUID().uuidString).png")
            defer { try? FileManager.default.removeItem(at: tempPNG) }

            let args = magickLimits + [inputURL.path, "-auto-orient", tempPNG.path]
            let result = try await ConverterProcessRunner.run(
                executablePath: magickPath,
                arguments: args,
                registerProcess: registerProcess
            )
            if result.exitCode == 0 {
                let decoded: CGImage? = autoreleasepool {
                    guard let source = CGImageSourceCreateWithURL(tempPNG as CFURL, nil),
                          let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                        return nil
                    }
                    let orientation = exifOrientation(from: source)
                    return applyEXIFOrientation(cgImage, orientation: orientation)
                }
                if let decoded = decoded {
                    return decoded
                }
            }
        }

        throw ConverterError.invalidInput("Could not decode image: \(inputURL.lastPathComponent)")
    }

    private static func rasterizeSVG(
        inputURL: URL,
        customBinaryPaths: [String: String],
        registerProcess: (@Sendable (Process?) -> Void)?
    ) async throws -> CGImage {
        // 1. Native AppKit / CoreGraphics rasterization on @MainActor
        if let cgImage = await rasterizeSVGViaNSImage(inputURL: inputURL) {
            return cgImage
        }

        // 2. Fallback to magick
        let tempPNG = FileManager.default.temporaryDirectory
            .appendingPathComponent("TibaTibaNotch-SVG-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tempPNG) }

        if let magickPath = BinaryLocator.locate("magick", customPaths: customBinaryPaths) {
            let args = magickLimits + ["-background", "none", inputURL.path, "-auto-orient", tempPNG.path]
            let result = try await ConverterProcessRunner.run(
                executablePath: magickPath,
                arguments: args,
                registerProcess: registerProcess
            )
            if result.exitCode == 0 {
                let decoded: CGImage? = autoreleasepool {
                    guard let source = CGImageSourceCreateWithURL(tempPNG as CFURL, nil) else {
                        return nil
                    }
                    return CGImageSourceCreateImageAtIndex(source, 0, nil)
                }
                if let decoded = decoded {
                    return decoded
                }
            }
        }

        // 3. Fallback to sips
        if let sipsPath = BinaryLocator.locate("sips", customPaths: customBinaryPaths) {
            let result = try await ConverterProcessRunner.run(
                executablePath: sipsPath,
                arguments: ["-s", "format", "png", inputURL.path, "--out", tempPNG.path],
                registerProcess: registerProcess
            )
            if result.exitCode == 0 {
                let decoded: CGImage? = autoreleasepool {
                    guard let source = CGImageSourceCreateWithURL(tempPNG as CFURL, nil) else {
                        return nil
                    }
                    return CGImageSourceCreateImageAtIndex(source, 0, nil)
                }
                if let decoded = decoded {
                    return decoded
                }
            }
        }

        throw ConverterError.invalidInput(
            "Unable to rasterize SVG \(inputURL.lastPathComponent). Install ImageMagick (brew install imagemagick) for complex SVGs."
        )
    }

    @MainActor
    private static func loadCGImageViaNSImage(from inputURL: URL) -> CGImage? {
        autoreleasepool {
            guard let nsImage = NSImage(contentsOf: inputURL) else { return nil }
            return renderNSImageToCGImage(nsImage)
        }
    }

    @MainActor
    private static func rasterizeSVGViaNSImage(inputURL: URL) -> CGImage? {
        autoreleasepool {
            guard let nsImage = NSImage(contentsOf: inputURL) else { return nil }
            let baseSize = nsImage.size
            let targetSize: NSSize
            if baseSize.width <= 0 || baseSize.height <= 0 {
                targetSize = NSSize(width: 1024, height: 1024)
            } else if max(baseSize.width, baseSize.height) < 256 {
                let scale = 1024.0 / max(baseSize.width, baseSize.height)
                targetSize = NSSize(width: (baseSize.width * scale).rounded(), height: (baseSize.height * scale).rounded())
            } else {
                targetSize = NSSize(width: baseSize.width.rounded(), height: baseSize.height.rounded())
            }
            return renderNSImageToCGImage(nsImage, targetSize: targetSize)
        }
    }

    @MainActor
    private static func renderNSImageToCGImage(_ image: NSImage, targetSize: NSSize? = nil) -> CGImage? {
        let size = targetSize ?? image.size
        let width = max(1, Int(size.width.rounded()))
        let height = max(1, Int(size.height.rounded()))

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }

        context.interpolationQuality = .high
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))

        let nsContext = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsContext
        image.draw(
            in: NSRect(x: 0, y: 0, width: width, height: height),
            from: .zero,
            operation: .copy,
            fraction: 1.0
        )
        NSGraphicsContext.restoreGraphicsState()

        return context.makeImage()
    }

    private static func sourceEXIFOrientation(at url: URL) -> Int32 {
        autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
                return 1
            }
            return exifOrientation(from: source)
        }
    }

    private static func exifOrientation(from source: CGImageSource) -> Int32 {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let raw = properties[kCGImagePropertyOrientation] as? NSNumber else {
            return 1
        }
        return raw.int32Value
    }

    private static func applyEXIFOrientation(_ cgImage: CGImage, orientation: Int32) -> CGImage {
        guard orientation > 1 && orientation <= 8 else {
            return cgImage
        }
        return autoreleasepool {
            let ciImage = CIImage(cgImage: cgImage).oriented(forExifOrientation: orientation)
            return ciContext.createCGImage(ciImage, from: ciImage.extent) ?? cgImage
        }
    }

    private static func sourceHasAlpha(at url: URL) -> Bool {
        autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let hasAlpha = properties[kCGImagePropertyHasAlpha] as? Bool else {
                return false
            }
            return hasAlpha
        }
    }

    // MARK: - Native Writers

    private static func writeWithImageIO(
        cgImage: CGImage,
        to outputURL: URL,
        typeIdentifier: String,
        quality: Double,
        flattenAlpha: Bool
    ) -> Bool {
        autoreleasepool {
            let finalImage = flattenAlpha ? flattenOntoWhite(cgImage) : cgImage

            guard let destination = CGImageDestinationCreateWithURL(
                outputURL as CFURL,
                typeIdentifier as CFString,
                1,
                nil
            ) else {
                return false
            }

            var properties: [CFString: Any] = [:]
            if typeIdentifier == UTType.jpeg.identifier
                || typeIdentifier == UTType.heic.identifier
                || typeIdentifier == "org.webmproject.webp"
                || typeIdentifier == "public.webp"
                || typeIdentifier == "public.avif"
                || typeIdentifier == "org.aomedia.avif" {
                properties[kCGImageDestinationLossyCompressionQuality] = quality
            }

            CGImageDestinationAddImage(destination, finalImage, properties as CFDictionary)
            let ok = CGImageDestinationFinalize(destination)
            if !ok {
                try? FileManager.default.removeItem(at: outputURL)
            }
            return ok
        }
    }

    private static func writeWithBitmapRep(
        cgImage: CGImage,
        to outputURL: URL,
        targetID: String,
        quality: Double,
        flattenAlpha: Bool
    ) -> Bool {
        autoreleasepool {
            let finalImage = flattenAlpha ? flattenOntoWhite(cgImage) : cgImage
            let rep = NSBitmapImageRep(cgImage: finalImage)

            let fileType: NSBitmapImageRep.FileType
            var properties: [NSBitmapImageRep.PropertyKey: Any] = [:]
            switch targetID {
            case "png":
                fileType = .png
            case "jpg":
                fileType = .jpeg
                properties[.compressionFactor] = quality
            case "tiff":
                fileType = .tiff
                properties[.compressionMethod] = NSBitmapImageRep.TIFFCompression.lzw
            case "bmp":
                fileType = .bmp
            default:
                return false
            }

            guard let data = rep.representation(using: fileType, properties: properties) else {
                return false
            }

            do {
                try data.write(to: outputURL, options: .atomic)
                return true
            } catch {
                return false
            }
        }
    }

    private static func writePDF(cgImage: CGImage, to outputURL: URL) throws {
        try autoreleasepool {
            let width = CGFloat(max(1, cgImage.width))
            let height = CGFloat(max(1, cgImage.height))
            var mediaBox = CGRect(x: 0, y: 0, width: width, height: height)

            guard let context = CGContext(outputURL as CFURL, mediaBox: &mediaBox, nil) else {
                throw ConverterError.outputWriteFailed("Could not initialize PDF context for \(outputURL.lastPathComponent).")
            }

            context.beginPDFPage(nil)
            context.draw(cgImage, in: mediaBox)
            context.endPDFPage()
            context.closePDF()
        }
    }

    private static func writeICO(cgImage: CGImage, to outputURL: URL) throws {
        try autoreleasepool {
            let maxDimension = 256
            let srcW = max(1, cgImage.width)
            let srcH = max(1, cgImage.height)

            let scale = min(1.0, Double(maxDimension) / Double(max(srcW, srcH)))
            let targetW = max(1, min(maxDimension, Int((Double(srcW) * scale).rounded())))
            let targetH = max(1, min(maxDimension, Int((Double(srcH) * scale).rounded())))

            guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(
                    data: nil,
                    width: targetW,
                    height: targetH,
                    bitsPerComponent: 8,
                    bytesPerRow: 0,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                throw ConverterError.outputWriteFailed("Could not create ICO drawing context.")
            }

            context.interpolationQuality = .high
            context.clear(CGRect(x: 0, y: 0, width: targetW, height: targetH))
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))

            guard let resized = context.makeImage() else {
                throw ConverterError.outputWriteFailed("Could not resize image for ICO.")
            }

            let pngData = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(
                pngData,
                UTType.png.identifier as CFString,
                1,
                nil
            ) else {
                throw ConverterError.outputWriteFailed("Could not initialize PNG encoder for ICO.")
            }
            CGImageDestinationAddImage(dest, resized, nil)
            guard CGImageDestinationFinalize(dest) else {
                throw ConverterError.outputWriteFailed("Could not encode PNG frame for ICO.")
            }

            let imageBytes = pngData as Data
            var icoData = Data()

            // ICONDIR (6 bytes)
            appendUInt16LE(0, to: &icoData) // Reserved
            appendUInt16LE(1, to: &icoData) // Type: 1 = ICO
            appendUInt16LE(1, to: &icoData) // Image count: 1

            // ICONDIRENTRY (16 bytes)
            icoData.append(UInt8(targetW >= 256 ? 0 : targetW)) // Width (0 = 256)
            icoData.append(UInt8(targetH >= 256 ? 0 : targetH)) // Height (0 = 256)
            icoData.append(0) // Color palette count
            icoData.append(0) // Reserved
            appendUInt16LE(1, to: &icoData) // Color planes
            appendUInt16LE(32, to: &icoData) // Bits per pixel
            appendUInt32LE(UInt32(imageBytes.count), to: &icoData) // Image data size
            appendUInt32LE(22, to: &icoData) // Offset (6 + 16)

            // PNG payload
            icoData.append(imageBytes)

            do {
                try icoData.write(to: outputURL, options: .atomic)
            } catch {
                throw ConverterError.outputWriteFailed(error.localizedDescription)
            }
        }
    }

    // MARK: - WebP / AVIF CLI Fallbacks

    private static func convertWebPOrAVIFWithCLI(
        inputURL: URL,
        outputURL: URL,
        isSVGSource: Bool,
        isHEICSource: Bool,
        targetFormat: FileFormat,
        preset: QualityPreset,
        customBinaryPaths: [String: String],
        registerProcess: (@Sendable (Process?) -> Void)?
    ) async throws {
        let fm = FileManager.default
        var effectiveInputURL = inputURL
        var tempInputPNG: URL?
        defer {
            if let temp = tempInputPNG {
                try? fm.removeItem(at: temp)
            }
        }

        let needsEXIFPreRaster = !isSVGSource && sourceEXIFOrientation(at: inputURL) > 1
        let needsAlphaFlattenForAVIF = (targetFormat.id == "avif") && !isSVGSource && sourceHasAlpha(at: inputURL)

        // Pre-rasterize SVG, HEIC, EXIF-rotated images, or transparent AVIF inputs to a temp PNG
        // so ffmpeg receives correctly oriented, decoded, and (for yuv420p AVIF) white-flattened pixels.
        if isSVGSource || isHEICSource || needsEXIFPreRaster || needsAlphaFlattenForAVIF {
            let cgImage = try await loadCGImage(
                from: inputURL,
                isSVG: isSVGSource,
                customBinaryPaths: customBinaryPaths,
                registerProcess: registerProcess
            )
            let temp = fm.temporaryDirectory
                .appendingPathComponent("TibaTibaNotch-PreRaster-\(UUID().uuidString).png")
            guard writeWithImageIO(
                cgImage: cgImage,
                to: temp,
                typeIdentifier: UTType.png.identifier,
                quality: 1.0,
                flattenAlpha: targetFormat.id == "avif"
            ) else {
                throw ConverterError.outputWriteFailed("Could not pre-rasterize image before encoding.")
            }
            effectiveInputURL = temp
            tempInputPNG = temp
        }

        var errors: [String] = []

        // 1. Try ffmpeg if installed and has matching encoder
        if let ffmpegPath = BinaryLocator.locate("ffmpeg", customPaths: customBinaryPaths) {
            let encoders = await BinaryLocator.ffmpegEncoders(
                ffmpegPath: ffmpegPath,
                registerProcess: registerProcess
            )

            if targetFormat.id == "webp", encoders.contains("libwebp") {
                var args = ["-y", "-protocol_whitelist", "file,pipe", "-i", effectiveInputURL.path, "-c:v", "libwebp"]
                switch preset {
                case .lossless:
                    args.append(contentsOf: ["-lossless", "1", "-compression_level", "6"])
                case .balanced:
                    args.append(contentsOf: ["-q:v", "82", "-compression_level", "4"])
                case .webOptimized:
                    args.append(contentsOf: ["-q:v", "68", "-compression_level", "6"])
                }
                args.append(outputURL.path)

                let result = try await ConverterProcessRunner.run(
                    executablePath: ffmpegPath,
                    arguments: args,
                    registerProcess: registerProcess
                )
                if result.exitCode == 0 {
                    return
                }
                try? fm.removeItem(at: outputURL)
                errors.append("ffmpeg(libwebp): \(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines).suffix(120))")
            } else if targetFormat.id == "avif" {
                let encoder: String?
                if encoders.contains("libaom-av1") {
                    encoder = "libaom-av1"
                } else if encoders.contains("libsvtav1") {
                    encoder = "libsvtav1"
                } else {
                    encoder = nil
                }

                if let encoder = encoder {
                    let crf: String
                    switch preset {
                    case .lossless: crf = "16"
                    case .balanced: crf = "28"
                    case .webOptimized: crf = "36"
                    }

                    var args = [
                        "-y",
                        "-protocol_whitelist", "file,pipe",
                        "-i", effectiveInputURL.path,
                        "-frames:v", "1",
                        "-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2",
                        "-c:v", encoder,
                        "-crf", crf,
                        "-pix_fmt", "yuv420p"
                    ]
                    if encoder == "libaom-av1" {
                        args.append(contentsOf: ["-still-picture", "1", "-cpu-used", "6"])
                    } else if encoder == "libsvtav1" {
                        args.append(contentsOf: ["-preset", "6"])
                    }
                    args.append(outputURL.path)

                    let result = try await ConverterProcessRunner.run(
                        executablePath: ffmpegPath,
                        arguments: args,
                        registerProcess: registerProcess
                    )
                    if result.exitCode == 0 {
                        return
                    }
                    try? fm.removeItem(at: outputURL)
                    errors.append("ffmpeg(\(encoder)): \(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines).suffix(120))")
                } else {
                    errors.append("ffmpeg is missing libaom-av1/libsvtav1 encoder.")
                }
            } else if targetFormat.id == "webp" {
                errors.append("ffmpeg is missing libwebp encoder.")
            }
        } else {
            errors.append("ffmpeg not found.")
        }

        // 2. Try ImageMagick (`magick`)
        if let magickPath = BinaryLocator.locate("magick", customPaths: customBinaryPaths) {
            let qualityArg = String(Int((compressionFactor(for: preset) * 100).rounded()))
            var args = magickLimits + [effectiveInputURL.path, "-auto-orient"]
            if targetFormat.id == "avif" {
                args.append(contentsOf: ["-background", "white", "-alpha", "remove", "-alpha", "off"])
            }
            if targetFormat.id == "webp" && preset == .lossless {
                args.append(contentsOf: ["-define", "webp:lossless=true"])
            } else {
                args.append(contentsOf: ["-quality", qualityArg])
            }
            args.append(outputURL.path)

            let result = try await ConverterProcessRunner.run(
                executablePath: magickPath,
                arguments: args,
                registerProcess: registerProcess
            )
            if result.exitCode == 0 {
                return
            }
            try? fm.removeItem(at: outputURL)
            errors.append("magick: \(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines).suffix(120))")
        }

        // Clear, actionable error when neither native nor CLI encoder succeeded.
        try? fm.removeItem(at: outputURL)
        let brewHint = targetFormat.id == "webp"
            ? "Install via: brew install imagemagick (or webp) or set path in Settings -> Converter."
            : "Install via: brew install imagemagick or set path in Settings -> Converter."
        let detail = errors.isEmpty ? "" : " Details: \(errors.joined(separator: " | "))"
        throw ConverterError.binaryMissing(
            name: "\(targetFormat.displayName) encoder",
            hint: "\(brewHint)\(detail)"
        )
    }

    // MARK: - Helpers

    private static func compressionFactor(for preset: QualityPreset) -> Double {
        switch preset {
        case .lossless:
            return 1.0
        case .balanced:
            return 0.82
        case .webOptimized:
            return 0.68
        }
    }

    private static func imageIOTargetIdentifier(for id: String) -> String? {
        switch id {
        case "png": return UTType.png.identifier
        case "jpg": return UTType.jpeg.identifier
        case "heic": return UTType.heic.identifier
        case "tiff": return UTType.tiff.identifier
        case "bmp": return UTType.bmp.identifier
        default: return nil
        }
    }

    private static func hasAlphaChannel(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipLast, .noneSkipFirst:
            return false
        default:
            return true
        }
    }

    private static func flattenOntoWhite(_ image: CGImage) -> CGImage {
        guard hasAlphaChannel(image) else {
            return image
        }

        let width = image.width
        let height = image.height
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else {
            return image
        }

        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(rect)
        context.draw(image, in: rect)
        return context.makeImage() ?? image
    }

    private static func appendUInt16LE(_ value: UInt16, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func appendUInt32LE(_ value: UInt32, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}
