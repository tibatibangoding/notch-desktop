import AppKit
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import XCTest
@testable import TibaTibaNotch

final class ConverterAndMediaTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("TibaTibaNotchConverterMediaTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        tempDir = base
    }

    override func tearDownWithError() throws {
        if let tempDir = tempDir, FileManager.default.fileExists(atPath: tempDir.path) {
            try? FileManager.default.removeItem(at: tempDir)
        }
        tempDir = nil
        try super.tearDownWithError()
    }

    // MARK: - FormatRegistry

    func testFormatRegistryDetectionAcrossAllCategories() {
        let cases: [(filename: String, expectedID: String, expectedCategory: ConversionCategory)] = [
            // Image
            ("sample.png", "png", .image),
            ("photo.jpeg", "jpg", .image),
            ("photo.jpg", "jpg", .image),
            ("graphic.webp", "webp", .image),
            ("camera.heic", "heic", .image),
            ("modern.avif", "avif", .image),
            ("scan.tiff", "tiff", .image),
            ("bitmap.bmp", "bmp", .image),
            ("favicon.ico", "ico", .image),
            ("vector.svg", "svg", .image),
            // Video
            ("clip.mp4", "mp4", .video),
            ("movie.mov", "mov", .video),
            ("stream.webm", "webm", .video),
            ("feature.mkv", "mkv", .video),
            ("legacy.avi", "avi", .video),
            ("loop.gif", "gif", .video),
            // Audio
            ("song.mp3", "mp3", .audio),
            ("tone.wav", "wav", .audio),
            ("master.flac", "flac", .audio),
            ("voice.m4a", "m4a", .audio),
            ("track.ogg", "ogg", .audio),
            ("chat.opus", "opus", .audio),
            // Document
            ("report.pdf", "pdf", .document),
            ("letter.docx", "docx", .document),
            ("readme.md", "md", .document),
            ("notes.markdown", "md", .document),
            ("index.html", "html", .document),
            ("plain.txt", "txt", .document),
            ("table.csv", "csv", .document),
            ("sheet.xlsx", "xlsx", .document),
            ("data.json", "json", .document),
            ("config.yaml", "yaml", .document),
            ("config.yml", "yaml", .document),
            // Archive
            ("bundle.zip", "zip", .archive),
            ("backup.tar.gz", "tar_gz", .archive),
            ("backup.tgz", "tar_gz", .archive),
            ("packed.7z", "7z", .archive)
        ]

        for entry in cases {
            let url = tempDir.appendingPathComponent(entry.filename)
            let detected = FormatRegistry.detectFormat(for: url)
            XCTAssertNotNil(detected, "Expected to detect format for \(entry.filename)")
            XCTAssertEqual(detected?.id, entry.expectedID, "Unexpected format id for \(entry.filename)")
            XCTAssertEqual(detected?.category, entry.expectedCategory, "Unexpected category for \(entry.filename)")
        }
    }

    func testTargetFormatsCoverAllCategories() {
        for format in FormatRegistry.allFormats {
            let targets = FormatRegistry.targetFormats(for: format)
            XCTAssertFalse(targets.isEmpty, "Expected non-empty targets for \(format.id)")
            XCTAssertFalse(targets.contains(where: { $0.id == format.id }), "Targets should not include source \(format.id)")
        }

        // Archives must include extract action.
        for archive in FormatRegistry.formats(in: .archive) {
            let targets = FormatRegistry.targetFormats(for: archive)
            XCTAssertTrue(targets.contains(where: { $0.id == "extract" }), "Archive \(archive.id) must include extract target")
        }

        // Video must include gif and audio extraction targets.
        let mp4Targets = FormatRegistry.targetFormats(for: FormatRegistry.mp4)
        let mp4TargetIDs = Set(mp4Targets.map(\.id))
        XCTAssertTrue(mp4TargetIDs.contains("gif"))
        XCTAssertTrue(mp4TargetIDs.contains("mp3"))
        XCTAssertTrue(mp4TargetIDs.contains("wav"))
        XCTAssertTrue(mp4TargetIDs.contains("flac"))
        XCTAssertTrue(mp4TargetIDs.contains("m4a"))

        // Images must include pdf.
        for image in FormatRegistry.formats(in: .image) {
            let targets = FormatRegistry.targetFormats(for: image)
            XCTAssertTrue(targets.contains(where: { $0.id == "pdf" }), "Image \(image.id) must include pdf target")
        }
    }

    // MARK: - BinaryLocator

    func testBinaryLocatorFindsBuiltInToolsAndReportsMissing() throws {
        XCTAssertNotNil(BinaryLocator.locate("zip"))
        XCTAssertNotNil(BinaryLocator.locate("tar"))
        XCTAssertNotNil(BinaryLocator.locate("python3"))

        // Missing binary reports nil and provides a non-empty install hint.
        let missingName = "ttn_definitely_missing_binary_xyz"
        XCTAssertNil(BinaryLocator.locate(missingName))
        XCTAssertFalse(BinaryLocator.installHint(for: missingName).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        XCTAssertFalse(BinaryLocator.installHint(for: "7zz").isEmpty)
        XCTAssertFalse(BinaryLocator.installHint(for: "ffmpeg").isEmpty)

        // Custom executable path override takes precedence.
        let fakeBin = tempDir.appendingPathComponent("custom-zip")
        try "#!/bin/sh\nexit 0\n".write(to: fakeBin, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeBin.path)

        let resolvedOverride = BinaryLocator.locate("zip", customPaths: ["zip": fakeBin.path])
        XCTAssertEqual(resolvedOverride, fakeBin.path)

        // Non-executable custom path should be ignored and fall back to system binary.
        let nonExec = tempDir.appendingPathComponent("non-exec-zip")
        try "not executable".write(to: nonExec, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: nonExec.path)

        let fallbackResolved = BinaryLocator.locate("zip", customPaths: ["zip": nonExec.path])
        XCTAssertNotNil(fallbackResolved)
        XCTAssertNotEqual(fallbackResolved, nonExec.path)
    }

    func testBinaryLocatorRejectsDirectoryOverride() throws {
        BinaryLocator.invalidateCache()
        let fakeDir = tempDir.appendingPathComponent("zip-dir", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeDir, withIntermediateDirectories: true)

        let resolved = BinaryLocator.locate("zip", customPaths: ["zip": fakeDir.path])
        XCTAssertNotNil(resolved)
        XCTAssertNotEqual(resolved, fakeDir.path)

        let missingResolved = BinaryLocator.locate("ttn_dir_only_binary_xyz", customPaths: ["ttn_dir_only_binary_xyz": fakeDir.path])
        XCTAssertNil(missingResolved)
    }

    func testArchiveExtractRejectsZipSlipTraversal() async throws {
        guard let pythonPath = BinaryLocator.locate("python3") else {
            throw XCTSkip("python3 is not available on this host.")
        }

        let craftedZip = tempDir.appendingPathComponent("zipslip.zip")
        let extractDir = tempDir.appendingPathComponent("zipslip-out", isDirectory: true)
        let escapedTarget = tempDir.appendingPathComponent("escape.txt")

        let script = """
        import sys, zipfile
        with zipfile.ZipFile(sys.argv[1], 'w') as zf:
            zf.writestr('../escape.txt', 'malicious')
        """
        let result = try await ConverterProcessRunner.run(
            executablePath: pythonPath,
            arguments: ["-c", script, craftedZip.path]
        )
        XCTAssertEqual(result.exitCode, 0, "Failed to craft test zip: \(result.stderr)")

        do {
            _ = try await ArchiveConverterService.extract(
                archiveURL: craftedZip,
                outputDirectory: extractDir,
                sourceFormat: FormatRegistry.zip,
                customBinaryPaths: [:]
            )
            XCTFail("Expected Zip-Slip archive extraction to be rejected")
        } catch let error as ConverterError {
            if case .invalidInput = error {
                // Expected rejection
            } else {
                XCTFail("Expected ConverterError.invalidInput for Zip-Slip, got: \(error)")
            }
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: escapedTarget.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: extractDir.path))
    }

    func testImageConverterHonorsEXIFOrientation() async throws {
        let inputJPEG = tempDir.appendingPathComponent("oriented.jpg")
        let outputPNG = tempDir.appendingPathComponent("oriented-out.png")

        // Create a 20x10 JPEG tagged with EXIF orientation 6 (90° CW -> displayed as 10x20).
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: 20,
                height: 10,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else {
            XCTFail("Failed to create CGContext")
            return
        }
        context.setFillColor(red: 0.1, green: 0.6, blue: 0.8, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: 20, height: 10))
        let image = try XCTUnwrap(context.makeImage())
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(
            inputJPEG as CFURL,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ))
        CGImageDestinationAddImage(dest, image, [kCGImagePropertyOrientation: 6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))

        try await ImageConverterService.convert(
            inputURL: inputJPEG,
            outputURL: outputPNG,
            sourceFormat: FormatRegistry.jpg,
            targetFormat: FormatRegistry.png,
            preset: .lossless,
            customBinaryPaths: [:]
        )

        let outSource = try XCTUnwrap(CGImageSourceCreateWithURL(outputPNG as CFURL, nil))
        let outProps = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(outSource, 0, nil) as? [CFString: Any])
        let outWidth = outProps[kCGImagePropertyPixelWidth] as? Int
        let outHeight = outProps[kCGImagePropertyPixelHeight] as? Int
        XCTAssertEqual(outWidth, 10)
        XCTAssertEqual(outHeight, 20)
    }

    func testDocumentConverterSanitizesLinksPreservesUnderscoresAndFormatsJSONBooleans() async throws {
        // 1. Markdown link safety + underscore preservation
        let inputMD = tempDir.appendingPathComponent("links.md")
        let outputHTML = tempDir.appendingPathComponent("links.html")
        let md = """
        [bad](javascript:alert(1))
        [good](https://example.com/a_b_c)
        """
        try md.write(to: inputMD, atomically: true, encoding: .utf8)

        try await DocumentConverterService.convert(
            inputURL: inputMD,
            outputURL: outputHTML,
            sourceFormat: FormatRegistry.md,
            targetFormat: FormatRegistry.html,
            customBinaryPaths: [:]
        )

        let html = try String(contentsOf: outputHTML, encoding: .utf8)
        XCTAssertFalse(html.lowercased().contains("javascript:"))
        XCTAssertTrue(html.contains("bad"))
        XCTAssertTrue(html.contains("<a href=\"https://example.com/a_b_c\">good</a>"))
        XCTAssertFalse(html.contains("a<em>b</em>c"))

        // 2. JSON booleans -> CSV "true" / "false"
        let inputJSON = tempDir.appendingPathComponent("bools.json")
        let outputCSV = tempDir.appendingPathComponent("bools.csv")
        let json = """
        [
          {"name": "alpha", "enabled": true, "archived": false, "count": 1}
        ]
        """
        try json.write(to: inputJSON, atomically: true, encoding: .utf8)

        try await DocumentConverterService.convert(
            inputURL: inputJSON,
            outputURL: outputCSV,
            sourceFormat: FormatRegistry.json,
            targetFormat: FormatRegistry.csv,
            customBinaryPaths: [:]
        )

        let csv = try String(contentsOf: outputCSV, encoding: .utf8)
        XCTAssertTrue(csv.contains("true"), "Expected CSV to contain 'true', got: \(csv)")
        XCTAssertTrue(csv.contains("false"), "Expected CSV to contain 'false', got: \(csv)")
        XCTAssertTrue(csv.contains("false,1,true,alpha") || csv.contains("archived,count,enabled,name"))
    }

    func testConverterManagerConcurrentSameStemBatchProducesDistinctOutputs() async throws {
        let dir = try XCTUnwrap(tempDir)
        let inputPNG = dir.appendingPathComponent("a.png")
        let inputWebP = dir.appendingPathComponent("a.webp")
        let outDir = dir.appendingPathComponent("same-stem-out", isDirectory: true)

        try makeSyntheticPNG(at: inputPNG, width: 16, height: 16)

        // Try generating a real WebP via ImageConverterService; fall back to a valid minimal 1x1 lossless WebP payload.
        do {
            try await ImageConverterService.convert(
                inputURL: inputPNG,
                outputURL: inputWebP,
                sourceFormat: FormatRegistry.png,
                targetFormat: FormatRegistry.webp,
                preset: .balanced,
                customBinaryPaths: [:]
            )
        } catch {
            // Minimal valid 1x1 lossless WebP image (VP8L)
            let minimalWebPBase64 = "UklGRh4AAABXRUJQVlA4TBEAAAAvAAAAAAfQ//73v/+BiOh/AAA="
            guard let webpData = Data(base64Encoded: minimalWebPBase64) else {
                throw XCTSkip("Could not construct synthetic WebP fixture.")
            }
            try webpData.write(to: inputWebP)
        }

        try await Self.verifyStageAndBatchConversion(inputs: [inputPNG, inputWebP], outputDir: outDir)

        let created = try FileManager.default.contentsOfDirectory(
            at: outDir,
            includingPropertiesForKeys: nil
        )
        let jpgFiles = created.filter { $0.pathExtension.lowercased() == "jpg" }
        XCTAssertEqual(jpgFiles.count, 2, "Expected 2 distinct JPG outputs, found: \(jpgFiles.map(\.lastPathComponent))")
        XCTAssertEqual(Set(jpgFiles.map(\.lastPathComponent)).count, 2)
    }

    // MARK: - Image Conversions

    func testImageConversionsFromSyntheticPNG() async throws {
        let inputPNG = tempDir.appendingPathComponent("input.png")
        try makeSyntheticPNG(at: inputPNG, width: 32, height: 32)

        // JPG (check FF D8 header)
        let outputJPG = tempDir.appendingPathComponent("output.jpg")
        try await ImageConverterService.convert(
            inputURL: inputPNG,
            outputURL: outputJPG,
            sourceFormat: FormatRegistry.png,
            targetFormat: FormatRegistry.jpg,
            preset: .balanced,
            customBinaryPaths: [:]
        )
        let jpgData = try Data(contentsOf: outputJPG)
        XCTAssertGreaterThan(jpgData.count, 2)
        XCTAssertEqual(jpgData[0], 0xFF)
        XCTAssertEqual(jpgData[1], 0xD8)

        // TIFF
        let outputTIFF = tempDir.appendingPathComponent("output.tiff")
        try await ImageConverterService.convert(
            inputURL: inputPNG,
            outputURL: outputTIFF,
            sourceFormat: FormatRegistry.png,
            targetFormat: FormatRegistry.tiff,
            preset: .lossless,
            customBinaryPaths: [:]
        )
        let tiffData = try Data(contentsOf: outputTIFF)
        XCTAssertGreaterThan(tiffData.count, 4)
        let tiffHeader = Data(tiffData.prefix(4))
        XCTAssertTrue(
            tiffHeader == Data([0x49, 0x49, 0x2A, 0x00]) || tiffHeader == Data([0x4D, 0x4D, 0x00, 0x2A]),
            "Expected valid TIFF magic bytes"
        )

        // BMP
        let outputBMP = tempDir.appendingPathComponent("output.bmp")
        try await ImageConverterService.convert(
            inputURL: inputPNG,
            outputURL: outputBMP,
            sourceFormat: FormatRegistry.png,
            targetFormat: FormatRegistry.bmp,
            preset: .balanced,
            customBinaryPaths: [:]
        )
        let bmpData = try Data(contentsOf: outputBMP)
        XCTAssertGreaterThan(bmpData.count, 2)
        XCTAssertEqual(String(data: bmpData.prefix(2), encoding: .ascii), "BM")

        // ICO (check 00 00 01 00 header bytes)
        let outputICO = tempDir.appendingPathComponent("output.ico")
        try await ImageConverterService.convert(
            inputURL: inputPNG,
            outputURL: outputICO,
            sourceFormat: FormatRegistry.png,
            targetFormat: FormatRegistry.ico,
            preset: .balanced,
            customBinaryPaths: [:]
        )
        let icoData = try Data(contentsOf: outputICO)
        XCTAssertGreaterThan(icoData.count, 22)
        XCTAssertEqual(Array(icoData.prefix(4)), [0x00, 0x00, 0x01, 0x00])

        // PDF (check %PDF magic bytes)
        let outputPDF = tempDir.appendingPathComponent("output.pdf")
        try await ImageConverterService.convert(
            inputURL: inputPNG,
            outputURL: outputPDF,
            sourceFormat: FormatRegistry.png,
            targetFormat: FormatRegistry.pdf,
            preset: .balanced,
            customBinaryPaths: [:]
        )
        let pdfData = try Data(contentsOf: outputPDF)
        XCTAssertGreaterThan(pdfData.count, 4)
        XCTAssertEqual(String(data: pdfData.prefix(4), encoding: .ascii), "%PDF")
    }

    func testImageConversionPNGToWebP() async throws {
        let inputPNG = tempDir.appendingPathComponent("webp-input.png")
        try makeSyntheticPNG(at: inputPNG, width: 32, height: 32)
        let outputWebP = tempDir.appendingPathComponent("output.webp")

        do {
            try await ImageConverterService.convert(
                inputURL: inputPNG,
                outputURL: outputWebP,
                sourceFormat: FormatRegistry.png,
                targetFormat: FormatRegistry.webp,
                preset: .balanced,
                customBinaryPaths: [:]
            )
            let data = try Data(contentsOf: outputWebP)
            XCTAssertFalse(data.isEmpty, "Expected non-empty WebP output when encoder is available")
        } catch let error as ConverterError {
            if case let .binaryMissing(name, hint) = error {
                XCTAssertFalse(name.isEmpty)
                XCTAssertFalse(hint.isEmpty)
            } else {
                XCTFail("Expected ConverterError.binaryMissing when WebP encoder is unavailable, got: \(error)")
            }
        }
    }

    // MARK: - Document Conversions

    func testMarkdownToHTMLAndTXT() async throws {
        let inputMD = tempDir.appendingPathComponent("note.md")
        let markdown = """
        # Hello Notch

        This is **bold** text with `inline_code`.
        """
        try markdown.write(to: inputMD, atomically: true, encoding: .utf8)

        let outputHTML = tempDir.appendingPathComponent("note.html")
        try await DocumentConverterService.convert(
            inputURL: inputMD,
            outputURL: outputHTML,
            sourceFormat: FormatRegistry.md,
            targetFormat: FormatRegistry.html,
            customBinaryPaths: [:]
        )
        let html = try String(contentsOf: outputHTML, encoding: .utf8)
        XCTAssertTrue(html.contains("<h1"))
        XCTAssertTrue(html.contains("Hello Notch"))
        XCTAssertTrue(html.contains("<strong>bold</strong>"))
        XCTAssertTrue(html.contains("<code>inline_code</code>"))

        let outputTXT = tempDir.appendingPathComponent("note.txt")
        try await DocumentConverterService.convert(
            inputURL: inputMD,
            outputURL: outputTXT,
            sourceFormat: FormatRegistry.md,
            targetFormat: FormatRegistry.txt,
            customBinaryPaths: [:]
        )
        let txt = try String(contentsOf: outputTXT, encoding: .utf8)
        XCTAssertTrue(txt.contains("Hello Notch"))
        XCTAssertTrue(txt.contains("bold"))
        XCTAssertTrue(txt.contains("inline_code"))
        XCTAssertFalse(txt.contains("<strong>"))
    }

    func testJSONYAMLRoundTrip() async throws {
        let inputJSON = tempDir.appendingPathComponent("sample.json")
        let intermediateYAML = tempDir.appendingPathComponent("sample.yaml")
        let outputJSON = tempDir.appendingPathComponent("roundtrip.json")

        let sourceJSON = """
        {
          "name": "TibaTibaNotch",
          "version": 1,
          "ratio": 2.5,
          "enabled": true,
          "disabled": false,
          "nothing": null,
          "tags": ["macos", "notch", "swift"],
          "nested": {
            "count": 42,
            "items": [
              {"id": "a", "active": true},
              {"id": "b", "active": false}
            ]
          }
        }
        """
        try sourceJSON.write(to: inputJSON, atomically: true, encoding: .utf8)

        try await DocumentConverterService.convert(
            inputURL: inputJSON,
            outputURL: intermediateYAML,
            sourceFormat: FormatRegistry.json,
            targetFormat: FormatRegistry.yaml,
            customBinaryPaths: [:]
        )
        let yaml = try String(contentsOf: intermediateYAML, encoding: .utf8)
        XCTAssertFalse(yaml.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

        try await DocumentConverterService.convert(
            inputURL: intermediateYAML,
            outputURL: outputJSON,
            sourceFormat: FormatRegistry.yaml,
            targetFormat: FormatRegistry.json,
            customBinaryPaths: [:]
        )

        let originalObject = try JSONSerialization.jsonObject(with: Data(sourceJSON.utf8)) as? NSDictionary
        let roundTrippedObject = try JSONSerialization.jsonObject(with: Data(contentsOf: outputJSON)) as? NSDictionary
        XCTAssertNotNil(originalObject)
        XCTAssertNotNil(roundTrippedObject)
        XCTAssertEqual(originalObject, roundTrippedObject)

        // Verify boolean vs numeric type preservation explicitly.
        if let enabledVal = roundTrippedObject?["enabled"] as? NSNumber {
            XCTAssertEqual(CFGetTypeID(enabledVal), CFBooleanGetTypeID())
            XCTAssertTrue(enabledVal.boolValue)
        } else {
            XCTFail("Expected boolean value for key 'enabled'")
        }
        XCTAssertTrue(roundTrippedObject?["nothing"] is NSNull)
    }

    func testCSVJSONRoundTripWithQuotedComma() async throws {
        let inputCSV = tempDir.appendingPathComponent("people.csv")
        let intermediateJSON = tempDir.appendingPathComponent("people.json")
        let outputCSV = tempDir.appendingPathComponent("people-roundtrip.csv")

        let csvContent = """
        city,name,role
        "Jakarta, Indonesia",Rina,Engineer
        "Tokyo, Japan",Kenji,Designer
        """
        try csvContent.write(to: inputCSV, atomically: true, encoding: .utf8)

        try await DocumentConverterService.convert(
            inputURL: inputCSV,
            outputURL: intermediateJSON,
            sourceFormat: FormatRegistry.csv,
            targetFormat: FormatRegistry.json,
            customBinaryPaths: [:]
        )

        let records = try JSONSerialization.jsonObject(with: Data(contentsOf: intermediateJSON)) as? [[String: Any]]
        XCTAssertEqual(records?.count, 2)
        XCTAssertEqual(records?.first?["city"] as? String, "Jakarta, Indonesia")
        XCTAssertEqual(records?.first?["name"] as? String, "Rina")
        XCTAssertEqual(records?.last?["city"] as? String, "Tokyo, Japan")

        try await DocumentConverterService.convert(
            inputURL: intermediateJSON,
            outputURL: outputCSV,
            sourceFormat: FormatRegistry.json,
            targetFormat: FormatRegistry.csv,
            customBinaryPaths: [:]
        )
        let roundTrippedCSV = try String(contentsOf: outputCSV, encoding: .utf8)
        XCTAssertTrue(roundTrippedCSV.contains("\"Jakarta, Indonesia\""))
        XCTAssertTrue(roundTrippedCSV.contains("\"Tokyo, Japan\""))
        XCTAssertTrue(roundTrippedCSV.contains("Rina"))
        XCTAssertTrue(roundTrippedCSV.contains("Kenji"))
    }

    func testCSVXLSXRoundTrip() async throws {
        let inputCSV = tempDir.appendingPathComponent("table.csv")
        let intermediateXLSX = tempDir.appendingPathComponent("table.xlsx")
        let outputCSV = tempDir.appendingPathComponent("table-roundtrip.csv")

        let csvContent = "item,location,qty\nWidget,\"Bandung, ID\",12\nGadget,Surabaya,5\n"
        try csvContent.write(to: inputCSV, atomically: true, encoding: .utf8)

        try await DocumentConverterService.convert(
            inputURL: inputCSV,
            outputURL: intermediateXLSX,
            sourceFormat: FormatRegistry.csv,
            targetFormat: FormatRegistry.xlsx,
            customBinaryPaths: [:]
        )
        let xlsxData = try Data(contentsOf: intermediateXLSX)
        XCTAssertGreaterThan(xlsxData.count, 4)
        XCTAssertEqual(Array(xlsxData.prefix(2)), [0x50, 0x4B], "XLSX should be a valid ZIP container (PK header)")

        try await DocumentConverterService.convert(
            inputURL: intermediateXLSX,
            outputURL: outputCSV,
            sourceFormat: FormatRegistry.xlsx,
            targetFormat: FormatRegistry.csv,
            customBinaryPaths: [:]
        )
        let normalized = try String(contentsOf: outputCSV, encoding: .utf8)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let expected = csvContent.trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(normalized, expected)
    }

    func testTXTPDFRoundTrip() async throws {
        let phrase = "TibaTibaNotch PDFKit verification 2026"
        let inputTXT = tempDir.appendingPathComponent("hello.txt")
        let pdfURL = tempDir.appendingPathComponent("hello.pdf")
        let extractedTXT = tempDir.appendingPathComponent("extracted.txt")

        try "\(phrase)\nSecond line of text.".write(to: inputTXT, atomically: true, encoding: .utf8)

        try await DocumentConverterService.convert(
            inputURL: inputTXT,
            outputURL: pdfURL,
            sourceFormat: FormatRegistry.txt,
            targetFormat: FormatRegistry.pdf,
            customBinaryPaths: [:]
        )
        let pdfData = try Data(contentsOf: pdfURL)
        XCTAssertEqual(String(data: pdfData.prefix(4), encoding: .ascii), "%PDF")

        try await DocumentConverterService.convert(
            inputURL: pdfURL,
            outputURL: extractedTXT,
            sourceFormat: FormatRegistry.pdf,
            targetFormat: FormatRegistry.txt,
            customBinaryPaths: [:]
        )
        let extracted = try String(contentsOf: extractedTXT, encoding: .utf8)
        XCTAssertTrue(extracted.contains(phrase), "Expected extracted PDF text to contain '\(phrase)', got: \(extracted)")
    }

    // MARK: - Archive Conversions

    func testZIPCompressAndExtractRoundTrip() async throws {
        let (fileA, fileB, contentA, contentB) = try makeTwoSampleFiles()
        let zipURL = tempDir.appendingPathComponent("archive.zip")
        let extractDir = tempDir.appendingPathComponent("unzipped", isDirectory: true)

        try await ArchiveConverterService.compress(
            inputURLs: [fileA, fileB],
            outputURL: zipURL,
            targetFormat: FormatRegistry.zip,
            preset: .balanced,
            customBinaryPaths: [:]
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: zipURL.path))

        let outDir = try await ArchiveConverterService.extract(
            archiveURL: zipURL,
            outputDirectory: extractDir,
            sourceFormat: FormatRegistry.zip,
            customBinaryPaths: [:]
        )
        XCTAssertEqual(outDir, extractDir)
        XCTAssertEqual(try String(contentsOf: extractDir.appendingPathComponent(fileA.lastPathComponent), encoding: .utf8), contentA)
        XCTAssertEqual(try String(contentsOf: extractDir.appendingPathComponent(fileB.lastPathComponent), encoding: .utf8), contentB)
    }

    func testTarGzCompressAndExtractRoundTrip() async throws {
        let (fileA, fileB, contentA, contentB) = try makeTwoSampleFiles()
        let tarGzURL = tempDir.appendingPathComponent("archive.tar.gz")
        let extractDir = tempDir.appendingPathComponent("untarred", isDirectory: true)

        try await ArchiveConverterService.compress(
            inputURLs: [fileA, fileB],
            outputURL: tarGzURL,
            targetFormat: FormatRegistry.tarGz,
            preset: .balanced,
            customBinaryPaths: [:]
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: tarGzURL.path))

        let outDir = try await ArchiveConverterService.extract(
            archiveURL: tarGzURL,
            outputDirectory: extractDir,
            sourceFormat: FormatRegistry.tarGz,
            customBinaryPaths: [:]
        )
        XCTAssertEqual(outDir, extractDir)
        XCTAssertEqual(try String(contentsOf: extractDir.appendingPathComponent(fileA.lastPathComponent), encoding: .utf8), contentA)
        XCTAssertEqual(try String(contentsOf: extractDir.appendingPathComponent(fileB.lastPathComponent), encoding: .utf8), contentB)
    }

    func testSevenZMissingBinaryThrowsActionableError() async throws {
        if BinaryLocator.locate("7zz") != nil {
            throw XCTSkip("7zz is installed on this host; skipping missing-binary assertion.")
        }

        let (fileA, _, _, _) = try makeTwoSampleFiles()
        let out7z = tempDir.appendingPathComponent("archive.7z")

        do {
            try await ArchiveConverterService.compress(
                inputURLs: [fileA],
                outputURL: out7z,
                targetFormat: FormatRegistry.sevenZ,
                preset: .balanced,
                customBinaryPaths: [:]
            )
            XCTFail("Expected ConverterError.binaryMissing for 7zz")
        } catch let error as ConverterError {
            if case let .binaryMissing(name, hint) = error {
                XCTAssertEqual(name, "7zz")
                XCTAssertTrue(hint.contains("brew install sevenzip"), "Unexpected hint: \(hint)")
            } else {
                XCTFail("Expected ConverterError.binaryMissing, got: \(error)")
            }
        }
    }

    // MARK: - Media File Conversions (ffmpeg)

    func testAudioConversionsWAVToMP3_M4A_FLAC() async throws {
        guard let ffmpegPath = BinaryLocator.locate("ffmpeg") else {
            throw XCTSkip("ffmpeg is not installed on this host.")
        }

        let inputWAV = tempDir.appendingPathComponent("sine.wav")
        let genResult = try await ConverterProcessRunner.run(
            executablePath: ffmpegPath,
            arguments: ["-y", "-f", "lavfi", "-i", "sine=frequency=440:duration=1", inputWAV.path]
        )
        XCTAssertEqual(genResult.exitCode, 0, "ffmpeg failed to synthesize WAV: \(genResult.stderr)")

        let targets: [(FileFormat, String)] = [
            (FormatRegistry.mp3, "out.mp3"),
            (FormatRegistry.m4a, "out.m4a"),
            (FormatRegistry.flac, "out.flac")
        ]

        for (format, filename) in targets {
            let outputURL = tempDir.appendingPathComponent(filename)
            let collector = ProgressCollector()
            try await MediaFileConverterService.convert(
                inputURL: inputWAV,
                outputURL: outputURL,
                sourceFormat: FormatRegistry.wav,
                targetFormat: format,
                preset: .balanced,
                customBinaryPaths: [:],
                onProgress: { value in
                    collector.record(value)
                }
            )
            let data = try Data(contentsOf: outputURL)
            XCTAssertFalse(data.isEmpty, "Expected non-empty \(format.displayName) output")
            XCTAssertFalse(collector.values.isEmpty, "Expected progress callback for \(format.displayName)")
            XCTAssertEqual(collector.values.last ?? 0, 1.0, accuracy: 0.001)
        }
    }

    func testVideoConversionsMP4ToMOVAndGIF() async throws {
        guard let ffmpegPath = BinaryLocator.locate("ffmpeg") else {
            throw XCTSkip("ffmpeg is not installed on this host.")
        }

        let inputMP4 = tempDir.appendingPathComponent("testsrc.mp4")
        let genResult = try await ConverterProcessRunner.run(
            executablePath: ffmpegPath,
            arguments: [
                "-y",
                "-f", "lavfi",
                "-i", "testsrc=duration=1:size=160x120:rate=10",
                "-pix_fmt", "yuv420p",
                inputMP4.path
            ]
        )
        XCTAssertEqual(genResult.exitCode, 0, "ffmpeg failed to synthesize MP4: \(genResult.stderr)")

        // MP4 -> MOV
        let outputMOV = tempDir.appendingPathComponent("out.mov")
        let movCollector = ProgressCollector()
        try await MediaFileConverterService.convert(
            inputURL: inputMP4,
            outputURL: outputMOV,
            sourceFormat: FormatRegistry.mp4,
            targetFormat: FormatRegistry.mov,
            preset: .balanced,
            customBinaryPaths: [:],
            onProgress: { value in
                movCollector.record(value)
            }
        )
        XCTAssertFalse(try Data(contentsOf: outputMOV).isEmpty)
        XCTAssertFalse(movCollector.values.isEmpty)

        // MP4 -> GIF (2-pass palette)
        let outputGIF = tempDir.appendingPathComponent("out.gif")
        let gifCollector = ProgressCollector()
        try await MediaFileConverterService.convert(
            inputURL: inputMP4,
            outputURL: outputGIF,
            sourceFormat: FormatRegistry.mp4,
            targetFormat: FormatRegistry.gif,
            preset: .webOptimized,
            customBinaryPaths: [:],
            onProgress: { value in
                gifCollector.record(value)
            }
        )
        let gifData = try Data(contentsOf: outputGIF)
        XCTAssertGreaterThan(gifData.count, 6)
        let header = String(data: gifData.prefix(6), encoding: .ascii)
        XCTAssertTrue(header == "GIF89a" || header == "GIF87a", "Unexpected GIF header: \(String(describing: header))")
        XCTAssertFalse(gifCollector.values.isEmpty)
    }

    // MARK: - ConverterManager

    func testResolveOutputURLCollisionAvoidance() async throws {
        let dir = try XCTUnwrap(tempDir)
        try await Self.verifyResolveOutputURLCollisionAvoidance(tempDir: dir)
    }

    @MainActor
    private static func verifyResolveOutputURLCollisionAvoidance(tempDir: URL) throws {
        let suiteName = "test.tibatibanotch.converter.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settingsStore = SettingsStore(userDefaults: defaults)
        settingsStore.settings.converterOutputLocation = .custom(tempDir.path)

        let manager = ConverterManager(settingsStore: settingsStore)
        let sourceURL = tempDir.appendingPathComponent("sample.png")

        // Create sample.jpg -> expect sample (2).jpg
        let firstExisting = tempDir.appendingPathComponent("sample.jpg")
        try Data([0xFF, 0xD8]).write(to: firstExisting)

        let resolved2 = try manager.resolveOutputURL(
            for: sourceURL,
            targetFormat: FormatRegistry.jpg,
            isExtract: false
        )
        XCTAssertEqual(resolved2.lastPathComponent, "sample (2).jpg")

        // Create sample (2).jpg -> expect sample (3).jpg
        try Data([0xFF, 0xD8]).write(to: resolved2)
        let resolved3 = try manager.resolveOutputURL(
            for: sourceURL,
            targetFormat: FormatRegistry.jpg,
            isExtract: false
        )
        XCTAssertEqual(resolved3.lastPathComponent, "sample (3).jpg")
    }

    func testStageAndBatchConversion() async throws {
        let dir = try XCTUnwrap(tempDir)
        let png1 = dir.appendingPathComponent("one.png")
        let png2 = dir.appendingPathComponent("two.png")
        try makeSyntheticPNG(at: png1, width: 16, height: 16)
        try makeSyntheticPNG(at: png2, width: 24, height: 24)
        let outDir = dir.appendingPathComponent("outputs", isDirectory: true)

        try await Self.verifyStageAndBatchConversion(inputs: [png1, png2], outputDir: outDir)
    }

    @MainActor
    private static func verifyStageAndBatchConversion(inputs: [URL], outputDir: URL) async throws {
        let suiteName = "test.tibatibanotch.converter.batch.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settingsStore = SettingsStore(userDefaults: defaults)
        settingsStore.settings.converterOutputLocation = .custom(outputDir.path)

        let manager = ConverterManager(settingsStore: settingsStore)
        manager.stageFiles(inputs)
        XCTAssertEqual(manager.stagedURLs.count, inputs.count)

        manager.selectedTargetFormat = FormatRegistry.jpg
        manager.startBatchConversion()
        XCTAssertTrue(manager.stagedURLs.isEmpty)
        XCTAssertEqual(manager.jobs.count, inputs.count)

        let deadline = Date().addingTimeInterval(10.0)
        while manager.isConverting && Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        XCTAssertFalse(manager.isConverting, "Batch conversion did not finish before timeout")
        for job in manager.jobs {
            if case let .completed(url) = job.status {
                XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "Expected output file at \(url.path)")
                XCTAssertGreaterThan(try Data(contentsOf: url).count, 0)
            } else {
                XCTFail("Expected job to complete, got status: \(job.status)")
            }
        }
    }

    // MARK: - MediaControllerManager & YouTubeMusicProvider

    func testMediaControllerPriorityAndManualSelection() async throws {
        try await Self.verifyMediaControllerPriorityAndManualSelection()
    }

    @MainActor
    private static func verifyMediaControllerPriorityAndManualSelection() async throws {
        let suiteName = "test.tibatibanotch.media.priority.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let appState = AppState()
        let settingsStore = SettingsStore(userDefaults: defaults)
        settingsStore.settings.mediaPriority = [.appleMusic, .spotify, .youtubeMusic]

        let mockApple = MockMediaProvider(source: .appleMusic)
        let mockSpotify = MockMediaProvider(source: .spotify)
        let mockYT = MockMediaProvider(source: .youtubeMusic)

        mockApple.currentTrack = MediaTrack(title: "AM Paused", artist: "A", isPlaying: false, source: .appleMusic)
        mockSpotify.currentTrack = MediaTrack(title: "SP Playing", artist: "B", isPlaying: true, source: .spotify)
        mockYT.currentTrack = MediaTrack(title: "YT Paused", artist: "C", isPlaying: false, source: .youtubeMusic)

        let manager = MediaControllerManager(
            appState: appState,
            settingsStore: settingsStore,
            customProviders: [
                .appleMusic: mockApple,
                .spotify: mockSpotify,
                .youtubeMusic: mockYT
            ]
        )

        await manager.refreshAll()
        // Playing lower-priority source beats paused higher-priority source.
        XCTAssertEqual(manager.activeSource, .spotify)
        XCTAssertEqual(manager.activeTrack?.title, "SP Playing")

        // When both are playing, higher priority in settings wins.
        mockApple.currentTrack = MediaTrack(title: "AM Playing", artist: "A", isPlaying: true, source: .appleMusic)
        await manager.refreshAll()
        XCTAssertEqual(manager.activeSource, .appleMusic)
        XCTAssertEqual(manager.activeTrack?.title, "AM Playing")

        // Reordering priority changes automatic winner.
        settingsStore.settings.mediaPriority = [.spotify, .appleMusic, .youtubeMusic]
        manager.recomputeActiveSource()
        XCTAssertEqual(manager.activeSource, .spotify)

        // Manual selection overrides automatic priority.
        manager.selectSource(.youtubeMusic)
        XCTAssertEqual(manager.activeSource, .youtubeMusic)
        XCTAssertEqual(manager.activeTrack?.title, "YT Paused")

        manager.stop()
    }

    func testMediaControllerAutoHideWhenPaused() async throws {
        try await Self.verifyMediaControllerAutoHideWhenPaused()
    }

    @MainActor
    private static func verifyMediaControllerAutoHideWhenPaused() async throws {
        let suiteName = "test.tibatibanotch.media.autohide.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let appState = AppState()
        let settingsStore = SettingsStore(userDefaults: defaults)
        settingsStore.settings.autoHideMediaWhenPaused = true

        let mockApple = MockMediaProvider(source: .appleMusic)
        mockApple.currentTrack = MediaTrack(title: "Paused Song", artist: "Artist", isPlaying: false, source: .appleMusic)

        let manager = MediaControllerManager(
            appState: appState,
            settingsStore: settingsStore,
            customProviders: [
                .appleMusic: mockApple,
                .spotify: MockMediaProvider(source: .spotify),
                .youtubeMusic: MockMediaProvider(source: .youtubeMusic)
            ]
        )

        await manager.refreshAll()
        XCTAssertFalse(appState.isMediaPlaying, "Paused track should hide media indicator when autoHideMediaWhenPaused is true")

        settingsStore.settings.autoHideMediaWhenPaused = false
        manager.recomputeActiveSource()
        XCTAssertTrue(appState.isMediaPlaying, "Loaded paused track should keep isMediaPlaying true when autoHideMediaWhenPaused is false")

        manager.stop()
    }

    func testYouTubeMusicBridgePayloadAndFIFOCommandDrain() async {
        await Self.verifyYouTubeMusicBridgePayloadAndFIFOCommandDrain()
    }

    @MainActor
    private static func verifyYouTubeMusicBridgePayloadAndFIFOCommandDrain() async {
        let provider = YouTubeMusicProvider()
        XCTAssertFalse(provider.isBridgeConnected)

        let payload = YTMusicBridgePayload(
            title: "Midnight City",
            artist: "M83",
            album: "Hurry Up, We're Dreaming",
            artworkURL: nil,
            duration: 243.0,
            position: 12.5,
            isPlaying: true,
            tabURL: "https://music.youtube.com/watch?v=123",
            timestamp: 1_700_000_000
        )

        let initialDrained = provider.ingestBridgePayload(payload)
        XCTAssertTrue(initialDrained.isEmpty)
        XCTAssertTrue(provider.isBridgeConnected)
        XCTAssertTrue(provider.isAvailable)
        XCTAssertEqual(provider.currentTrack?.title, "Midnight City")
        XCTAssertEqual(provider.currentTrack?.artist, "M83")
        XCTAssertEqual(provider.currentTrack?.album, "Hurry Up, We're Dreaming")
        XCTAssertEqual(provider.currentTrack?.duration ?? 0, 243.0, accuracy: 0.001)
        XCTAssertEqual(provider.currentTrack?.position ?? 0, 12.5, accuracy: 0.001)
        XCTAssertEqual(provider.currentTrack?.isPlaying, true)
        XCTAssertEqual(provider.currentTrack?.source, .youtubeMusic)

        await provider.send(.playPause)
        await provider.send(.next)
        await provider.send(.seek(42.5))

        let drained = provider.ingestBridgePayload(payload)
        XCTAssertEqual(drained, ["play_pause", "next", "seek:42.50"])

        let secondDrain = provider.ingestBridgePayload(payload)
        XCTAssertTrue(secondDrain.isEmpty)

        provider.stopObserving()
    }

    func testYouTubeMusicWaitForBridgeCommandsWakesImmediately() async {
        await Self.verifyYouTubeMusicWaitForBridgeCommandsWakesImmediately()
    }

    @MainActor
    private static func verifyYouTubeMusicWaitForBridgeCommandsWakesImmediately() async {
        let provider = YouTubeMusicProvider()
        let payload = YTMusicBridgePayload(
            title: "Instant Track",
            artist: "Test Artist",
            album: "Test Album",
            artworkURL: nil,
            duration: 180.0,
            position: 5.0,
            isPlaying: true,
            tabURL: "https://music.youtube.com/watch?v=456",
            timestamp: 1_700_000_000
        )

        _ = provider.ingestBridgePayload(payload)
        XCTAssertTrue(provider.isBridgeConnected)

        let startedAt = CFAbsoluteTimeGetCurrent()
        let waiterTask = Task {
            await provider.waitForBridgeCommands(timeoutSeconds: 5.0)
        }

        try? await Task.sleep(nanoseconds: 50_000_000)
        await provider.send(.playPause)

        let commands = await waiterTask.value
        let elapsed = CFAbsoluteTimeGetCurrent() - startedAt

        XCTAssertEqual(commands, ["play_pause"])
        XCTAssertLessThan(elapsed, 0.5, "Expected long-poll waiter to wake immediately, took \(elapsed)s")

        provider.stopObserving()
    }

    func testYouTubeMusicBrowserClassification() {
        // Chromium family
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "com.google.Chrome", appName: "Google Chrome"), .chromium)
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "com.google.Chrome.canary", appName: "Google Chrome Canary"), .chromium)
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "company.thebrowser.Browser", appName: "Arc"), .chromium)
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "com.brave.Browser", appName: "Brave Browser"), .chromium)
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "com.microsoft.edgemac", appName: "Microsoft Edge"), .chromium)
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "com.vivaldi.Vivaldi", appName: "Vivaldi"), .chromium)
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "com.operasoftware.Opera", appName: "Opera"), .chromium)
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "com.operasoftware.OperaGX", appName: "Opera GX"), .chromium)
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "company.thebrowser.dia", appName: "Dia"), .chromium)
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "com.example.customdia", appName: "Dia"), .chromium)
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "ai.perplexity.comet", appName: "Comet"), .chromium)

        // Safari / WebKit scripting family
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "com.apple.Safari", appName: "Safari"), .safari)
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "com.apple.SafariTechnologyPreview", appName: "Safari Technology Preview"), .safari)
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "com.kagi.kagimacOS", appName: "Orion"), .safari)

        // Non-AppleScript-JS browsers
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "org.mozilla.firefox", appName: "Firefox"), .other)
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "app.zen-browser.zen", appName: "Zen Browser"), .other)
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "io.gitlab.librewolf-community.librewolf", appName: "LibreWolf"), .other)
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "one.ablaze.floorp", appName: "Floorp"), .other)
        XCTAssertEqual(YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "com.duckduckgo.macos.browser", appName: "DuckDuckGo"), .other)

        // Unknown browser fallback via .sdef content
        let chromiumSdef = #"<command name="execute" code="CrSuExJa"><parameter name="javascript" code="JvSc" type="text"/></command>"#
        let safariSdef = #"<command name="do JavaScript" code="sfriDoJS"><direct-parameter type="text"/></command>"#
        let genericSdef = #"<command name="open location" code="GURLGURL"/>"#

        XCTAssertEqual(
            YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "com.example.chromiumfork", appName: "CustomChrome", sdefContent: chromiumSdef),
            .chromium
        )
        XCTAssertEqual(
            YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "com.example.webkitfork", appName: "CustomWebKit", sdefContent: safariSdef),
            .safari
        )
        XCTAssertEqual(
            YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "com.example.otherbrowser", appName: "CustomOther", sdefContent: genericSdef),
            .other
        )
        XCTAssertEqual(
            YouTubeMusicProvider.classifyBrowser(bundleIdentifier: "com.example.unknown", appName: "UnknownBrowser", sdefContent: nil),
            .other
        )
    }

    func testYouTubeMusicWindowAndTabTitleParsing() {
        XCTAssertEqual(
            YouTubeMusicProvider.parseWindowOrTabTitle("Blinding Lights - YouTube Music"),
            "Blinding Lights"
        )
        XCTAssertEqual(
            YouTubeMusicProvider.parseWindowOrTabTitle("Song Title – YouTube Music - Google Chrome"),
            "Song Title"
        )
        XCTAssertEqual(
            YouTubeMusicProvider.parseWindowOrTabTitle("Track Name — YouTube Music — Mozilla Firefox"),
            "Track Name"
        )
        XCTAssertNil(YouTubeMusicProvider.parseWindowOrTabTitle("YouTube Music"))
        XCTAssertNil(YouTubeMusicProvider.parseWindowOrTabTitle(""))
        XCTAssertNil(YouTubeMusicProvider.parseWindowOrTabTitle("YouTube Music - Zen Browser"))
        XCTAssertNil(YouTubeMusicProvider.parseWindowOrTabTitle("Regular Webpage - Google Chrome"))
    }

    func testChromeWindowTitleParsingAndAudioPlayingHint() {
        XCTAssertEqual(
            YouTubeMusicProvider.parseWindowOrTabTitle("Shape of My Heart - YouTube Music - Google Chrome"),
            "Shape of My Heart"
        )
        XCTAssertFalse(
            YouTubeMusicProvider.detectTitleAudioPlayingHint("Shape of My Heart - YouTube Music - Google Chrome")
        )

        XCTAssertEqual(
            YouTubeMusicProvider.parseWindowOrTabTitle("Shape of My Heart - YouTube Music - Audio playing - Google Chrome - Naufal"),
            "Shape of My Heart"
        )
        XCTAssertTrue(
            YouTubeMusicProvider.detectTitleAudioPlayingHint("Shape of My Heart - YouTube Music - Audio playing - Google Chrome - Naufal")
        )

        XCTAssertEqual(
            YouTubeMusicProvider.parseWindowOrTabTitle("▶ Shape of My Heart - YouTube Music"),
            "Shape of My Heart"
        )
        XCTAssertTrue(
            YouTubeMusicProvider.detectTitleAudioPlayingHint("▶ Shape of My Heart - YouTube Music")
        )

        XCTAssertEqual(
            YouTubeMusicProvider.parseWindowOrTabTitle("(2) Shape of My Heart - YouTube Music"),
            "Shape of My Heart"
        )
        XCTAssertFalse(
            YouTubeMusicProvider.detectTitleAudioPlayingHint("(2) Shape of My Heart - YouTube Music")
        )

        XCTAssertEqual(
            YouTubeMusicProvider.parseWindowOrTabTitle("🔊 Shape of My Heart - YouTube Music"),
            "Shape of My Heart"
        )
        XCTAssertTrue(
            YouTubeMusicProvider.detectTitleAudioPlayingHint("🔊 Shape of My Heart - YouTube Music")
        )

        XCTAssertEqual(
            YouTubeMusicProvider.parseWindowOrTabTitle("❚❚ Shape of My Heart - YouTube Music"),
            "Shape of My Heart"
        )
        XCTAssertFalse(
            YouTubeMusicProvider.detectTitleAudioPlayingHint("❚❚ Shape of My Heart - YouTube Music")
        )

        XCTAssertNil(YouTubeMusicProvider.parseWindowOrTabTitle("YouTube Music - Google Chrome"))
        XCTAssertFalse(YouTubeMusicProvider.detectTitleAudioPlayingHint("YouTube Music - Google Chrome"))
    }

    func testAppleScriptAutomationDeniedErrorDetection() {
        XCTAssertTrue(
            AppleScriptRunner.isAutomationDeniedError(stderr: "execution error: Google Chrome got an error: Not authorized to send Apple events to Google Chrome. (-1743)")
        )
        XCTAssertTrue(
            AppleScriptRunner.isAutomationDeniedError(stderr: "osascript error (-1743)")
        )
        XCTAssertTrue(
            AppleScriptRunner.isAutomationDeniedError(stderr: "Not authorized to send Apple events to Google Chrome.")
        )
        XCTAssertFalse(
            AppleScriptRunner.isAutomationDeniedError(stderr: "Executing JavaScript through AppleScript is turned off.")
        )
        XCTAssertFalse(AppleScriptRunner.isAutomationDeniedError(stderr: ""))
        XCTAssertFalse(AppleScriptRunner.isAutomationDeniedError(stderr: nil))
    }

    func testAppleScriptRunnerSupportsUserInitiatedQoS() async {
        let result = await AppleScriptRunner.runDetailed(
            "return \"ok\"",
            timeoutSeconds: 2.0,
            qualityOfService: .userInitiated
        )
        XCTAssertEqual(result.output, "ok")
        XCTAssertEqual(result.exitStatus, 0)
        XCTAssertFalse(result.timedOut)
    }

    func testYouTubeMusicJavascriptCommandWithStateProbeForAllCommands() {
        let probeCommands: [MediaCommand] = [.playPause, .play, .pause, .seek(42.5)]
        for command in probeCommands {
            let js = YouTubeMusicProvider.javascriptCommandWithStateProbe(for: command)
            XCTAssertFalse(js.isEmpty, "Expected non-empty JS for \(command)")
            XCTAssertTrue(js.hasPrefix("(function(){"), "Expected IIFE prefix for \(command)")
            XCTAssertTrue(js.hasSuffix("})()"), "Expected IIFE suffix for \(command)")
            XCTAssertTrue(js.contains("navigator.mediaSession"), "Expected state probe in JS for \(command)")
            XCTAssertTrue(js.contains(#"const sep='\x1f'"#), "Expected unit separator in JS for \(command)")
            XCTAssertTrue(js.contains("playing?'playing':'paused'"), "Expected playback state in JS for \(command)")
            if case .seek = command {
                XCTAssertTrue(js.contains("42.50"), "Expected POSIX dot decimal 42.50 in seek JS, got: \(js)")
            }
        }

        let navCommands: [MediaCommand] = [.next, .previous]
        for command in navCommands {
            let js = YouTubeMusicProvider.javascriptCommandWithStateProbe(for: command)
            XCTAssertFalse(js.isEmpty, "Expected non-empty JS for \(command)")
            XCTAssertTrue(js.hasPrefix("(function(){"), "Expected IIFE prefix for \(command)")
            XCTAssertTrue(js.hasSuffix("})();"), "Expected plain command IIFE suffix for \(command)")
            XCTAssertFalse(js.contains("navigator.mediaSession"), "Did not expect inline state probe for \(command)")
        }

        XCTAssertTrue(YouTubeMusicProvider.javascriptCommandWithStateProbe(for: .next).contains(".next-button"))
        XCTAssertTrue(YouTubeMusicProvider.javascriptCommandWithStateProbe(for: .previous).contains(".previous-button"))
    }

    func testYouTubeMusicStickyFrontmostTitleRetainedAcrossFocusChange() async {
        await Self.verifyYouTubeMusicStickyFrontmostTitleRetainedAcrossFocusChange()
    }

    @MainActor
    private static func verifyYouTubeMusicStickyFrontmostTitleRetainedAcrossFocusChange() async {
        let provider = YouTubeMusicProvider()

        let zenPaused = YTMusicBridgePayload(
            title: "Zen Paused Track",
            artist: "Zen Artist",
            album: "Zen Album",
            artworkURL: nil,
            duration: 210,
            position: 45,
            isPlaying: false,
            tabURL: "https://music.youtube.com/watch?v=zen1",
            timestamp: 1_700_000_000
        )
        _ = provider.ingestBridgePayload(zenPaused)
        XCTAssertEqual(provider.currentTrack?.title, "Zen Paused Track")

        let chromeTitleOnly = MediaTrack(
            title: "Shape of My Heart",
            artist: "",
            album: "",
            artworkData: nil,
            artworkURL: nil,
            duration: 0,
            position: 0,
            isPlaying: false,
            source: .youtubeMusic,
            updatedAt: Date()
        )

        // Chrome is frontmost -> title-only Chrome track beats paused Zen bridge track.
        provider.applyProbedTrackForTesting(chromeTitleOnly, isFromFrontmostBrowser: true, browserName: "Google Chrome")
        XCTAssertEqual(provider.currentTrack?.title, "Shape of My Heart")
        XCTAssertEqual(provider.activeBrowserName, "Google Chrome")

        // User switches away from Chrome while Zen remains paused -> sticky frontmost retains Chrome track.
        provider.applyProbedTrackForTesting(chromeTitleOnly, isFromFrontmostBrowser: false, browserName: "Google Chrome")
        XCTAssertEqual(provider.currentTrack?.title, "Shape of My Heart")
        XCTAssertEqual(provider.activeBrowserName, "Google Chrome")

        // Zen starts playing -> immediately yields back to Zen and clears sticky Chrome key.
        let zenPlaying = YTMusicBridgePayload(
            title: "Zen Playing Track",
            artist: "Zen Artist",
            album: "Zen Album",
            artworkURL: nil,
            duration: 210,
            position: 46,
            isPlaying: true,
            tabURL: "https://music.youtube.com/watch?v=zen1",
            timestamp: 1_700_000_001
        )
        _ = provider.ingestBridgePayload(zenPlaying)
        XCTAssertEqual(provider.currentTrack?.title, "Zen Playing Track")
        XCTAssertEqual(provider.currentTrack?.isPlaying, true)

        // Zen pauses again while Chrome is still NOT frontmost -> stays on Zen's rich paused track.
        _ = provider.ingestBridgePayload(zenPaused)
        XCTAssertEqual(provider.currentTrack?.title, "Zen Paused Track")
        XCTAssertEqual(provider.currentTrack?.isPlaying, false)

        // Chrome becomes frontmost again -> Chrome title-only wins again.
        provider.applyProbedTrackForTesting(chromeTitleOnly, isFromFrontmostBrowser: true, browserName: "Google Chrome")
        XCTAssertEqual(provider.currentTrack?.title, "Shape of My Heart")

        // Clearing probed track clears sticky key so a subsequent non-frontmost probe does not win.
        provider.applyProbedTrackForTesting(nil, isFromFrontmostBrowser: false, browserName: nil)
        XCTAssertEqual(provider.currentTrack?.title, "Zen Paused Track")
        provider.applyProbedTrackForTesting(chromeTitleOnly, isFromFrontmostBrowser: false, browserName: "Google Chrome")
        XCTAssertEqual(provider.currentTrack?.title, "Zen Paused Track")

        provider.stopObserving()
    }

    func testOfficialMediaSourceVectorAssetsLoadFromAppBundle() {
        for source in MediaSource.allCases {
            let image = NSImage(named: source.assetIconName)
            XCTAssertNotNil(image, "Expected asset '\(source.assetIconName)' to load for \(source.rawValue)")
            XCTAssertGreaterThan(image?.size.width ?? 0, 0, "Expected non-zero width for \(source.assetIconName)")
            XCTAssertGreaterThan(image?.size.height ?? 0, 0, "Expected non-zero height for \(source.assetIconName)")
        }
    }

    func testYouTubeMusicSelectWinningTrackMultiBrowserArbitration() async {
        await Self.verifyYouTubeMusicSelectWinningTrackMultiBrowserArbitration()
    }

    @MainActor
    private static func verifyYouTubeMusicSelectWinningTrackMultiBrowserArbitration() async {
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

        let pausedBridgeOld = MediaTrack(
            title: "Zen Paused Old",
            artist: "Artist A",
            album: "Album A",
            duration: 200,
            position: 30,
            isPlaying: false,
            source: .youtubeMusic,
            updatedAt: baseDate
        )
        let pausedBridgeNew = MediaTrack(
            title: "Zen Paused New",
            artist: "Artist B",
            album: "Album B",
            duration: 220,
            position: 45,
            isPlaying: false,
            source: .youtubeMusic,
            updatedAt: baseDate.addingTimeInterval(5)
        )
        let playingBridge = MediaTrack(
            title: "Zen Playing",
            artist: "Artist C",
            album: "Album C",
            duration: 240,
            position: 60,
            isPlaying: true,
            source: .youtubeMusic,
            updatedAt: baseDate.addingTimeInterval(2)
        )
        let playingProbe = MediaTrack(
            title: "Shape of My Heart",
            artist: "Sting",
            album: "Ten Summoner's Tales",
            duration: 279,
            position: 10,
            isPlaying: true,
            source: .youtubeMusic,
            updatedAt: baseDate.addingTimeInterval(10)
        )
        let titleOnlyDifferent = MediaTrack(
            title: "Shape of My Heart",
            artist: "",
            album: "",
            duration: 0,
            position: 0,
            isPlaying: false,
            source: .youtubeMusic,
            updatedAt: baseDate.addingTimeInterval(10)
        )
        let titleOnlySame = MediaTrack(
            title: "zen paused new",
            artist: "",
            album: "",
            duration: 0,
            position: 0,
            isPlaying: false,
            source: .youtubeMusic,
            updatedAt: baseDate.addingTimeInterval(10)
        )

        // 1. Playing bridge beats paused bridge AND playing probe.
        let r1 = YouTubeMusicProvider.selectWinningTrack(
            bridgeTracks: [pausedBridgeOld, pausedBridgeNew, playingBridge],
            probedTrack: playingProbe,
            probedIsFromFrontmostBrowser: true
        )
        XCTAssertEqual(r1.track?.title, "Zen Playing")
        XCTAssertTrue(r1.fromBridge)

        // 2. Playing browser probe (Chrome) beats paused bridge (Zen) with fromBridge == false.
        let r2 = YouTubeMusicProvider.selectWinningTrack(
            bridgeTracks: [pausedBridgeOld, pausedBridgeNew],
            probedTrack: playingProbe,
            probedIsFromFrontmostBrowser: false
        )
        XCTAssertEqual(r2.track?.title, "Shape of My Heart")
        XCTAssertFalse(r2.fromBridge)

        // 3. Frontmost browser title-only probe with a different song title beats paused bridge.
        let r3 = YouTubeMusicProvider.selectWinningTrack(
            bridgeTracks: [pausedBridgeOld, pausedBridgeNew],
            probedTrack: titleOnlyDifferent,
            probedIsFromFrontmostBrowser: true
        )
        XCTAssertEqual(r3.track?.title, "Shape of My Heart")
        XCTAssertFalse(r3.fromBridge)

        // 4. Frontmost title-only probe matching a paused bridge track keeps rich paused bridge metadata.
        let r4 = YouTubeMusicProvider.selectWinningTrack(
            bridgeTracks: [pausedBridgeOld, pausedBridgeNew],
            probedTrack: titleOnlySame,
            probedIsFromFrontmostBrowser: true
        )
        XCTAssertEqual(r4.track?.title, "Zen Paused New")
        XCTAssertTrue(r4.fromBridge)

        // 5. Non-frontmost title-only probe does NOT overwrite rich paused bridge track.
        let r5 = YouTubeMusicProvider.selectWinningTrack(
            bridgeTracks: [pausedBridgeOld, pausedBridgeNew],
            probedTrack: titleOnlyDifferent,
            probedIsFromFrontmostBrowser: false
        )
        XCTAssertEqual(r5.track?.title, "Zen Paused New")
        XCTAssertTrue(r5.fromBridge)

        // 6. normalizedBridgeKey strips ephemeral playlist/index params while preserving video ID.
        let keyA = YouTubeMusicProvider.normalizedBridgeKey(
            for: YTMusicBridgePayload(
                title: "Song A",
                tabURL: "https://music.youtube.com/watch?v=abc123&list=RDAMVMabc123&index=2"
            )
        )
        let keyB = YouTubeMusicProvider.normalizedBridgeKey(
            for: YTMusicBridgePayload(
                title: "Song A",
                tabURL: "https://music.youtube.com/watch?v=abc123&start_radio=1"
            )
        )
        let keyC = YouTubeMusicProvider.normalizedBridgeKey(
            for: YTMusicBridgePayload(
                title: "Song B",
                tabURL: "https://music.youtube.com/watch?v=xyz789"
            )
        )
        XCTAssertEqual(keyA, "https://music.youtube.com/watch?v=abc123")
        XCTAssertEqual(keyA, keyB)
        XCTAssertNotEqual(keyA, keyC)

        // 7. Ingesting a paused bridge payload while another tab's bridge payload is playing
        //    does NOT overwrite the playing track, and empty title only removes that tab's key.
        let provider = YouTubeMusicProvider()
        let playingPayload = YTMusicBridgePayload(
            title: "Active Song",
            artist: "Live Artist",
            duration: 210,
            position: 20,
            isPlaying: true,
            tabURL: "https://music.youtube.com/watch?v=play1"
        )
        let pausedPayload = YTMusicBridgePayload(
            title: "Background Paused",
            artist: "Other Artist",
            duration: 190,
            position: 80,
            isPlaying: false,
            tabURL: "https://music.youtube.com/watch?v=pause2"
        )
        _ = provider.ingestBridgePayload(playingPayload)
        _ = provider.ingestBridgePayload(pausedPayload)
        XCTAssertEqual(provider.currentTrack?.title, "Active Song")
        XCTAssertEqual(provider.currentTrack?.isPlaying, true)

        let clearedPausedPayload = YTMusicBridgePayload(
            title: "",
            tabURL: "https://music.youtube.com/watch?v=pause2"
        )
        _ = provider.ingestBridgePayload(clearedPausedPayload)
        XCTAssertTrue(provider.isBridgeConnected)
        XCTAssertEqual(provider.currentTrack?.title, "Active Song")

        let clearedPlayingPayload = YTMusicBridgePayload(
            title: "",
            tabURL: "https://music.youtube.com/watch?v=play1"
        )
        _ = provider.ingestBridgePayload(clearedPlayingPayload)
        XCTAssertFalse(provider.isBridgeConnected)
        XCTAssertNil(provider.currentTrack)

        provider.stopObserving()
    }

    func testExtractYouTubeVideoIDAndParseOEmbedMetadata() {
        XCTAssertEqual(
            YouTubeMusicProvider.extractYouTubeVideoID(
                from: "https://music.youtube.com/watch?v=BLhIcQMaaTI&list=RDAMVMBLhIcQMaaTI"
            ),
            "BLhIcQMaaTI"
        )
        XCTAssertEqual(
            YouTubeMusicProvider.extractYouTubeVideoID(
                from: "https://www.youtube.com/watch?list=PL1&v=dQw4w9WgXcQ"
            ),
            "dQw4w9WgXcQ"
        )
        XCTAssertNil(YouTubeMusicProvider.extractYouTubeVideoID(from: "https://music.youtube.com/"))
        XCTAssertNil(YouTubeMusicProvider.extractYouTubeVideoID(from: "https://example.com/watch?v=abc12345"))
        XCTAssertNil(YouTubeMusicProvider.extractYouTubeVideoID(from: "https://music.youtube.com/watch?v=abc"))
        XCTAssertNil(YouTubeMusicProvider.extractYouTubeVideoID(from: "https://music.youtube.com/watch?v=abc$12345"))

        let topicJSON = Data("""
        {"title":"Shape of My Heart","author_name":"Backstreet Boys - Topic","thumbnail_url":"https://i.ytimg.com/vi/BLhIcQMaaTI/hqdefault.jpg"}
        """.utf8)
        let topicMeta = YouTubeMusicProvider.parseOEmbedResponse(topicJSON)
        XCTAssertEqual(topicMeta?.title, "Shape of My Heart")
        XCTAssertEqual(topicMeta?.artist, "Backstreet Boys")
        XCTAssertEqual(
            topicMeta?.artworkURL,
            URL(string: "https://i.ytimg.com/vi/BLhIcQMaaTI/hqdefault.jpg")
        )

        let enDashTopicJSON = Data("""
        {"title":"I Want It That Way","author_name":"Backstreet Boys – Topic","thumbnail_url":"https://i.ytimg.com/vi/4fndeDfaWCg/hqdefault.jpg"}
        """.utf8)
        XCTAssertEqual(YouTubeMusicProvider.parseOEmbedResponse(enDashTopicJSON)?.artist, "Backstreet Boys")

        let emDashTopicJSON = Data("""
        {"title":"Larger Than Life","author_name":"Backstreet Boys — topic","thumbnail_url":""}
        """.utf8)
        let emDashMeta = YouTubeMusicProvider.parseOEmbedResponse(emDashTopicJSON)
        XCTAssertEqual(emDashMeta?.artist, "Backstreet Boys")
        XCTAssertNil(emDashMeta?.artworkURL)

        let normalArtistJSON = Data("""
        {"title":"Every Summertime","author_name":"NIKI","thumbnail_url":"ftp://invalid.example.com/thumb.jpg"}
        """.utf8)
        let normalMeta = YouTubeMusicProvider.parseOEmbedResponse(normalArtistJSON)
        XCTAssertEqual(normalMeta?.title, "Every Summertime")
        XCTAssertEqual(normalMeta?.artist, "NIKI")
        XCTAssertNil(normalMeta?.artworkURL)

        let emptyTitleJSON = Data("""
        {"title":"   ","author_name":"NIKI"}
        """.utf8)
        XCTAssertNil(YouTubeMusicProvider.parseOEmbedResponse(emptyTitleJSON))
    }

    func testSelectWinningTrackAllowsFrontmostOEmbedTrackOverPausedBridge() {
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let pausedZenBridge = MediaTrack(
            title: "Geleng Geleng",
            artist: "Zen Artist",
            album: "Zen Album",
            duration: 193,
            position: 24,
            isPlaying: false,
            source: .youtubeMusic,
            updatedAt: baseDate
        )
        let chromeOEmbed = MediaTrack(
            title: "Shape of My Heart",
            artist: "Backstreet Boys",
            album: "",
            artworkData: nil,
            artworkURL: URL(string: "https://i.ytimg.com/vi/BLhIcQMaaTI/hqdefault.jpg"),
            duration: 0,
            position: 0,
            isPlaying: false,
            source: .youtubeMusic,
            updatedAt: baseDate.addingTimeInterval(5)
        )

        let frontmostResult = YouTubeMusicProvider.selectWinningTrack(
            bridgeTracks: [pausedZenBridge],
            probedTrack: chromeOEmbed,
            probedIsFromFrontmostBrowser: true
        )
        XCTAssertEqual(frontmostResult.track?.title, "Shape of My Heart")
        XCTAssertEqual(frontmostResult.track?.artist, "Backstreet Boys")
        XCTAssertFalse(frontmostResult.fromBridge)

        let backgroundResult = YouTubeMusicProvider.selectWinningTrack(
            bridgeTracks: [pausedZenBridge],
            probedTrack: chromeOEmbed,
            probedIsFromFrontmostBrowser: false
        )
        XCTAssertEqual(backgroundResult.track?.title, "Geleng Geleng")
        XCTAssertTrue(backgroundResult.fromBridge)
    }

    func testAppleScriptRunnerReturnsPromptlyWhenAlreadyCancelled() async {
        let startedAt = CFAbsoluteTimeGetCurrent()
        let task = Task<AppleScriptExecutionResult, Never> {
            while !Task.isCancelled {
                await Task.yield()
            }
            return await AppleScriptRunner.runDetailed("delay 5", timeoutSeconds: 5.0)
        }
        task.cancel()
        let result = await task.value
        let elapsed = CFAbsoluteTimeGetCurrent() - startedAt

        XCTAssertEqual(result.exitStatus, -1)
        XCTAssertFalse(result.timedOut)
        XCTAssertNil(result.output)
        XCTAssertLessThan(elapsed, 0.5, "Expected cancelled AppleScriptRunner call to return immediately, took \(elapsed)s")
    }

    func testMediaSourceNormalizedPriorityDeduplicatesAndCompletes() {
        XCTAssertEqual(
            MediaSource.normalizedPriority([.spotify, .spotify]),
            [.spotify, .appleMusic, .youtubeMusic]
        )
        XCTAssertEqual(
            MediaSource.normalizedPriority([]),
            [.appleMusic, .spotify, .youtubeMusic]
        )
        XCTAssertEqual(
            MediaSource.normalizedPriority([.youtubeMusic, .spotify, .appleMusic, .spotify]),
            [.youtubeMusic, .spotify, .appleMusic]
        )
    }

    func testMediaControllerAudioPlayingAndClearsStaleUserSelection() async throws {
        try await Self.verifyMediaControllerAudioPlayingAndClearsStaleUserSelection()
    }

    @MainActor
    private static func verifyMediaControllerAudioPlayingAndClearsStaleUserSelection() async throws {
        let suiteName = "test.tibatibanotch.media.wave3.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let appState = AppState()
        let settingsStore = SettingsStore(userDefaults: defaults)
        settingsStore.settings.autoHideMediaWhenPaused = false
        settingsStore.settings.mediaPriority = [.appleMusic, .spotify, .youtubeMusic]

        let mockApple = MockMediaProvider(source: .appleMusic)
        let mockSpotify = MockMediaProvider(source: .spotify)
        let mockYT = MockMediaProvider(source: .youtubeMusic)

        mockApple.currentTrack = MediaTrack(title: "Paused AM", artist: "A", isPlaying: false, source: .appleMusic)
        mockSpotify.currentTrack = MediaTrack(title: "Paused SP", artist: "B", isPlaying: false, source: .spotify)

        let manager = MediaControllerManager(
            appState: appState,
            settingsStore: settingsStore,
            customProviders: [
                .appleMusic: mockApple,
                .spotify: mockSpotify,
                .youtubeMusic: mockYT
            ]
        )

        await manager.refreshAll()
        XCTAssertTrue(appState.isMediaPlaying)
        XCTAssertFalse(appState.isMediaAudioPlaying)

        // Selecting a source with no track does not latch userSelectedSource.
        manager.selectSource(.youtubeMusic)
        XCTAssertNil(manager.userSelectedSource)
        XCTAssertEqual(manager.activeSource, .appleMusic)

        // Selecting a source with a track latches userSelectedSource.
        manager.selectSource(.spotify)
        XCTAssertEqual(manager.userSelectedSource, .spotify)
        XCTAssertEqual(manager.activeSource, .spotify)

        // Playing updates isMediaAudioPlaying to true.
        mockSpotify.currentTrack = MediaTrack(title: "Playing SP", artist: "B", isPlaying: true, source: .spotify)
        await manager.refreshAll()
        XCTAssertTrue(appState.isMediaPlaying)
        XCTAssertTrue(appState.isMediaAudioPlaying)

        // Removing the selected source clears userSelectedSource automatically.
        mockSpotify.currentTrack = nil
        await manager.refreshAll()
        XCTAssertNil(manager.userSelectedSource)
        XCTAssertEqual(manager.activeSource, .appleMusic)
        XCTAssertTrue(appState.isMediaPlaying)
        XCTAssertFalse(appState.isMediaAudioPlaying)

        manager.stop()
    }

    func testYouTubeMusicConcurrentBridgeWaitersAndAppleScriptEscaping() async {
        await Self.verifyYouTubeMusicConcurrentBridgeWaitersAndAppleScriptEscaping()
    }

    @MainActor
    private static func verifyYouTubeMusicConcurrentBridgeWaitersAndAppleScriptEscaping() async {
        XCTAssertEqual(
            YouTubeMusicProvider.escapeForAppleScript("a\\b\"c\nd\re\0f"),
            "a\\\\b\\\"c\\nd\\ref"
        )

        let provider = YouTubeMusicProvider()
        let payload = YTMusicBridgePayload(
            title: "Multi Browser Track",
            artist: "Test Artist",
            duration: 180.0,
            position: 10.0,
            isPlaying: true,
            tabURL: "https://music.youtube.com/watch?v=multi1"
        )
        _ = provider.ingestBridgePayload(payload)

        let waiter1Started = CFAbsoluteTimeGetCurrent()
        let waiter1 = Task {
            await provider.waitForBridgeCommands(timeoutSeconds: 2.0)
        }
        let waiter2 = Task {
            await provider.waitForBridgeCommands(timeoutSeconds: 2.0)
        }

        // Wait briefly so both waiters are registered concurrently without evicting each other.
        try? await Task.sleep(nanoseconds: 80_000_000)
        await provider.send(.next)
        let firstCommands = await waiter1.value
        XCTAssertEqual(firstCommands, ["next"])

        // Confirm waiter2 was NOT evicted early at 0 ms and still receives the next command.
        try? await Task.sleep(nanoseconds: 60_000_000)
        await provider.send(.pause)
        let secondCommands = await waiter2.value
        let elapsed = CFAbsoluteTimeGetCurrent() - waiter1Started

        XCTAssertEqual(secondCommands, ["pause"])
        XCTAssertLessThan(elapsed, 1.0, "Expected both waiters to resolve from commands, took \(elapsed)s")

        provider.stopObserving()
    }

    // MARK: - Helpers

    private func makeSyntheticPNG(at url: URL, width: Int, height: Int) throws {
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
            throw NSError(domain: "TibaTibaNotchTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to create CGContext"])
        }

        context.setFillColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: 1.0, green: 0.8, blue: 0.2, alpha: 1.0)
        context.fill(CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))

        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(
                url as CFURL,
                UTType.png.identifier as CFString,
                1,
                nil
              ) else {
            throw NSError(domain: "TibaTibaNotchTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to create PNG destination"])
        }

        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw NSError(domain: "TibaTibaNotchTests", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to finalize PNG"])
        }
    }

    private func makeTwoSampleFiles() throws -> (URL, URL, String, String) {
        let contentA = "Alpha file content\nLine 2"
        let contentB = "Beta file content\nLine 2"
        let fileA = tempDir.appendingPathComponent("alpha.txt")
        let fileB = tempDir.appendingPathComponent("beta.txt")
        try contentA.write(to: fileA, atomically: true, encoding: .utf8)
        try contentB.write(to: fileB, atomically: true, encoding: .utf8)
        return (fileA, fileB, contentA, contentB)
    }
}

private final class ProgressCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Double] = []

    var values: [Double] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func record(_ value: Double) {
        lock.lock()
        storage.append(value)
        lock.unlock()
    }
}

@MainActor
private final class MockMediaProvider: MediaProvider {
    let source: MediaSource
    var currentTrack: MediaTrack?
    var isAvailable: Bool = true
    var onUpdate: ((MediaTrack?) -> Void)?

    private(set) var startObservingCount = 0
    private(set) var stopObservingCount = 0
    private(set) var sentCommands: [MediaCommand] = []

    init(source: MediaSource) {
        self.source = source
    }

    func startObserving() {
        startObservingCount += 1
    }

    func stopObserving() {
        stopObservingCount += 1
    }

    func refresh() async {
        onUpdate?(currentTrack)
    }

    func send(_ command: MediaCommand) async {
        sentCommands.append(command)
    }
}
