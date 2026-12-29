import Foundation

public enum ConversionCategory: String, CaseIterable, Codable, Sendable, Identifiable {
    case image
    case video
    case audio
    case document
    case archive

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .image:
            return "Image"
        case .video:
            return "Video"
        case .audio:
            return "Audio"
        case .document:
            return "Document"
        case .archive:
            return "Archive"
        }
    }

    public var iconName: String {
        switch self {
        case .image:
            return "photo.fill"
        case .video:
            return "film.fill"
        case .audio:
            return "waveform"
        case .document:
            return "doc.text.fill"
        case .archive:
            return "archivebox.fill"
        }
    }
}

public struct FileFormat: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: String
    public let displayName: String
    public let fileExtension: String
    public let category: ConversionCategory
    public let mimeType: String
    public let supportsInput: Bool
    public let supportsOutput: Bool

    public init(
        id: String,
        displayName: String,
        fileExtension: String,
        category: ConversionCategory,
        mimeType: String,
        supportsInput: Bool = true,
        supportsOutput: Bool = true
    ) {
        self.id = id
        self.displayName = displayName
        self.fileExtension = fileExtension
        self.category = category
        self.mimeType = mimeType
        self.supportsInput = supportsInput
        self.supportsOutput = supportsOutput
    }
}

public enum QualityPreset: String, CaseIterable, Codable, Sendable, Identifiable {
    case lossless
    case balanced
    case webOptimized

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .lossless:
            return "Lossless"
        case .balanced:
            return "Balanced"
        case .webOptimized:
            return "Web Optimized"
        }
    }

    public var summary: String {
        switch self {
        case .lossless:
            return "Maximum fidelity with larger output size"
        case .balanced:
            return "Recommended quality and compact file size"
        case .webOptimized:
            return "Smallest size tuned for fast sharing"
        }
    }
}

public enum ConversionStatus: Sendable, Equatable {
    case pending
    case running(Double)
    case completed(URL)
    case failed(String)
    case cancelled
}

public struct ConversionJob: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let sourceURL: URL
    public let sourceFormat: FileFormat?
    public let targetFormat: FileFormat
    public let preset: QualityPreset
    public let isExtractAction: Bool
    public var status: ConversionStatus
    public var outputURL: URL?
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        sourceURL: URL,
        sourceFormat: FileFormat? = nil,
        targetFormat: FileFormat,
        preset: QualityPreset = .balanced,
        isExtractAction: Bool = false,
        status: ConversionStatus = .pending,
        outputURL: URL? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.sourceURL = sourceURL
        self.sourceFormat = sourceFormat
        self.targetFormat = targetFormat
        self.preset = preset
        self.isExtractAction = isExtractAction
        self.status = status
        self.outputURL = outputURL
        self.createdAt = createdAt
    }
}

public enum ConverterOutputLocation: Codable, Sendable, Equatable, Hashable {
    case sameAsSource
    case custom(String)
}
