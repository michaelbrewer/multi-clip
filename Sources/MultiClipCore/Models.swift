import Foundation

public enum ClipKind: String, Codable, Sendable, CaseIterable {
    case text
    case richText = "rich_text"
    case image
    case file
}

public enum PasteMode: String, Sendable {
    case plain
    case rich
    case fileReference
    case filePath
}

public struct ClipDraft: Sendable {
    public let kind: ClipKind
    public let plainText: String?
    public let rtfData: Data?
    public let htmlData: Data?
    public let pngData: Data?
    public let imageWidth: Int?
    public let imageHeight: Int?
    public let filePaths: [String]
    public let sourceApp: String?
    public let sourceURL: String?

    public init(
        kind: ClipKind,
        plainText: String? = nil,
        rtfData: Data? = nil,
        htmlData: Data? = nil,
        pngData: Data? = nil,
        imageWidth: Int? = nil,
        imageHeight: Int? = nil,
        filePaths: [String] = [],
        sourceApp: String? = nil,
        sourceURL: String? = nil
    ) {
        self.kind = kind
        self.plainText = plainText
        self.rtfData = rtfData
        self.htmlData = htmlData
        self.pngData = pngData
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.filePaths = filePaths
        self.sourceApp = sourceApp
        self.sourceURL = sourceURL
    }

    public var estimatedByteSize: Int {
        var total = 0
        if let plainText { total += plainText.utf8.count }
        if let rtfData { total += rtfData.count }
        if let htmlData { total += htmlData.count }
        if let pngData { total += pngData.count }
        for path in filePaths { total += path.utf8.count }
        return total
    }
}

public struct ClipItem: Identifiable, Codable, Equatable, Sendable {
    public let id: Int64
    public let kind: ClipKind
    public let contentHash: String
    public let plainText: String?
    public let maskedText: String?
    public let rtfData: Data?
    public let htmlData: Data?
    public let imagePath: String?
    public let imageWidth: Int?
    public let imageHeight: Int?
    public let filePaths: [String]
    public let sourceApp: String?
    public let sourceURL: String?
    public let byteSize: Int
    public let pinned: Bool
    public let masked: Bool
    public let hasFormatting: Bool
    public let createdAt: Date
    public let updatedAt: Date

    public init(
        id: Int64,
        kind: ClipKind,
        contentHash: String,
        plainText: String?,
        maskedText: String? = nil,
        rtfData: Data?,
        htmlData: Data?,
        imagePath: String?,
        imageWidth: Int?,
        imageHeight: Int?,
        filePaths: [String],
        sourceApp: String?,
        sourceURL: String?,
        byteSize: Int,
        pinned: Bool,
        masked: Bool = false,
        hasFormatting: Bool? = nil,
        createdAt: Date,
        updatedAt: Date
    ) {
        self.id = id
        self.kind = kind
        self.contentHash = contentHash
        self.plainText = plainText
        self.maskedText = maskedText
        self.rtfData = rtfData
        self.htmlData = htmlData
        self.imagePath = imagePath
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.filePaths = filePaths
        self.sourceApp = sourceApp
        self.sourceURL = sourceURL
        self.byteSize = byteSize
        self.pinned = pinned
        self.masked = masked
        self.hasFormatting = hasFormatting ?? (kind == .richText && (rtfData != nil || htmlData != nil))
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var isRichFormatted: Bool {
        hasFormatting
    }

    public var browsablePath: String? {
        switch kind {
        case .image:
            return imagePath
        case .file:
            return filePaths.first
        case .text, .richText:
            return nil
        }
    }

    public var previewLine: String {
        previewLine(revealed: false)
    }

    public func previewLine(revealed: Bool) -> String {
        switch kind {
        case .text, .richText:
            let raw: String
            if masked && !revealed {
                raw = maskedText ?? plainText ?? ""
            } else {
                raw = plainText ?? ""
            }
            let collapsed = raw
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\t", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if collapsed.count > 120 {
                return String(collapsed.prefix(120)) + "…"
            }
            return collapsed.isEmpty ? "(empty text)" : collapsed
        case .image:
            let filename = imagePath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Image"
            if let w = imageWidth, let h = imageHeight, w > 0, h > 0 {
                return "\(filename) (\(w)×\(h))"
            }
            return filename
        case .file:
            if filePaths.count == 1, let first = filePaths.first {
                return URL(fileURLWithPath: first).lastPathComponent
            }
            if let first = filePaths.first {
                let name = URL(fileURLWithPath: first).lastPathComponent
                return "\(name) +\(filePaths.count - 1) more"
            }
            return "(empty files)"
        }
    }

    public var formattedByteSize: String {
        ByteCountFormatter.string(fromByteCount: Int64(byteSize), countStyle: .file)
    }
}

public struct ClipStats: Equatable, Sendable {
    public let totalItems: Int
    public let pinnedItems: Int
    public let imageItems: Int
    public let totalBytes: Int64

    public init(totalItems: Int, pinnedItems: Int, imageItems: Int, totalBytes: Int64) {
        self.totalItems = totalItems
        self.pinnedItems = pinnedItems
        self.imageItems = imageItems
        self.totalBytes = totalBytes
    }
}
