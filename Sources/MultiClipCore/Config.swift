import Foundation

public struct MultiClipPaths: Sendable {
    public let appSupportDir: URL
    public let configURL: URL
    public let databaseURL: URL
    public let defaultImagesDir: URL

    public init(baseDir: URL? = nil, defaultImagesDir: URL? = nil) {
        let fm = FileManager.default
        if let baseDir {
            self.appSupportDir = baseDir
            self.defaultImagesDir = defaultImagesDir ?? baseDir.appendingPathComponent("images", isDirectory: true)
        } else if let envHome = ProcessInfo.processInfo.environment["MULTICLIP_HOME"], !envHome.isEmpty {
            let expanded = (envHome as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expanded, isDirectory: true)
            self.appSupportDir = url
            self.defaultImagesDir = defaultImagesDir ?? url.appendingPathComponent("images", isDirectory: true)
        } else {
            let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
            self.appSupportDir = appSupport.appendingPathComponent("MultiClip", isDirectory: true)
            let pictures = fm.urls(for: .picturesDirectory, in: .userDomainMask).first
                ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Pictures", isDirectory: true)
            self.defaultImagesDir = defaultImagesDir ?? pictures.appendingPathComponent("MultiClip", isDirectory: true)
        }
        self.configURL = self.appSupportDir.appendingPathComponent("config.json", isDirectory: false)
        self.databaseURL = self.appSupportDir.appendingPathComponent("history.sqlite3", isDirectory: false)
    }

    public static var `default`: MultiClipPaths { MultiClipPaths() }
}

public struct MultiClipConfig: Codable, Equatable, Sendable {
    public var plainTextDefault: Bool
    public var maxItems: Int
    public var expiryHours: Int
    public var sensitiveExpiryMinutes: Int
    public var maxStorageMB: Int
    public var maxItemSizeMB: Int
    public var pollIntervalMs: Int
    public var imagesDir: String
    public var ignoreRemoteClipboard: Bool
    public var maskSensitiveData: Bool
    public var excludedPlainTextApps: [String]
    public var ignoredApps: [String]

    public static let defaultIgnoredApps: [String] = [
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.bitwarden.desktop",
        "com.apple.Passwords",
        "com.apple.keychainaccess",
        "org.keepassxc.keepassxc",
        "ch.protonmail.pass",
        "me.proton.pass.electron",
        "com.nordsec.nordpass",
        "com.nordpass.macos",
        "com.dashlane.Dashlane",
        "in.sinew.Enpass-Desktop",
        "com.lastpass.LastPass",
        "com.strongboxsafe.Strongbox-Mac"
    ]

    public init(
        plainTextDefault: Bool = true,
        maxItems: Int = 200,
        expiryHours: Int = 168,
        sensitiveExpiryMinutes: Int = 15,
        maxStorageMB: Int = 250,
        maxItemSizeMB: Int = 25,
        pollIntervalMs: Int = 350,
        imagesDir: String = MultiClipPaths.default.defaultImagesDir.path,
        ignoreRemoteClipboard: Bool = false,
        maskSensitiveData: Bool = true,
        excludedPlainTextApps: [String] = [],
        ignoredApps: [String] = MultiClipConfig.defaultIgnoredApps
    ) {
        self.plainTextDefault = plainTextDefault
        self.maxItems = maxItems
        self.expiryHours = expiryHours
        self.sensitiveExpiryMinutes = sensitiveExpiryMinutes
        self.maxStorageMB = maxStorageMB
        self.maxItemSizeMB = maxItemSizeMB
        self.pollIntervalMs = pollIntervalMs
        self.imagesDir = imagesDir
        self.ignoreRemoteClipboard = ignoreRemoteClipboard
        self.maskSensitiveData = maskSensitiveData
        self.excludedPlainTextApps = excludedPlainTextApps
        self.ignoredApps = ignoredApps
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = MultiClipConfig()
        self.plainTextDefault = try c.decodeIfPresent(Bool.self, forKey: .plainTextDefault) ?? d.plainTextDefault
        self.maxItems = try c.decodeIfPresent(Int.self, forKey: .maxItems) ?? d.maxItems
        self.expiryHours = try c.decodeIfPresent(Int.self, forKey: .expiryHours) ?? d.expiryHours
        self.sensitiveExpiryMinutes = try c.decodeIfPresent(Int.self, forKey: .sensitiveExpiryMinutes) ?? d.sensitiveExpiryMinutes
        self.maxStorageMB = try c.decodeIfPresent(Int.self, forKey: .maxStorageMB) ?? d.maxStorageMB
        self.maxItemSizeMB = try c.decodeIfPresent(Int.self, forKey: .maxItemSizeMB) ?? d.maxItemSizeMB
        self.pollIntervalMs = try c.decodeIfPresent(Int.self, forKey: .pollIntervalMs) ?? d.pollIntervalMs
        self.imagesDir = try c.decodeIfPresent(String.self, forKey: .imagesDir) ?? d.imagesDir
        self.ignoreRemoteClipboard = try c.decodeIfPresent(Bool.self, forKey: .ignoreRemoteClipboard) ?? d.ignoreRemoteClipboard
        self.maskSensitiveData = try c.decodeIfPresent(Bool.self, forKey: .maskSensitiveData) ?? d.maskSensitiveData
        self.excludedPlainTextApps = try c.decodeIfPresent([String].self, forKey: .excludedPlainTextApps) ?? d.excludedPlainTextApps
        self.ignoredApps = try c.decodeIfPresent([String].self, forKey: .ignoredApps) ?? d.ignoredApps
    }

    public var resolvedImagesURL: URL {
        let expanded = (imagesDir as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
    }

    public func validated() -> MultiClipConfig {
        var copy = self
        copy.maxItems = max(1, min(copy.maxItems, 50_000))
        copy.expiryHours = max(0, copy.expiryHours)
        copy.sensitiveExpiryMinutes = max(0, copy.sensitiveExpiryMinutes)
        copy.maxStorageMB = max(0, copy.maxStorageMB)
        copy.maxItemSizeMB = max(1, min(copy.maxItemSizeMB, 500))
        copy.pollIntervalMs = max(100, min(copy.pollIntervalMs, 5_000))
        copy.imagesDir = copy.imagesDir.trimmingCharacters(in: .whitespacesAndNewlines)
        if copy.imagesDir.isEmpty {
            copy.imagesDir = MultiClipPaths.default.defaultImagesDir.path
        }
        return copy
    }

    public static let allKeys: [String] = [
        "plainTextDefault",
        "maxItems",
        "expiryHours",
        "sensitiveExpiryMinutes",
        "maxStorageMB",
        "maxItemSizeMB",
        "pollIntervalMs",
        "imagesDir",
        "ignoreRemoteClipboard",
        "maskSensitiveData",
        "excludedPlainTextApps",
        "ignoredApps"
    ]

    public func stringValue(forKey key: String) -> String? {
        switch key {
        case "plainTextDefault": return String(plainTextDefault)
        case "maxItems": return String(maxItems)
        case "expiryHours": return String(expiryHours)
        case "sensitiveExpiryMinutes": return String(sensitiveExpiryMinutes)
        case "maxStorageMB": return String(maxStorageMB)
        case "maxItemSizeMB": return String(maxItemSizeMB)
        case "pollIntervalMs": return String(pollIntervalMs)
        case "imagesDir": return imagesDir
        case "ignoreRemoteClipboard": return String(ignoreRemoteClipboard)
        case "maskSensitiveData": return String(maskSensitiveData)
        case "excludedPlainTextApps": return excludedPlainTextApps.joined(separator: ",")
        case "ignoredApps": return ignoredApps.joined(separator: ",")
        default: return nil
        }
    }

    public static func parseCommaList(_ value: String) -> [String] {
        value.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    public mutating func setValue(_ raw: String, forKey key: String) throws {
        func parseBool(_ value: String) throws -> Bool {
            switch value.lowercased() {
            case "true", "1", "yes", "on": return true
            case "false", "0", "no", "off": return false
            default: throw ConfigError.invalidValue(key: key, value: value, expected: "true|false")
            }
        }
        func parseInt(_ value: String) throws -> Int {
            guard let n = Int(value) else {
                throw ConfigError.invalidValue(key: key, value: value, expected: "integer")
            }
            return n
        }

        switch key {
        case "plainTextDefault": plainTextDefault = try parseBool(raw)
        case "maxItems": maxItems = try parseInt(raw)
        case "expiryHours": expiryHours = try parseInt(raw)
        case "sensitiveExpiryMinutes": sensitiveExpiryMinutes = try parseInt(raw)
        case "maxStorageMB": maxStorageMB = try parseInt(raw)
        case "maxItemSizeMB": maxItemSizeMB = try parseInt(raw)
        case "pollIntervalMs": pollIntervalMs = try parseInt(raw)
        case "imagesDir": imagesDir = raw
        case "ignoreRemoteClipboard": ignoreRemoteClipboard = try parseBool(raw)
        case "maskSensitiveData": maskSensitiveData = try parseBool(raw)
        case "excludedPlainTextApps": excludedPlainTextApps = Self.parseCommaList(raw)
        case "ignoredApps": ignoredApps = Self.parseCommaList(raw)
        default: throw ConfigError.unknownKey(key)
        }
        self = self.validated()
    }
}

public enum ConfigError: LocalizedError {
    case unknownKey(String)
    case invalidValue(key: String, value: String, expected: String)

    public var errorDescription: String? {
        switch self {
        case .unknownKey(let key):
            return "Unknown config key '\(key)'. Valid keys: \(MultiClipConfig.allKeys.joined(separator: ", "))"
        case .invalidValue(let key, let value, let expected):
            return "Invalid value '\(value)' for '\(key)' (expected \(expected))"
        }
    }
}

public enum ConfigStore {
    public static func load(paths: MultiClipPaths = .default) -> MultiClipConfig {
        guard let data = try? Data(contentsOf: paths.configURL),
              let decoded = try? JSONDecoder().decode(MultiClipConfig.self, from: data) else {
            return MultiClipConfig(imagesDir: paths.defaultImagesDir.path)
        }
        return decoded.validated()
    }

    public static func save(_ config: MultiClipConfig, paths: MultiClipPaths = .default) throws {
        let fm = FileManager.default
        try fm.createDirectory(
            at: paths.appSupportDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config.validated())
        try data.write(to: paths.configURL, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: paths.configURL.path)
    }

    public static func modificationDate(paths: MultiClipPaths = .default) -> Date? {
        try? FileManager.default.attributesOfItem(atPath: paths.configURL.path)[.modificationDate] as? Date
    }
}
