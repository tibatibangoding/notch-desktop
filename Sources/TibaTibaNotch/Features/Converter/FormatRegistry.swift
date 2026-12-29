import Foundation
import UniformTypeIdentifiers

public enum FormatRegistry {
    // MARK: - Image Formats

    public static let png = FileFormat(
        id: "png",
        displayName: "PNG",
        fileExtension: "png",
        category: .image,
        mimeType: "image/png"
    )

    public static let jpg = FileFormat(
        id: "jpg",
        displayName: "JPG",
        fileExtension: "jpg",
        category: .image,
        mimeType: "image/jpeg"
    )

    public static let webp = FileFormat(
        id: "webp",
        displayName: "WebP",
        fileExtension: "webp",
        category: .image,
        mimeType: "image/webp"
    )

    public static let heic = FileFormat(
        id: "heic",
        displayName: "HEIC",
        fileExtension: "heic",
        category: .image,
        mimeType: "image/heic"
    )

    public static let avif = FileFormat(
        id: "avif",
        displayName: "AVIF",
        fileExtension: "avif",
        category: .image,
        mimeType: "image/avif"
    )

    public static let tiff = FileFormat(
        id: "tiff",
        displayName: "TIFF",
        fileExtension: "tiff",
        category: .image,
        mimeType: "image/tiff"
    )

    public static let bmp = FileFormat(
        id: "bmp",
        displayName: "BMP",
        fileExtension: "bmp",
        category: .image,
        mimeType: "image/bmp"
    )

    public static let ico = FileFormat(
        id: "ico",
        displayName: "ICO",
        fileExtension: "ico",
        category: .image,
        mimeType: "image/x-icon"
    )

    public static let svg = FileFormat(
        id: "svg",
        displayName: "SVG",
        fileExtension: "svg",
        category: .image,
        mimeType: "image/svg+xml",
        supportsInput: true,
        supportsOutput: false
    )

    // MARK: - Video Formats

    public static let mp4 = FileFormat(
        id: "mp4",
        displayName: "MP4 (H.264)",
        fileExtension: "mp4",
        category: .video,
        mimeType: "video/mp4"
    )

    public static let mp4Hevc = FileFormat(
        id: "mp4_hevc",
        displayName: "MP4 (HEVC)",
        fileExtension: "mp4",
        category: .video,
        mimeType: "video/mp4"
    )

    public static let mov = FileFormat(
        id: "mov",
        displayName: "MOV",
        fileExtension: "mov",
        category: .video,
        mimeType: "video/quicktime"
    )

    public static let webm = FileFormat(
        id: "webm",
        displayName: "WebM",
        fileExtension: "webm",
        category: .video,
        mimeType: "video/webm"
    )

    public static let mkv = FileFormat(
        id: "mkv",
        displayName: "MKV",
        fileExtension: "mkv",
        category: .video,
        mimeType: "video/x-matroska"
    )

    public static let avi = FileFormat(
        id: "avi",
        displayName: "AVI",
        fileExtension: "avi",
        category: .video,
        mimeType: "video/x-msvideo"
    )

    public static let gif = FileFormat(
        id: "gif",
        displayName: "GIF",
        fileExtension: "gif",
        category: .video,
        mimeType: "image/gif"
    )

    // MARK: - Audio Formats

    public static let mp3 = FileFormat(
        id: "mp3",
        displayName: "MP3",
        fileExtension: "mp3",
        category: .audio,
        mimeType: "audio/mpeg"
    )

    public static let wav = FileFormat(
        id: "wav",
        displayName: "WAV",
        fileExtension: "wav",
        category: .audio,
        mimeType: "audio/wav"
    )

    public static let flac = FileFormat(
        id: "flac",
        displayName: "FLAC",
        fileExtension: "flac",
        category: .audio,
        mimeType: "audio/flac"
    )

    public static let m4a = FileFormat(
        id: "m4a",
        displayName: "M4A",
        fileExtension: "m4a",
        category: .audio,
        mimeType: "audio/mp4"
    )

    public static let ogg = FileFormat(
        id: "ogg",
        displayName: "OGG",
        fileExtension: "ogg",
        category: .audio,
        mimeType: "audio/ogg"
    )

    public static let opus = FileFormat(
        id: "opus",
        displayName: "Opus",
        fileExtension: "opus",
        category: .audio,
        mimeType: "audio/opus"
    )

    // MARK: - Document Formats

    public static let pdf = FileFormat(
        id: "pdf",
        displayName: "PDF",
        fileExtension: "pdf",
        category: .document,
        mimeType: "application/pdf"
    )

    public static let docx = FileFormat(
        id: "docx",
        displayName: "DOCX",
        fileExtension: "docx",
        category: .document,
        mimeType: "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
    )

    public static let md = FileFormat(
        id: "md",
        displayName: "Markdown",
        fileExtension: "md",
        category: .document,
        mimeType: "text/markdown"
    )

    public static let html = FileFormat(
        id: "html",
        displayName: "HTML",
        fileExtension: "html",
        category: .document,
        mimeType: "text/html"
    )

    public static let txt = FileFormat(
        id: "txt",
        displayName: "TXT",
        fileExtension: "txt",
        category: .document,
        mimeType: "text/plain"
    )

    public static let csv = FileFormat(
        id: "csv",
        displayName: "CSV",
        fileExtension: "csv",
        category: .document,
        mimeType: "text/csv"
    )

    public static let xlsx = FileFormat(
        id: "xlsx",
        displayName: "XLSX",
        fileExtension: "xlsx",
        category: .document,
        mimeType: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
    )

    public static let json = FileFormat(
        id: "json",
        displayName: "JSON",
        fileExtension: "json",
        category: .document,
        mimeType: "application/json"
    )

    public static let yaml = FileFormat(
        id: "yaml",
        displayName: "YAML",
        fileExtension: "yaml",
        category: .document,
        mimeType: "application/x-yaml"
    )

    // MARK: - Archive Formats

    public static let zip = FileFormat(
        id: "zip",
        displayName: "ZIP",
        fileExtension: "zip",
        category: .archive,
        mimeType: "application/zip"
    )

    public static let tarGz = FileFormat(
        id: "tar_gz",
        displayName: "TAR.GZ",
        fileExtension: "tar.gz",
        category: .archive,
        mimeType: "application/gzip"
    )

    public static let sevenZ = FileFormat(
        id: "7z",
        displayName: "7Z",
        fileExtension: "7z",
        category: .archive,
        mimeType: "application/x-7z-compressed"
    )

    public static let extractFormat = FileFormat(
        id: "extract",
        displayName: "Extract",
        fileExtension: "",
        category: .archive,
        mimeType: "application/octet-stream",
        supportsInput: false,
        supportsOutput: true
    )

    // MARK: - Registry Collections

    public static let allFormats: [FileFormat] = [
        // Image
        png, jpg, webp, heic, avif, tiff, bmp, ico, svg,
        // Video
        mp4, mp4Hevc, mov, webm, mkv, avi, gif,
        // Audio
        mp3, wav, flac, m4a, ogg, opus,
        // Document
        pdf, docx, md, html, txt, csv, xlsx, json, yaml,
        // Archive
        zip, tarGz, sevenZ
    ]

    private static let formatsByID: [String: FileFormat] = {
        var map: [String: FileFormat] = [:]
        for format in allFormats {
            map[format.id] = format
        }
        map[extractFormat.id] = extractFormat
        return map
    }()

    private static let extensionAliases: [String: String] = [
        "png": "png",
        "jpg": "jpg",
        "jpeg": "jpg",
        "jpe": "jpg",
        "jfif": "jpg",
        "webp": "webp",
        "heic": "heic",
        "heif": "heic",
        "avif": "avif",
        "tiff": "tiff",
        "tif": "tiff",
        "bmp": "bmp",
        "dib": "bmp",
        "ico": "ico",
        "svg": "svg",
        "svgz": "svg",
        "mp4": "mp4",
        "m4v": "mp4",
        "mov": "mov",
        "qt": "mov",
        "webm": "webm",
        "mkv": "mkv",
        "avi": "avi",
        "gif": "gif",
        "mp3": "mp3",
        "wav": "wav",
        "wave": "wav",
        "flac": "flac",
        "m4a": "m4a",
        "aac": "m4a",
        "ogg": "ogg",
        "oga": "ogg",
        "opus": "opus",
        "pdf": "pdf",
        "docx": "docx",
        "md": "md",
        "markdown": "md",
        "mkd": "md",
        "html": "html",
        "htm": "html",
        "txt": "txt",
        "text": "txt",
        "log": "txt",
        "csv": "csv",
        "xlsx": "xlsx",
        "json": "json",
        "yaml": "yaml",
        "yml": "yaml",
        "zip": "zip",
        "tgz": "tar_gz",
        "7z": "7z"
    ]

    // MARK: - Lookup Methods

    public static func format(forID id: String) -> FileFormat? {
        formatsByID[id]
    }

    public static func formats(in category: ConversionCategory) -> [FileFormat] {
        allFormats.filter { $0.category == category }
    }

    public static func detectFormat(for url: URL) -> FileFormat? {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            return nil
        }

        let lowerName = url.lastPathComponent.lowercased()

        if lowerName.hasSuffix(".tar.gz") || lowerName.hasSuffix(".tgz") {
            return tarGz
        }

        let ext = url.pathExtension.lowercased()
        if !ext.isEmpty, let id = extensionAliases[ext], let format = formatsByID[id] {
            return format
        }

        // UTType fallback
        var utType: UTType?
        if !ext.isEmpty {
            utType = UTType(filenameExtension: ext)
        }
        if utType == nil {
            utType = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType
        }

        if let type = utType {
            if let matched = format(for: type) {
                return matched
            }
        }

        return nil
    }

    public static func targetFormats(for sourceFormat: FileFormat?) -> [FileFormat] {
        guard let source = sourceFormat else {
            return [png, jpg, webp, pdf, mp4, mp3, zip, tarGz]
        }

        switch source.category {
        case .image:
            if source.id == svg.id {
                return [png, jpg, webp, tiff, ico, pdf, bmp, heic, avif]
            }
            let imageTargets = [png, jpg, webp, heic, avif, tiff, bmp, ico]
                .filter { $0.supportsOutput && $0.id != source.id }
            return imageTargets + [pdf]

        case .video:
            let videoTargets = [mp4, mp4Hevc, mov, webm, mkv, avi, gif]
                .filter { $0.supportsOutput && $0.id != source.id }
            let audioExtractionTargets = [mp3, wav, flac, m4a, ogg, opus]
            return videoTargets + audioExtractionTargets

        case .audio:
            return [mp3, wav, flac, m4a, ogg, opus]
                .filter { $0.supportsOutput && $0.id != source.id }

        case .document:
            return documentTargets(for: source)

        case .archive:
            let others = [zip, tarGz, sevenZ].filter { $0.id != source.id }
            return [extractFormat] + others
        }
    }

    public static func defaultTarget(for sourceFormat: FileFormat?) -> FileFormat? {
        let targets = targetFormats(for: sourceFormat)
        guard let source = sourceFormat else {
            return targets.first
        }

        let preferredID: String?
        switch source.id {
        case "png": preferredID = "webp"
        case "jpg": preferredID = "png"
        case "webp": preferredID = "png"
        case "heic": preferredID = "jpg"
        case "avif": preferredID = "png"
        case "tiff": preferredID = "png"
        case "bmp": preferredID = "png"
        case "ico": preferredID = "png"
        case "svg": preferredID = "png"
        case "mov": preferredID = "mp4"
        case "mp4": preferredID = "gif"
        case "mp4_hevc": preferredID = "mp4"
        case "webm": preferredID = "mp4"
        case "mkv": preferredID = "mp4"
        case "avi": preferredID = "mp4"
        case "gif": preferredID = "mp4"
        case "wav": preferredID = "mp3"
        case "flac": preferredID = "m4a"
        case "mp3": preferredID = "m4a"
        case "m4a": preferredID = "mp3"
        case "ogg": preferredID = "mp3"
        case "opus": preferredID = "mp3"
        case "md": preferredID = "html"
        case "html": preferredID = "pdf"
        case "txt": preferredID = "pdf"
        case "docx": preferredID = "pdf"
        case "pdf": preferredID = "txt"
        case "csv": preferredID = "json"
        case "xlsx": preferredID = "csv"
        case "json": preferredID = "yaml"
        case "yaml": preferredID = "json"
        case "zip", "tar_gz", "7z": preferredID = "extract"
        default: preferredID = nil
        }

        if let preferredID = preferredID, let match = targets.first(where: { $0.id == preferredID }) {
            return match
        }
        return targets.first
    }

    // MARK: - Private Helpers

    private static func documentTargets(for source: FileFormat) -> [FileFormat] {
        switch source.id {
        case "pdf":
            return [txt, md, html, docx]
        case "docx":
            return [pdf, html, txt, md]
        case "md":
            return [html, pdf, docx, txt]
        case "html":
            return [pdf, txt, docx, md]
        case "txt":
            return [pdf, html, docx, md]
        case "csv":
            return [json, xlsx, html, txt]
        case "xlsx":
            return [csv, json]
        case "json":
            return [yaml, csv, txt]
        case "yaml":
            return [json, txt]
        default:
            return [pdf, docx, md, html, txt, csv, xlsx, json, yaml]
                .filter { $0.id != source.id }
        }
    }

    private static func format(for type: UTType) -> FileFormat? {
        if type.conforms(to: .png) { return png }
        if type.conforms(to: .jpeg) { return jpg }
        if type.conforms(to: .webP) { return webp }
        if type.conforms(to: .heic) { return heic }
        if type.conforms(to: .tiff) { return tiff }
        if type.conforms(to: .bmp) { return bmp }
        if type.conforms(to: .ico) { return ico }
        if type.conforms(to: .svg) { return svg }
        if type.conforms(to: .gif) { return gif }
        if type.conforms(to: .pdf) { return pdf }
        if type.conforms(to: .json) { return json }
        if type.conforms(to: .html) { return html }
        if type.conforms(to: .commaSeparatedText) { return csv }
        if type.conforms(to: .mpeg4Movie) { return mp4 }
        if type.conforms(to: .quickTimeMovie) { return mov }
        if type.conforms(to: .avi) { return avi }
        if type.conforms(to: .mp3) { return mp3 }
        if type.conforms(to: .wav) { return wav }
        if type.conforms(to: .mpeg4Audio) { return m4a }
        if type.conforms(to: .zip) { return zip }
        if type.conforms(to: .plainText) { return txt }
        if type.conforms(to: .image) { return png }
        if type.conforms(to: .movie) { return mp4 }
        if type.conforms(to: .audio) { return mp3 }
        return nil
    }
}
