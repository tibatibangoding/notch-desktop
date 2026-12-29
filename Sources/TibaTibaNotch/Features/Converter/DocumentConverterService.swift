import AppKit
import CoreGraphics
import CoreText
import Foundation
import PDFKit

public enum DocumentConverterService {
    public static func convert(
        inputURL: URL,
        outputURL: URL,
        sourceFormat: FileFormat?,
        targetFormat: FileFormat,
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
        guard let sourceID = source?.id else {
            throw ConverterError.unsupportedConversion(
                source: inputURL.pathExtension.uppercased(),
                target: targetFormat.displayName
            )
        }

        let targetID = targetFormat.id

        // 1. Structured / Tabular Data Conversions
        if try await handleStructuredConversion(
            inputURL: inputURL,
            outputURL: outputURL,
            sourceID: sourceID,
            targetID: targetID,
            customBinaryPaths: customBinaryPaths,
            registerProcess: registerProcess
        ) {
            succeeded = true
            return
        }

        // 2. Try pandoc when installed for rich prose formats (skip guaranteed-failing .txt targets)
        let proseSet: Set<String> = ["md", "docx", "html", "txt", "pdf"]
        if proseSet.contains(sourceID), proseSet.contains(targetID), sourceID != "pdf", targetID != "txt" {
            if let pandocPath = BinaryLocator.locate("pandoc", customPaths: customBinaryPaths) {
                var args = [inputURL.path, "-o", outputURL.path]
                if targetID == "html" {
                    args.append(contentsOf: ["--standalone"])
                }
                let result = try await ConverterProcessRunner.run(
                    executablePath: pandocPath,
                    arguments: args,
                    registerProcess: registerProcess
                )
                if result.exitCode == 0 && fm.fileExists(atPath: outputURL.path) {
                    succeeded = true
                    return
                }
                try? fm.removeItem(at: outputURL)
                // If pandoc fails (e.g., missing LaTeX engine for PDF), fall through to native fallback!
            }
        }

        // 3. Built-in macOS 12 native / zero-dependency prose conversions
        switch (sourceID, targetID) {
        // PDF -> TXT / MD / HTML / DOCX
        case ("pdf", "txt"), ("pdf", "md"):
            let text = try extractPDFText(from: inputURL)
            try writeUTF8(text, to: outputURL)

        case ("pdf", "html"):
            let text = try extractPDFText(from: inputURL)
            let html = wrapPlainTextAsHTML(text, title: inputURL.deletingPathExtension().lastPathComponent)
            try writeUTF8(html, to: outputURL)

        case ("pdf", "docx"):
            let text = try extractPDFText(from: inputURL)
            let tempTXT = fm.temporaryDirectory.appendingPathComponent("TibaTibaNotch-PDF-\(UUID().uuidString).txt")
            defer { try? fm.removeItem(at: tempTXT) }
            try writeUTF8(text, to: tempTXT)
            try await runTextutil(
                inputURL: tempTXT,
                outputURL: outputURL,
                format: "docx",
                customBinaryPaths: customBinaryPaths,
                registerProcess: registerProcess
            )

        // Markdown -> HTML / TXT / DOCX / PDF
        case ("md", "html"):
            let markdown = try readUTF8(from: inputURL)
            let html = renderMarkdownToHTML(markdown, title: inputURL.deletingPathExtension().lastPathComponent)
            try writeUTF8(html, to: outputURL)

        case ("md", "txt"):
            let markdown = try readUTF8(from: inputURL)
            try writeUTF8(stripMarkdownToPlainText(markdown), to: outputURL)

        case ("md", "docx"):
            let markdown = try readUTF8(from: inputURL)
            let html = renderMarkdownToHTML(markdown, title: inputURL.deletingPathExtension().lastPathComponent)
            let tempHTML = fm.temporaryDirectory.appendingPathComponent("TibaTibaNotch-MD-\(UUID().uuidString).html")
            defer { try? fm.removeItem(at: tempHTML) }
            try writeUTF8(html, to: tempHTML)
            try await runTextutil(
                inputURL: tempHTML,
                outputURL: outputURL,
                format: "docx",
                customBinaryPaths: customBinaryPaths,
                registerProcess: registerProcess
            )

        case ("md", "pdf"):
            let markdown = try readUTF8(from: inputURL)
            let html = renderMarkdownToHTML(markdown, title: inputURL.deletingPathExtension().lastPathComponent)
            try await renderHTMLToPDF(
                html: html,
                fallbackPlainText: stripMarkdownToPlainText(markdown),
                to: outputURL
            )

        // HTML -> TXT / MD / DOCX / PDF
        case ("html", "txt"), ("html", "md"):
            do {
                try await runTextutil(
                    inputURL: inputURL,
                    outputURL: outputURL,
                    format: "txt",
                    customBinaryPaths: customBinaryPaths,
                    registerProcess: registerProcess
                )
            } catch let error as ConverterError {
                if case .cancelled = error { throw error }
                let html = try readUTF8(from: inputURL)
                try writeUTF8(stripHTMLTags(html), to: outputURL)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let html = try readUTF8(from: inputURL)
                try writeUTF8(stripHTMLTags(html), to: outputURL)
            }

        case ("html", "docx"):
            try await runTextutil(
                inputURL: inputURL,
                outputURL: outputURL,
                format: "docx",
                customBinaryPaths: customBinaryPaths,
                registerProcess: registerProcess
            )

        case ("html", "pdf"):
            let html = try readUTF8(from: inputURL)
            try await renderHTMLToPDF(
                html: html,
                fallbackPlainText: stripHTMLTags(html),
                to: outputURL
            )

        // TXT -> HTML / MD / DOCX / PDF
        case ("txt", "html"):
            let text = try readUTF8(from: inputURL)
            try writeUTF8(wrapPlainTextAsHTML(text, title: inputURL.deletingPathExtension().lastPathComponent), to: outputURL)

        case ("txt", "md"):
            let text = try readUTF8(from: inputURL)
            try writeUTF8(text, to: outputURL)

        case ("txt", "docx"):
            try await runTextutil(
                inputURL: inputURL,
                outputURL: outputURL,
                format: "docx",
                customBinaryPaths: customBinaryPaths,
                registerProcess: registerProcess
            )

        case ("txt", "pdf"):
            let text = try readUTF8(from: inputURL)
            try writeAttributedStringToPDF(makePlainAttributedString(text), to: outputURL)

        // DOCX -> HTML / TXT / MD / PDF
        case ("docx", "html"):
            try await runTextutil(
                inputURL: inputURL,
                outputURL: outputURL,
                format: "html",
                customBinaryPaths: customBinaryPaths,
                registerProcess: registerProcess
            )

        case ("docx", "txt"), ("docx", "md"):
            try await runTextutil(
                inputURL: inputURL,
                outputURL: outputURL,
                format: "txt",
                customBinaryPaths: customBinaryPaths,
                registerProcess: registerProcess
            )

        case ("docx", "pdf"):
            let tempHTML = fm.temporaryDirectory.appendingPathComponent("TibaTibaNotch-DOCX-\(UUID().uuidString).html")
            defer { try? fm.removeItem(at: tempHTML) }
            try await runTextutil(
                inputURL: inputURL,
                outputURL: tempHTML,
                format: "html",
                customBinaryPaths: customBinaryPaths,
                registerProcess: registerProcess
            )
            let html = try readUTF8(from: tempHTML)
            try await renderHTMLToPDF(
                html: html,
                fallbackPlainText: stripHTMLTags(html),
                to: outputURL
            )

        default:
            throw ConverterError.unsupportedConversion(
                source: source?.displayName ?? sourceID.uppercased(),
                target: targetFormat.displayName
            )
        }

        succeeded = true
    }

    // MARK: - Structured / Tabular Data Handlers

    private static func handleStructuredConversion(
        inputURL: URL,
        outputURL: URL,
        sourceID: String,
        targetID: String,
        customBinaryPaths: [String: String],
        registerProcess: (@Sendable (Process?) -> Void)?
    ) async throws -> Bool {
        let fm = FileManager.default

        switch (sourceID, targetID) {
        case ("csv", "json"):
            let csv = try readUTF8(from: inputURL)
            let jsonData = try convertCSVToJSON(csv)
            try writeData(jsonData, to: outputURL)
            return true

        case ("json", "csv"):
            let data = try Data(contentsOf: inputURL)
            let csv = try convertJSONToCSV(data)
            try writeUTF8(csv, to: outputURL)
            return true

        case ("json", "yaml"):
            try await runPythonScript(
                script: Self.jsonToYAMLPythonScript,
                arguments: [inputURL.path, outputURL.path],
                toolLabel: "python3 (json->yaml)",
                customBinaryPaths: customBinaryPaths,
                registerProcess: registerProcess
            )
            return true

        case ("yaml", "json"):
            try await runPythonScript(
                script: Self.yamlToJSONPythonScript,
                arguments: [inputURL.path, outputURL.path],
                toolLabel: "python3 (yaml->json)",
                customBinaryPaths: customBinaryPaths,
                registerProcess: registerProcess
            )
            return true

        case ("csv", "xlsx"):
            try await runPythonScript(
                script: Self.csvToXLSXPythonScript,
                arguments: [inputURL.path, outputURL.path],
                toolLabel: "python3 (csv->xlsx)",
                customBinaryPaths: customBinaryPaths,
                registerProcess: registerProcess
            )
            return true

        case ("xlsx", "csv"):
            try await runPythonScript(
                script: Self.xlsxToCSVPythonScript,
                arguments: [inputURL.path, outputURL.path],
                toolLabel: "python3 (xlsx->csv)",
                customBinaryPaths: customBinaryPaths,
                registerProcess: registerProcess
            )
            return true

        case ("xlsx", "json"):
            let tempCSV = fm.temporaryDirectory.appendingPathComponent("TibaTibaNotch-XLSX-\(UUID().uuidString).csv")
            defer { try? fm.removeItem(at: tempCSV) }
            try await runPythonScript(
                script: Self.xlsxToCSVPythonScript,
                arguments: [inputURL.path, tempCSV.path],
                toolLabel: "python3 (xlsx->csv)",
                customBinaryPaths: customBinaryPaths,
                registerProcess: registerProcess
            )
            let csv = try readUTF8(from: tempCSV)
            let jsonData = try convertCSVToJSON(csv)
            try writeData(jsonData, to: outputURL)
            return true

        case ("json", "xlsx"):
            let data = try Data(contentsOf: inputURL)
            let csv = try convertJSONToCSV(data)
            let tempCSV = fm.temporaryDirectory.appendingPathComponent("TibaTibaNotch-JSON-\(UUID().uuidString).csv")
            defer { try? fm.removeItem(at: tempCSV) }
            try writeUTF8(csv, to: tempCSV)
            try await runPythonScript(
                script: Self.csvToXLSXPythonScript,
                arguments: [tempCSV.path, outputURL.path],
                toolLabel: "python3 (csv->xlsx)",
                customBinaryPaths: customBinaryPaths,
                registerProcess: registerProcess
            )
            return true

        case ("csv", "html"):
            let csv = try readUTF8(from: inputURL)
            let rows = parseRFC4180CSV(csv)
            try writeUTF8(renderTableHTML(rows: rows, title: inputURL.deletingPathExtension().lastPathComponent), to: outputURL)
            return true

        case ("csv", "txt"), ("json", "txt"), ("yaml", "txt"):
            let text = try readUTF8(from: inputURL)
            try writeUTF8(text, to: outputURL)
            return true

        default:
            return false
        }
    }

    // MARK: - textutil Helper

    private static func runTextutil(
        inputURL: URL,
        outputURL: URL,
        format: String,
        customBinaryPaths: [String: String],
        registerProcess: (@Sendable (Process?) -> Void)?
    ) async throws {
        guard let textutilPath = BinaryLocator.locate("textutil", customPaths: customBinaryPaths) else {
            throw ConverterError.binaryMissing(
                name: "textutil",
                hint: BinaryLocator.installHint(for: "textutil")
            )
        }

        let result = try await ConverterProcessRunner.run(
            executablePath: textutilPath,
            arguments: ["-convert", format, "-output", outputURL.path, inputURL.path],
            registerProcess: registerProcess
        )

        if result.exitCode != 0 {
            throw ConverterError.processFailed(
                tool: "textutil",
                exitCode: result.exitCode,
                stderr: result.stderr.isEmpty ? result.stdout : result.stderr
            )
        }
    }

    private static func runPythonScript(
        script: String,
        arguments: [String],
        toolLabel: String,
        customBinaryPaths: [String: String],
        registerProcess: (@Sendable (Process?) -> Void)?
    ) async throws {
        guard let pythonPath = BinaryLocator.locate("python3", customPaths: customBinaryPaths) else {
            throw ConverterError.binaryMissing(
                name: "python3",
                hint: BinaryLocator.installHint(for: "python3")
            )
        }

        var args = ["-c", script]
        args.append(contentsOf: arguments)

        let result = try await ConverterProcessRunner.run(
            executablePath: pythonPath,
            arguments: args,
            registerProcess: registerProcess
        )

        if result.exitCode != 0 {
            throw ConverterError.processFailed(
                tool: toolLabel,
                exitCode: result.exitCode,
                stderr: result.stderr.isEmpty ? result.stdout : result.stderr
            )
        }
    }

    // MARK: - PDFKit Extraction & Multi-Page CoreGraphics PDF Writer

    private static func extractPDFText(from url: URL) throws -> String {
        guard let document = PDFDocument(url: url) else {
            throw ConverterError.invalidInput("Could not open PDF: \(url.lastPathComponent)")
        }

        var pages: [String] = []
        pages.reserveCapacity(document.pageCount)
        for index in 0..<document.pageCount {
            autoreleasepool {
                if let pageText = document.page(at: index)?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !pageText.isEmpty {
                    pages.append(pageText)
                }
            }
        }
        return pages.joined(separator: "\n\n")
    }

    private static func writeAttributedStringToPDF(_ attributed: NSAttributedString, to outputURL: URL) throws {
        let pageRect = CGRect(x: 0, y: 0, width: 612, height: 792) // US Letter
        let marginX: CGFloat = 54
        let marginY: CGFloat = 54
        let contentRect = pageRect.insetBy(dx: marginX, dy: marginY)

        var mediaBox = pageRect
        guard let consumer = CGDataConsumer(url: outputURL as CFURL),
              let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw ConverterError.outputWriteFailed("Could not initialize PDF context.")
        }

        let framesetter = CTFramesetterCreateWithAttributedString(attributed as CFAttributedString)
        let totalLength = attributed.length

        if totalLength == 0 {
            autoreleasepool {
                context.beginPage(mediaBox: &mediaBox)
                context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
                context.fill(pageRect)
                context.endPage()
            }
            context.closePDF()
            return
        }

        let nsText = attributed.string as NSString
        let maxPages = max(500, totalLength)
        var pageCount = 0
        var currentRange = CFRange(location: 0, length: 0)

        while currentRange.location < totalLength && pageCount < maxPages {
            pageCount += 1
            let advanced: Int = autoreleasepool {
                context.beginPage(mediaBox: &mediaBox)
                context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
                context.fill(pageRect)

                let path = CGPath(rect: contentRect, transform: nil)
                let frame = CTFramesetterCreateFrame(framesetter, currentRange, path, nil)
                CTFrameDraw(frame, context)

                let visibleRange = CTFrameGetVisibleStringRange(frame)
                context.endPage()

                if visibleRange.length > 0 {
                    return visibleRange.length
                }
                // Guard against infinite loop or truncation on oversized glyphs/elements.
                let charRange = nsText.rangeOfComposedCharacterSequence(at: currentRange.location)
                return max(1, charRange.length)
            }
            currentRange.location += advanced
        }

        context.closePDF()
    }

    @MainActor
    private static func renderHTMLToPDF(
        html: String,
        fallbackPlainText: String,
        to outputURL: URL
    ) throws {
        let attributed = makeAttributedString(fromHTML: html) ?? makePlainAttributedString(fallbackPlainText)
        try writeAttributedStringToPDF(attributed, to: outputURL)
    }

    @MainActor
    private static func makeAttributedString(fromHTML html: String) -> NSAttributedString? {
        let sanitized = sanitizeHTMLForRendering(html)
        guard let data = sanitized.data(using: .utf8) else { return nil }
        let options: [NSAttributedString.DocumentReadingOptionKey: Any] = [
            .documentType: NSAttributedString.DocumentType.html,
            .characterEncoding: String.Encoding.utf8.rawValue
        ]
        return try? NSAttributedString(data: data, options: options, documentAttributes: nil)
    }

    private static func sanitizeHTMLForRendering(_ html: String) -> String {
        var output = html
        // Remove active/embedded/external tags
        output = replacingRegex(Self.dangerousHTMLBlockRegex, in: output) { _ in "" }
        output = replacingRegex(Self.dangerousHTMLVoidTagRegex, in: output) { _ in "" }
        // Remove external/file <img> elements
        output = replacingRegex(Self.externalImgTagRegex, in: output) { _ in "" }
        // Block CSS @import and url(http/https///file://...)
        output = replacingRegex(Self.cssImportRegex, in: output) { _ in "" }
        output = replacingRegex(Self.cssExternalURLRegex, in: output) { _ in "url()" }
        // Strip remaining file:// attribute references
        output = replacingRegex(Self.fileSchemeAttrRegex, in: output) { groups in
            "\(groups[1])=\"\""
        }
        return output
    }

    private static func makePlainAttributedString(_ text: String) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: NSColor.black,
            .paragraphStyle: paragraph
        ]
        return NSAttributedString(string: text, attributes: attributes)
    }

    // MARK: - Native Swift CSV <-> JSON (RFC 4180)

    private static func parseRFC4180CSV(_ input: String) -> [[String]] {
        var rows: [[String]] = []
        var currentRow: [String] = []
        var currentField = ""
        var inQuotes = false
        var index = input.startIndex

        while index < input.endIndex {
            let char = input[index]

            if inQuotes {
                if char == "\"" {
                    let next = input.index(after: index)
                    if next < input.endIndex && input[next] == "\"" {
                        currentField.append("\"")
                        index = input.index(after: next)
                        continue
                    } else {
                        inQuotes = false
                    }
                } else {
                    currentField.append(char)
                }
            } else {
                if char == "\"" && currentField.isEmpty {
                    inQuotes = true
                } else if char == "," {
                    currentRow.append(currentField)
                    currentField = ""
                } else if char == "\r" {
                    let next = input.index(after: index)
                    currentRow.append(currentField)
                    currentField = ""
                    rows.append(currentRow)
                    currentRow = []
                    if next < input.endIndex && input[next] == "\n" {
                        index = input.index(after: next)
                        continue
                    }
                } else if char == "\n" {
                    currentRow.append(currentField)
                    currentField = ""
                    rows.append(currentRow)
                    currentRow = []
                } else {
                    currentField.append(char)
                }
            }

            index = input.index(after: index)
        }

        if !currentField.isEmpty || !currentRow.isEmpty {
            currentRow.append(currentField)
            rows.append(currentRow)
        }

        return rows
    }

    private static func escapeCSVField(_ field: String) -> String {
        if field.contains(",") || field.contains("\"") || field.contains("\n") || field.contains("\r") {
            let escaped = field.replacingOccurrences(of: "\"", with: "\"\"")
            return "\"\(escaped)\""
        }
        return field
    }

    private static func convertCSVToJSON(_ csv: String) throws -> Data {
        let rows = parseRFC4180CSV(csv)
        guard let headerRow = rows.first, !headerRow.isEmpty else {
            return Data("[]\n".utf8)
        }

        // Strip UTF-8 BOM if present on first header cell
        let headers = headerRow.enumerated().map { idx, raw -> String in
            var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if idx == 0, cleaned.hasPrefix("\u{FEFF}") {
                cleaned.removeFirst()
            }
            return cleaned.isEmpty ? "column_\(idx + 1)" : cleaned
        }

        var records: [[String: Any]] = []
        for row in rows.dropFirst() {
            if row.count == 1 && row[0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                continue
            }
            var obj: [String: Any] = [:]
            for (idx, key) in headers.enumerated() {
                let value = idx < row.count ? row[idx] : ""
                obj[key] = value
            }
            records.append(obj)
        }

        let data = try JSONSerialization.data(
            withJSONObject: records,
            options: [.prettyPrinted, .sortedKeys]
        )
        var result = data
        result.append(0x0A)
        return result
    }

    private static func convertJSONToCSV(_ data: Data) throws -> String {
        let parsed = try JSONSerialization.jsonObject(with: data, options: [])

        let objects: [[String: Any]]
        if let array = parsed as? [[String: Any]] {
            objects = array
        } else if let dict = parsed as? [String: Any] {
            objects = [dict]
        } else {
            throw ConverterError.invalidInput("JSON must be an object or array of objects to convert to CSV.")
        }

        guard !objects.isEmpty else {
            return ""
        }

        // Preserve first-seen key order across all records
        var headers: [String] = []
        var seen: Set<String> = []
        for obj in objects {
            for key in obj.keys.sorted() {
                if seen.insert(key).inserted {
                    headers.append(key)
                }
            }
        }

        var lines: [String] = []
        lines.append(headers.map(escapeCSVField).joined(separator: ","))

        for obj in objects {
            let row = headers.map { key -> String in
                guard let raw = obj[key], !(raw is NSNull) else {
                    return ""
                }
                if let str = raw as? String {
                    return escapeCSVField(str)
                }
                if let num = raw as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() {
                    return num.boolValue ? "true" : "false"
                }
                if JSONSerialization.isValidJSONObject(raw),
                   let nested = try? JSONSerialization.data(withJSONObject: raw, options: []),
                   let nestedStr = String(data: nested, encoding: .utf8) {
                    return escapeCSVField(nestedStr)
                }
                return escapeCSVField(String(describing: raw))
            }
            lines.append(row.joined(separator: ","))
        }

        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - Native Markdown & HTML Helpers

    private static func renderMarkdownToHTML(_ markdown: String, title: String) -> String {
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var body: [String] = []
        var inCodeBlock = false
        var codeBuffer: [String] = []
        var inUL = false
        var inOL = false

        func closeLists() {
            if inUL {
                body.append("</ul>")
                inUL = false
            }
            if inOL {
                body.append("</ol>")
                inOL = false
            }
        }

        for line in lines {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                closeLists()
                if inCodeBlock {
                    body.append("<pre><code>\(escapeHTML(codeBuffer.joined(separator: "\n")))</code></pre>")
                    codeBuffer.removeAll()
                    inCodeBlock = false
                } else {
                    inCodeBlock = true
                }
                continue
            }

            if inCodeBlock {
                codeBuffer.append(line)
                continue
            }

            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                closeLists()
                continue
            }

            // Horizontal rule
            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                closeLists()
                body.append("<hr>")
                continue
            }

            // ATX Headings
            if let heading = parseHeading(trimmed) {
                closeLists()
                body.append("<h\(heading.level)>\(renderInlineMarkdown(heading.text))</h\(heading.level)>")
                continue
            }

            // Blockquote
            if trimmed.hasPrefix("> ") || trimmed == ">" {
                closeLists()
                let quoteText = trimmed.hasPrefix("> ") ? String(trimmed.dropFirst(2)) : ""
                body.append("<blockquote>\(renderInlineMarkdown(quoteText))</blockquote>")
                continue
            }

            // Unordered list
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
                if inOL {
                    body.append("</ol>")
                    inOL = false
                }
                if !inUL {
                    body.append("<ul>")
                    inUL = true
                }
                let item = String(trimmed.dropFirst(2))
                body.append("<li>\(renderInlineMarkdown(item))</li>")
                continue
            }

            // Ordered list
            if let orderedItem = parseOrderedListItem(trimmed) {
                if inUL {
                    body.append("</ul>")
                    inUL = false
                }
                if !inOL {
                    body.append("<ol>")
                    inOL = true
                }
                body.append("<li>\(renderInlineMarkdown(orderedItem))</li>")
                continue
            }

            closeLists()
            body.append("<p>\(renderInlineMarkdown(trimmed))</p>")
        }

        if inCodeBlock {
            body.append("<pre><code>\(escapeHTML(codeBuffer.joined(separator: "\n")))</code></pre>")
        }
        closeLists()

        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <title>\(escapeHTML(title))</title>
        <style>
        body { font-family: -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif; font-size: 13px; line-height: 1.55; color: #1d1d1f; margin: 28px; }
        h1, h2, h3, h4, h5, h6 { margin-top: 1.1em; margin-bottom: 0.4em; }
        code { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; background: #f2f2f7; padding: 1px 4px; border-radius: 3px; font-size: 0.92em; }
        pre { background: #f2f2f7; padding: 12px; border-radius: 6px; overflow-x: auto; }
        pre code { background: transparent; padding: 0; }
        blockquote { border-left: 3px solid #d1d1d6; margin: 0.8em 0; padding-left: 12px; color: #636366; }
        table { border-collapse: collapse; width: 100%; }
        th, td { border: 1px solid #d1d1d6; padding: 6px 8px; text-align: left; }
        th { background: #f2f2f7; }
        </style>
        </head>
        <body>
        \(body.joined(separator: "\n"))
        </body>
        </html>
        """
    }

    private static func parseHeading(_ line: String) -> (level: Int, text: String)? {
        var count = 0
        for char in line {
            if char == "#" {
                count += 1
            } else {
                break
            }
        }
        guard count >= 1 && count <= 6 else { return nil }
        let rest = line.dropFirst(count)
        guard rest.first == " " else { return nil }
        return (count, rest.trimmingCharacters(in: .whitespaces))
    }

    private static func parseOrderedListItem(_ line: String) -> String? {
        guard let dotIndex = line.firstIndex(of: ".") else { return nil }
        let prefix = line[..<dotIndex]
        guard !prefix.isEmpty, prefix.allSatisfy({ $0.isNumber }) else { return nil }
        let afterDot = line.index(after: dotIndex)
        guard afterDot < line.endIndex, line[afterDot] == " " else { return nil }
        return String(line[line.index(after: afterDot)...])
    }

    private static func renderInlineMarkdown(_ input: String) -> String {
        var text = escapeHTML(input)

        // Extract inline code segments first to avoid formatting inside code.
        var codePlaceholders: [String] = []
        text = replacingRegex(Self.inlineCodeRegex, in: text) { groups in
            let token = "\u{0000}CODE\(codePlaceholders.count)\u{0000}"
            codePlaceholders.append("<code>\(groups[1])</code>")
            return token
        }

        // Replace links with opaque placeholders BEFORE bold/italic regexes
        // so underscores/asterisks inside URLs are never mangled.
        var linkPlaceholders: [String] = []
        text = replacingRegex(Self.markdownLinkRegex, in: text) { groups in
            let label = groups[1]
            let rawHref = groups[2]
            let token = "\u{0000}LINK\(linkPlaceholders.count)\u{0000}"
            if isSafeMarkdownURL(rawHref) {
                linkPlaceholders.append("<a href=\"\(rawHref)\">\(label)</a>")
            } else {
                linkPlaceholders.append(label)
            }
            return token
        }

        // Bold **text** and __text__
        text = replacingRegex(Self.boldAsteriskRegex, in: text) { "<strong>\($0[1])</strong>" }
        text = replacingRegex(Self.boldUnderscoreRegex, in: text) { "<strong>\($0[1])</strong>" }

        // Italic *text* and _text_
        text = replacingRegex(Self.italicAsteriskRegex, in: text) { "<em>\($0[1])</em>" }
        text = replacingRegex(Self.italicUnderscoreRegex, in: text) { "<em>\($0[1])</em>" }

        // Restore links, then inline code.
        for (idx, html) in linkPlaceholders.enumerated() {
            text = text.replacingOccurrences(of: "\u{0000}LINK\(idx)\u{0000}", with: html)
        }
        for (idx, html) in codePlaceholders.enumerated() {
            text = text.replacingOccurrences(of: "\u{0000}CODE\(idx)\u{0000}", with: html)
        }

        return text
    }

    private static func isSafeMarkdownURL(_ escapedURL: String) -> Bool {
        // Unescape minimal HTML entities and strip whitespace/control chars before scheme inspection.
        let unescaped = escapedURL
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
        let compactScalars = unescaped.unicodeScalars.filter { scalar in
            !CharacterSet.whitespacesAndNewlines.contains(scalar) && scalar.value >= 0x20
        }
        let cleaned = String(String.UnicodeScalarView(compactScalars)).lowercased()
        guard !cleaned.isEmpty else { return false }

        if cleaned.hasPrefix("http://")
            || cleaned.hasPrefix("https://")
            || cleaned.hasPrefix("mailto:")
            || cleaned.hasPrefix("#") {
            return true
        }

        // Explicitly reject dangerous schemes even if malformed.
        if cleaned.hasPrefix("javascript:")
            || cleaned.hasPrefix("data:")
            || cleaned.hasPrefix("vbscript:")
            || cleaned.hasPrefix("file:") {
            return false
        }

        // Allow relative URLs (no colon before first '/', '?', or '#').
        if let colonIndex = cleaned.firstIndex(of: ":") {
            let firstDelimiter = [cleaned.firstIndex(of: "/"), cleaned.firstIndex(of: "?"), cleaned.firstIndex(of: "#")]
                .compactMap { $0 }
                .min()
            if let delimiter = firstDelimiter, delimiter < colonIndex {
                return true
            }
            return false
        }
        return true
    }

    private static func stripMarkdownToPlainText(_ markdown: String) -> String {
        let html = renderMarkdownToHTML(markdown, title: "")
        return stripHTMLTags(html)
    }

    private static func stripHTMLTags(_ html: String) -> String {
        var output = html
        output = replacingRegex(Self.scriptOrStyleBlockRegex, in: output) { _ in "" }
        output = replacingRegex(Self.brTagRegex, in: output) { _ in "\n" }
        output = replacingRegex(Self.closingBlockTagRegex, in: output) { _ in "\n" }
        output = replacingRegex(Self.anyTagRegex, in: output) { _ in "" }
        output = output
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")

        let lines = output.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        return lines.joined(separator: "\n")
            .replacingOccurrences(of: "\n\n\n", with: "\n\n")
            .trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    private static func wrapPlainTextAsHTML(_ text: String, title: String) -> String {
        let paragraphs = text.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n\n")
            .map { "<p>\(escapeHTML($0).replacingOccurrences(of: "\n", with: "<br>"))</p>" }
            .joined(separator: "\n")

        return """
        <!DOCTYPE html>
        <html lang="en">
        <head><meta charset="utf-8"><title>\(escapeHTML(title))</title></head>
        <body>
        \(paragraphs)
        </body>
        </html>
        """
    }

    private static func renderTableHTML(rows: [[String]], title: String) -> String {
        var tableLines: [String] = ["<table>"]
        for (idx, row) in rows.enumerated() {
            let tag = idx == 0 ? "th" : "td"
            let cells = row.map { "<\(tag)>\(escapeHTML($0))</\(tag)>" }.joined()
            tableLines.append("<tr>\(cells)</tr>")
        }
        tableLines.append("</table>")

        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <title>\(escapeHTML(title))</title>
        <style>
        body { font-family: -apple-system, sans-serif; font-size: 12px; margin: 20px; }
        table { border-collapse: collapse; width: 100%; }
        th, td { border: 1px solid #d1d1d6; padding: 6px 8px; text-align: left; }
        th { background: #f2f2f7; font-weight: 600; }
        </style>
        </head>
        <body>
        \(tableLines.joined(separator: "\n"))
        </body>
        </html>
        """
    }

    // MARK: - Compiled Regex Cache

    private static let inlineCodeRegex = compileRegex("`([^`]+)`")
    private static let markdownLinkRegex = compileRegex("\\[([^\\]]+)\\]\\(([^\\)]+)\\)")
    private static let boldAsteriskRegex = compileRegex("\\*\\*(.+?)\\*\\*")
    private static let boldUnderscoreRegex = compileRegex("__(.+?)__")
    private static let italicAsteriskRegex = compileRegex("\\*([^*]+)\\*")
    private static let italicUnderscoreRegex = compileRegex("(?<!\\w)_([^_]+)_(?!\\w)")
    private static let scriptOrStyleBlockRegex = compileRegex("(?is)<(script|style)[^>]*>.*?</\\1>")
    private static let brTagRegex = compileRegex("(?i)<br\\s*/?>")
    private static let closingBlockTagRegex = compileRegex("(?i)</(p|div|h[1-6]|li|tr|blockquote|pre)>")
    private static let anyTagRegex = compileRegex("<[^>]+>")

    // HTML sanitization regexes (block remote fetches & active content in NSAttributedString HTML loader)
    private static let dangerousHTMLBlockRegex = compileRegex("(?is)<(script|iframe|object)[^>]*>.*?</\\1>")
    private static let dangerousHTMLVoidTagRegex = compileRegex("(?is)<(script|iframe|object|embed|link|base)[^>]*?/?>")
    private static let externalImgTagRegex = compileRegex("(?is)<img\\b[^>]*\\bsrc\\s*=\\s*[\"']?\\s*(https?:|//|file:)[^>]*>")
    private static let cssImportRegex = compileRegex("(?is)@import\\s+[^;]+;")
    private static let cssExternalURLRegex = compileRegex("(?is)url\\(\\s*[\"']?\\s*(https?:|//|file:)[^)]*\\)")
    private static let fileSchemeAttrRegex = compileRegex("(?is)\\b(src|href|background|poster)\\s*=\\s*[\"']?\\s*file://[^\\s\"'>]*[\"']?")

    private static func compileRegex(_ pattern: String) -> NSRegularExpression {
        // Patterns are static literals verified at compile/test time.
        try! NSRegularExpression(pattern: pattern, options: [])
    }

    private static func replacingRegex(
        _ regex: NSRegularExpression,
        in text: String,
        transform: ([String]) -> String
    ) -> String {
        let nsText = text as NSString
        let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else { return text }

        let result = NSMutableString(string: text)
        for match in matches.reversed() {
            var groups: [String] = []
            for idx in 0..<match.numberOfRanges {
                let range = match.range(at: idx)
                if range.location != NSNotFound {
                    groups.append(nsText.substring(with: range))
                } else {
                    groups.append("")
                }
            }
            let replacement = transform(groups)
            result.replaceCharacters(in: match.range, with: replacement)
        }
        return result as String
    }

    private static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func readUTF8(from url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        if let latin = String(data: data, encoding: .isoLatin1) {
            return latin
        }
        throw ConverterError.invalidInput("Could not decode text file as UTF-8.")
    }

    private static func writeUTF8(_ text: String, to url: URL) throws {
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            throw ConverterError.outputWriteFailed(error.localizedDescription)
        }
    }

    private static func writeData(_ data: Data, to url: URL) throws {
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw ConverterError.outputWriteFailed(error.localizedDescription)
        }
    }

    // MARK: - Zero-Dependency Python 3 Stdlib Scripts

    private static let jsonToYAMLPythonScript = #"""
import json, sys, re

src, dst = sys.argv[1], sys.argv[2]
with open(src, 'r', encoding='utf-8') as f:
    data = json.load(f)

PLAIN_BAD = re.compile(r'^(true|false|null|yes|no|on|off|~|[-+]?\d+(\.\d+)?)$', re.I)

def fmt_key(k):
    s = str(k)
    if s == '' or re.search(r'[:#\[\]{},&*!|>\'"%@`]|^\s|\s$', s) or PLAIN_BAD.match(s):
        return json.dumps(s, ensure_ascii=False)
    return s

def fmt_scalar(v):
    if v is None:
        return 'null'
    if isinstance(v, bool):
        return 'true' if v else 'false'
    if isinstance(v, (int, float)):
        return str(v)
    s = str(v)
    if '\n' in s:
        return json.dumps(s, ensure_ascii=False)
    if s == '' or PLAIN_BAD.match(s) or re.search(r'[:#\[\]{},&*!|>\'"%@`]|^\s|\s$', s):
        return json.dumps(s, ensure_ascii=False)
    return s

def dump(obj, indent=0):
    sp = '  ' * indent
    if isinstance(obj, dict):
        if not obj:
            return '{}'
        lines = []
        for k, v in obj.items():
            key = fmt_key(k)
            if isinstance(v, dict) and v:
                lines.append(f'{sp}{key}:')
                lines.append(dump(v, indent + 1))
            elif isinstance(v, list) and v:
                lines.append(f'{sp}{key}:')
                lines.append(dump(v, indent + 1))
            else:
                lines.append(f'{sp}{key}: {fmt_scalar(v) if not isinstance(v, (dict, list)) else ("{}" if isinstance(v, dict) else "[]")}')
        return '\n'.join(lines)
    if isinstance(obj, list):
        if not obj:
            return '[]'
        lines = []
        for item in obj:
            if isinstance(item, dict) and item:
                sub = dump(item, indent + 1).split('\n')
                lines.append(f'{sp}- {sub[0].lstrip()}')
                for line in sub[1:]:
                    lines.append(line)
            elif isinstance(item, list) and item:
                lines.append(f'{sp}-')
                lines.append(dump(item, indent + 1))
            else:
                lines.append(f'{sp}- {fmt_scalar(item) if not isinstance(item, (dict, list)) else ("{}" if isinstance(item, dict) else "[]")}')
        return '\n'.join(lines)
    return f'{sp}{fmt_scalar(obj)}'

with open(dst, 'w', encoding='utf-8') as f:
    f.write(dump(data) + '\n')
"""#

    private static let yamlToJSONPythonScript = #"""
import json, sys, re, ast

src, dst = sys.argv[1], sys.argv[2]
with open(src, 'r', encoding='utf-8') as f:
    raw_lines = f.read().splitlines()

BLOCK_HEADER_RE = re.compile(r'^([|>])([+-]?[1-9]?|[1-9]?[+-]?)$')

def strip_comment(line):
    in_s = False
    in_d = False
    esc = False
    for i, ch in enumerate(line):
        if esc:
            esc = False
            continue
        if ch == '\\' and in_d:
            esc = True
            continue
        if ch == "'" and not in_d:
            in_s = not in_s
        elif ch == '"' and not in_s:
            in_d = not in_d
        elif ch == '#' and not in_s and not in_d:
            if i == 0 or line[i - 1].isspace():
                return line[:i].rstrip()
    return line.rstrip()

def split_kv(text):
    in_s = False
    in_d = False
    esc = False
    for i, ch in enumerate(text):
        if esc:
            esc = False
            continue
        if ch == '\\' and in_d:
            esc = True
            continue
        if ch == "'" and not in_d:
            in_s = not in_s
        elif ch == '"' and not in_s:
            in_d = not in_d
        elif ch == ':' and not in_s and not in_d:
            if i + 1 == len(text) or text[i + 1].isspace():
                return text[:i].strip(), text[i + 1:].strip()
    return None

def parse_block_header(val):
    m = BLOCK_HEADER_RE.match(val.strip())
    if not m:
        return None
    style = m.group(1)
    mods = m.group(2) or ''
    chomp = '-' if '-' in mods else ('+' if '+' in mods else '')
    digits = ''.join(ch for ch in mods if ch.isdigit())
    indent_hint = int(digits) if digits else None
    return style, chomp, indent_hint

def parse_scalar(val):
    v = val.strip()
    if v == '' or v in ('null', 'Null', 'NULL', '~'):
        return None
    if v in ('true', 'True', 'TRUE'):
        return True
    if v in ('false', 'False', 'FALSE'):
        return False
    if v == '{}':
        return {}
    if v == '[]':
        return []
    if v.startswith('"') and v.endswith('"') and len(v) >= 2:
        try:
            return json.loads(v)
        except Exception:
            return v[1:-1]
    if v.startswith("'") and v.endswith("'") and len(v) >= 2:
        return v[1:-1].replace("''", "'")
    if (v.startswith('[') and v.endswith(']')) or (v.startswith('{') and v.endswith('}')):
        try:
            return json.loads(v)
        except Exception:
            try:
                return ast.literal_eval(v)
            except Exception:
                pass
    if re.match(r'^[-+]?\d+$', v):
        return int(v)
    if re.match(r'^[-+]?(\d+\.\d*|\.\d+)([eE][-+]?\d+)?$', v):
        return float(v)
    return v

def to_json_safe(val):
    if isinstance(val, dict):
        return {str(k): to_json_safe(v) for k, v in val.items()}
    if isinstance(val, (list, tuple)):
        return [to_json_safe(x) for x in val]
    if isinstance(val, set):
        return [to_json_safe(x) for x in sorted(val, key=str)]
    return val

# Keep raw text for every line so block scalars preserve '#' and blank lines verbatim.
entries = []
in_block_scalar = False
block_parent_indent = -1
for raw in raw_lines:
    stripped_raw = raw.lstrip(' ')
    raw_indent = len(raw) - len(stripped_raw)
    if in_block_scalar:
        if stripped_raw == '' or raw_indent > block_parent_indent:
            entries.append((raw_indent, raw, True))
            continue
        in_block_scalar = False
        block_parent_indent = -1

    cleaned = strip_comment(raw)
    if not cleaned.strip() or cleaned.strip() in ('---', '...'):
        continue
    indent = len(cleaned) - len(cleaned.lstrip(' '))
    content = cleaned.strip()
    entries.append((indent, content, False))

    kv = split_kv(content)
    if kv is not None and parse_block_header(kv[1]) is not None:
        in_block_scalar = True
        block_parent_indent = indent
    elif content.startswith('- ') and parse_block_header(content[2:].strip()) is not None:
        in_block_scalar = True
        block_parent_indent = indent

def consume_block_scalar(idx, parent_indent, header):
    style, chomp, indent_hint = header
    raw_collected = []
    while idx < len(entries) and entries[idx][2]:
        raw_collected.append(entries[idx][1])
        idx += 1

    # Determine base indentation for the scalar body
    block_indent = None
    if indent_hint is not None:
        block_indent = parent_indent + indent_hint
    else:
        for line in raw_collected:
            if line.strip() != '':
                block_indent = len(line) - len(line.lstrip(' '))
                break
    if block_indent is None:
        return '', idx

    trimmed_lines = []
    for line in raw_collected:
        if len(line) >= block_indent:
            trimmed_lines.append(line[block_indent:])
        else:
            trimmed_lines.append('')

    if style == '|':
        text = '\n'.join(trimmed_lines)
    else:
        # Folded scalar: join adjacent non-empty lines with a space, keep blank line breaks.
        paragraphs = []
        buf = []
        for l in trimmed_lines:
            if l == '':
                if buf:
                    paragraphs.append(' '.join(buf))
                    buf = []
                paragraphs.append('')
            else:
                buf.append(l)
        if buf:
            paragraphs.append(' '.join(buf))
        text = '\n'.join(paragraphs)

    if chomp == '-':
        text = text.rstrip('\n')
    elif chomp == '+':
        text = text + '\n' if trimmed_lines else ''
    else:
        text = text.rstrip('\n')
        if text:
            text += '\n'
    return text, idx

def parse_block(idx, min_indent):
    if idx >= len(entries):
        return None, idx
    indent, content, _ = entries[idx]
    if indent < min_indent:
        return None, idx
    if content.startswith('- ') or content == '-':
        return parse_list(idx, indent)
    if split_kv(content) is not None:
        return parse_dict(idx, indent)
    return parse_scalar(content), idx + 1

def parse_list(idx, list_indent):
    arr = []
    while idx < len(entries):
        indent, content, is_raw = entries[idx]
        if is_raw or indent < list_indent:
            break
        if indent != list_indent or not (content.startswith('- ') or content == '-'):
            break
        rest = content[2:].strip() if content.startswith('- ') else ''
        idx += 1
        header = parse_block_header(rest)
        if rest == '':
            if idx < len(entries) and not entries[idx][2] and entries[idx][0] > list_indent:
                val, idx = parse_block(idx, entries[idx][0])
                arr.append(val)
            else:
                arr.append(None)
        elif header is not None:
            val, idx = consume_block_scalar(idx, list_indent, header)
            arr.append(val)
        else:
            kv = split_kv(rest)
            if kv is not None:
                k, v = kv
                item_dict = {}
                key = str(parse_scalar(k))
                v_header = parse_block_header(v)
                if v == '' and idx < len(entries) and not entries[idx][2] and entries[idx][0] > list_indent:
                    item_dict[key], idx = parse_block(idx, entries[idx][0])
                elif v_header is not None:
                    item_dict[key], idx = consume_block_scalar(idx, list_indent, v_header)
                else:
                    item_dict[key] = parse_scalar(v)
                if idx < len(entries) and not entries[idx][2] and entries[idx][0] > list_indent:
                    extra, idx = parse_dict(idx, entries[idx][0])
                    if isinstance(extra, dict):
                        item_dict.update(extra)
                arr.append(item_dict)
            else:
                arr.append(parse_scalar(rest))
    return arr, idx

def parse_dict(idx, dict_indent):
    obj = {}
    while idx < len(entries):
        indent, content, is_raw = entries[idx]
        if is_raw or indent < dict_indent or indent != dict_indent:
            break
        kv = split_kv(content)
        if kv is None:
            break
        k, v = kv
        key = str(parse_scalar(k))
        idx += 1
        header = parse_block_header(v)
        if v == '':
            if idx < len(entries) and not entries[idx][2] and entries[idx][0] > dict_indent:
                val, idx = parse_block(idx, entries[idx][0])
                obj[key] = val
            else:
                obj[key] = None
        elif header is not None:
            val, idx = consume_block_scalar(idx, dict_indent, header)
            obj[key] = val
        else:
            obj[key] = parse_scalar(v)
    return obj, idx

result, _ = parse_block(0, 0) if entries else ({}, 0)
with open(dst, 'w', encoding='utf-8') as f:
    json.dump(to_json_safe(result), f, indent=2, ensure_ascii=False)
    f.write('\n')
"""#

    private static let csvToXLSXPythonScript = #"""
import csv, sys, zipfile, re
from xml.sax.saxutils import escape

src, dst = sys.argv[1], sys.argv[2]
with open(src, 'r', encoding='utf-8-sig', newline='') as f:
    rows = list(csv.reader(f))

def col_letter(idx):
    s = ''
    n = idx + 1
    while n > 0:
        n, rem = divmod(n - 1, 26)
        s = chr(65 + rem) + s
    return s

# Preserve leading-zero strings like "00123" as inlineStr instead of numbers.
num_re = re.compile(r'^-?(?:0|[1-9]\d*)(?:\.\d+)?$')
illegal_xml_re = re.compile(r'[\x00-\x08\x0B\x0C\x0E-\x1F]')

sheet_rows = []
for r_idx, row in enumerate(rows, start=1):
    cells = []
    for c_idx, val in enumerate(row):
        ref = f'{col_letter(c_idx)}{r_idx}'
        if val != '' and num_re.match(val):
            cells.append(f'<c r="{ref}"><v>{val}</v></c>')
        else:
            cleaned = illegal_xml_re.sub('', val)
            safe = escape(cleaned)
            cells.append(f'<c r="{ref}" t="inlineStr"><is><t xml:space="preserve">{safe}</t></is></c>')
    sheet_rows.append(f'<row r="{r_idx}">{"".join(cells)}</row>')

sheet_xml = (
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
    '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
    f'<sheetData>{"".join(sheet_rows)}</sheetData>'
    '</worksheet>'
)

content_types = (
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
    '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
    '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
    '<Default Extension="xml" ContentType="application/xml"/>'
    '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
    '<Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>'
    '<Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>'
    '</Types>'
)

rels = (
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
    '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
    '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>'
    '</Relationships>'
)

workbook = (
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
    '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
    'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
    '<sheets><sheet name="Sheet1" sheetId="1" r:id="rId1"/></sheets>'
    '</workbook>'
)

workbook_rels = (
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
    '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
    '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>'
    '<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>'
    '</Relationships>'
)

styles = (
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
    '<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
    '<fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>'
    '<fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills>'
    '<borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>'
    '<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>'
    '<cellXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/></cellXfs>'
    '</styleSheet>'
)

with zipfile.ZipFile(dst, 'w', compression=zipfile.ZIP_DEFLATED) as zf:
    zf.writestr('[Content_Types].xml', content_types)
    zf.writestr('_rels/.rels', rels)
    zf.writestr('xl/workbook.xml', workbook)
    zf.writestr('xl/_rels/workbook.xml.rels', workbook_rels)
    zf.writestr('xl/styles.xml', styles)
    zf.writestr('xl/worksheets/sheet1.xml', sheet_xml)
"""#

    private static let xlsxToCSVPythonScript = #"""
import csv, sys, zipfile, re
import xml.etree.ElementTree as ET

src, dst = sys.argv[1], sys.argv[2]
MAX_ENTRY_BYTES = 128 * 1024 * 1024

def col_index(ref):
    m = re.match(r'([A-Za-z]+)', ref or '')
    if not m:
        return 0
    idx = 0
    for ch in m.group(1).upper():
        idx = idx * 26 + (ord(ch) - 64)
    return idx - 1

def local(tag):
    return tag.split('}', 1)[1] if '}' in tag else tag

def read_zip_capped(zf, name):
    info = zf.getinfo(name)
    if info.file_size > MAX_ENTRY_BYTES:
        raise RuntimeError(f'XLSX entry {name} exceeds maximum allowed size.')
    with zf.open(info, 'r') as entry:
        data = entry.read(MAX_ENTRY_BYTES + 1)
    if len(data) > MAX_ENTRY_BYTES:
        raise RuntimeError(f'XLSX entry {name} exceeds maximum allowed size.')
    return data

def sheet_sort_key(path):
    m = re.search(r'sheet(\d+)\.xml$', path)
    return (0, int(m.group(1)), path) if m else (1, 0, path)

def resolve_first_sheet(zf, names):
    if 'xl/workbook.xml' in names and 'xl/_rels/workbook.xml.rels' in names:
        try:
            rels_root = ET.fromstring(read_zip_capped(zf, 'xl/_rels/workbook.xml.rels'))
            rid_to_target = {}
            for rel in rels_root:
                if local(rel.tag) == 'Relationship':
                    rid = rel.attrib.get('Id', '')
                    target = rel.attrib.get('Target', '').lstrip('/')
                    if rid and target:
                        if not target.startswith('xl/'):
                            target = 'xl/' + target
                        rid_to_target[rid] = target
            wb_root = ET.fromstring(read_zip_capped(zf, 'xl/workbook.xml'))
            for el in wb_root.iter():
                if local(el.tag) == 'sheet':
                    for attr_k, attr_v in el.attrib.items():
                        if local(attr_k) == 'id' and attr_v in rid_to_target:
                            candidate = rid_to_target[attr_v]
                            if candidate in names:
                                return candidate
        except Exception:
            pass
    sheet_candidates = sorted(
        (n for n in names if n.startswith('xl/worksheets/sheet') and n.endswith('.xml')),
        key=sheet_sort_key
    )
    return sheet_candidates[0] if sheet_candidates else None

with zipfile.ZipFile(src, 'r') as zf:
    names = set(zf.namelist())
    shared = []
    if 'xl/sharedStrings.xml' in names:
        ss_root = ET.fromstring(read_zip_capped(zf, 'xl/sharedStrings.xml'))
        for si in ss_root:
            if local(si.tag) == 'si':
                texts = [el.text or '' for el in si.iter() if local(el.tag) == 't']
                shared.append(''.join(texts))

    first_sheet = resolve_first_sheet(zf, names)
    if not first_sheet:
        raise RuntimeError('No worksheet found inside XLSX archive.')

    ws_root = ET.fromstring(read_zip_capped(zf, first_sheet))
    rows_out = []
    for row in ws_root.iter():
        if local(row.tag) != 'row':
            continue
        cells = {}
        max_col = -1
        next_col = 0
        for c in row:
            if local(c.tag) != 'c':
                continue
            ref = c.attrib.get('r')
            c_idx = col_index(ref) if ref else next_col
            next_col = c_idx + 1
            if c_idx > max_col:
                max_col = c_idx
            ctype = c.attrib.get('t', '')
            val = ''
            if ctype == 's':
                v_el = next((ch for ch in c if local(ch.tag) == 'v'), None)
                if v_el is not None and v_el.text is not None:
                    s_idx = int(v_el.text)
                    val = shared[s_idx] if 0 <= s_idx < len(shared) else ''
            elif ctype == 'inlineStr':
                val = ''.join(el.text or '' for el in c.iter() if local(el.tag) == 't')
            elif ctype == 'b':
                v_el = next((ch for ch in c if local(ch.tag) == 'v'), None)
                val = 'true' if (v_el is not None and v_el.text == '1') else 'false'
            else:
                v_el = next((ch for ch in c if local(ch.tag) == 'v'), None)
                val = v_el.text or '' if v_el is not None else ''
            cells[c_idx] = val
        if max_col >= 0:
            rows_out.append([cells.get(i, '') for i in range(max_col + 1)])
        else:
            rows_out.append([])

with open(dst, 'w', encoding='utf-8', newline='') as f:
    writer = csv.writer(f)
    writer.writerows(rows_out)
"""#
}
