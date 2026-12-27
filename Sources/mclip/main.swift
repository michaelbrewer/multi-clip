import AppKit
import Foundation
import MultiClipCore

enum CLIError: LocalizedError {
    case usage(String)
    case notFound(String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .usage(let msg): return msg
        case .notFound(let msg): return msg
        case .failed(let msg): return msg
        }
    }
}

struct JSONClipOutput: Codable {
    let index: Int
    let id: Int64
    let kind: String
    let preview: String
    let plainText: String?
    let hasFormatting: Bool
    let imagePath: String?
    let imageWidth: Int?
    let imageHeight: Int?
    let filePaths: [String]
    let sourceApp: String?
    let sourceURL: String?
    let byteSize: Int
    let pinned: Bool
    let masked: Bool
    let updatedAt: String
}

func printUsage() {
    let text = """
    mclip - CLI for multi-clip clipboard manager

    USAGE:
      mclip copy [--image | --file] [text-or-path...]   Copy stdin, text, image, or file ref
      mclip paste [index|#id] [--rich|--html|--rtf|--path|--raw]
                                                        Output latest or indexed clip
      mclip path [index|#id]                            Print browsable file path (image/file)
      mclip use <index|#id> [--rich|--file|--path]      Put history item back on live clipboard
      mclip list [-n N] [--type text|rich_text|image|file] [--pinned] [--reveal] [--json]
      mclip search <query> [-n N] [--reveal] [--json]   Search clipboard history
      mclip pin <index|#id>                             Pin item (exempt from expiry/pruning)
      mclip unpin <index|#id>                           Unpin item
      mclip delete <index|#id>                          Delete an item
      mclip clear [--all]                               Clear unpinned items (--all includes pinned)
      mclip config [get <key> | set <key> <value>]      Inspect or modify settings
      mclip stats                                       Show history & storage usage
      mclip open-images                                 Open browsable images folder in Finder
      mclip capture                                     Capture current live clipboard once

    INDEXING:
      0 = most recent item, 1 = previous, ... or use #ID (e.g. #42) from `mclip list`.
    """
    print(text)
}

func run() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    guard let cmd = args.first else {
        printUsage()
        return
    }
    if cmd == "-h" || cmd == "--help" || cmd == "help" {
        printUsage()
        return
    }

    let paths = MultiClipPaths.default
    var config = ConfigStore.load(paths: paths)
    let store = try ClipStore(paths: paths)
    let rest = Array(args.dropFirst())

    switch cmd {
    case "copy":
        try handleCopy(args: rest, store: store, config: config)
    case "paste":
        try handlePaste(args: rest, store: store, config: config)
    case "path":
        try handlePath(args: rest, store: store, config: config)
    case "use":
        try handleUse(args: rest, store: store, config: config)
    case "list", "ls":
        try handleList(args: rest, store: store)
    case "search", "find":
        try handleSearch(args: rest, store: store)
    case "pin":
        try handlePin(args: rest, pinned: true, store: store)
    case "unpin":
        try handlePin(args: rest, pinned: false, store: store)
    case "delete", "rm":
        try handleDelete(args: rest, store: store, config: config)
    case "clear":
        try handleClear(args: rest, store: store, config: config)
    case "config":
        try handleConfig(args: rest, config: &config, store: store, paths: paths)
    case "stats":
        try handleStats(store: store, config: config, paths: paths)
    case "open-images":
        let dir = config.resolvedImagesURL
        try ClipStore.prepareSecureImagesDirectory(at: dir)
        NSWorkspace.shared.open(dir)
        print(dir.path)
    case "capture":
        if let saved = try PasteboardService.captureCurrent(from: .general, store: store, config: config) {
            print("Captured #\(saved.id) [\(saved.kind.rawValue)]: \(saved.previewLine)")
        } else {
            print("Nothing captured (empty, ignored, or over maxItemSizeMB).")
        }
    default:
        throw CLIError.usage("Unknown command '\(cmd)'. Run `mclip help` for usage.")
    }
}

private func handleCopy(args: [String], store: ClipStore, config: MultiClipConfig) throws {
    var mode: String = "auto" // auto, image, file, text
    var positional: [String] = []

    var i = 0
    while i < args.count {
        switch args[i] {
        case "--image", "-i":
            mode = "image"
        case "--file", "-f":
            mode = "file"
        case "--text", "-t":
            mode = "text"
        case "--":
            positional.append(contentsOf: args[(i + 1)...])
            i = args.count
            continue
        default:
            positional.append(args[i])
        }
        i += 1
    }

    if mode == "file" {
        guard !positional.isEmpty else {
            throw CLIError.usage("Usage: mclip copy --file <path> [path2...]")
        }
        let resolvedPaths = try positional.map { raw -> String in
            let expanded = (raw as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expanded).standardizedFileURL
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw CLIError.notFound("File not found: \(url.path)")
            }
            return url.path
        }
        let draft = ClipDraft(
            kind: .file,
            plainText: resolvedPaths.joined(separator: "\n"),
            filePaths: resolvedPaths,
            sourceApp: "mclip"
        )
        _ = try store.save(draft: draft, config: config)
        PasteboardService.writeFileURLs(resolvedPaths, to: .general, markInternal: true)
        return
    }

    let imageExts: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "tif", "gif", "bmp", "webp"]
    if mode == "image" || (mode == "auto" && positional.count == 1 && isatty(STDIN_FILENO) != 0) {
        if let first = positional.first {
            let expanded = (first as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expanded).standardizedFileURL
            let ext = url.pathExtension.lowercased()
            let looksLikeImageFile = FileManager.default.fileExists(atPath: url.path) && imageExts.contains(ext)
            if mode == "image" || looksLikeImageFile {
                guard let draft = PasteboardService.loadImageDraft(fromFileURL: url, sourceApp: "mclip"),
                      let png = draft.pngData else {
                    throw CLIError.failed("Could not read image from \(url.path)")
                }
                guard let saved = try store.save(draft: draft, config: config) else {
                    throw CLIError.failed("Image exceeds maxItemSizeMB (\(config.maxItemSizeMB) MB)")
                }
                PasteboardService.writePNGData(png, to: .general, markInternal: true)
                if let savedPath = saved.imagePath {
                    fputs("Saved image: \(savedPath)\n", stderr)
                }
                return
            }
        } else if mode == "image" {
            guard isatty(STDIN_FILENO) == 0 else {
                throw CLIError.usage("Usage: mclip copy --image <file>   OR   cat image.png | mclip copy --image")
            }
            // Read image bytes from stdin
            let stdinData = FileHandle.standardInput.readDataToEndOfFile()
            guard !stdinData.isEmpty,
                  let norm = PasteboardService.normalizeToPNG(data: stdinData, isAlreadyPNG: false) else {
                throw CLIError.failed("Could not decode image from stdin")
            }
            let draft = ClipDraft(
                kind: .image,
                pngData: norm.pngData,
                imageWidth: norm.width,
                imageHeight: norm.height,
                sourceApp: "mclip"
            )
            guard let saved = try store.save(draft: draft, config: config) else {
                throw CLIError.failed("Image exceeds maxItemSizeMB (\(config.maxItemSizeMB) MB)")
            }
            PasteboardService.writePNGData(norm.pngData, to: .general, markInternal: true)
            if let savedPath = saved.imagePath {
                fputs("Saved image: \(savedPath)\n", stderr)
            }
            return
        }
    }

    // Text copy: positional args or stdin
    let text: String
    if !positional.isEmpty {
        text = positional.joined(separator: " ")
    } else if isatty(STDIN_FILENO) == 0 {
        let data = FileHandle.standardInput.readDataToEndOfFile()
        guard let decoded = String(data: data, encoding: .utf8) else {
            throw CLIError.failed("stdin is not valid UTF-8 text (use --image for binary images)")
        }
        text = decoded
    } else {
        throw CLIError.usage("Usage: echo 'text' | mclip copy   OR   mclip copy 'text'   OR   mclip copy --image file.png")
    }

    guard !text.isEmpty else { return }
    let draft = ClipDraft(kind: .text, plainText: text, sourceApp: "mclip")
    _ = try store.save(draft: draft, config: config)
    PasteboardService.writePlainText(text, to: .general, markInternal: true)
}

private func resolveItemForRead(selector: String?, store: ClipStore, config: MultiClipConfig) throws -> ClipItem {
    if let selector {
        guard let item = try store.resolve(selector: selector) else {
            throw CLIError.notFound("No clipboard item matching '\(selector)'")
        }
        return item
    }
    // Capture live clipboard if the menu bar app isn't running yet.
    _ = try? PasteboardService.captureCurrent(from: .general, store: store, config: config)
    guard let latest = try store.item(atIndex: 0) else {
        throw CLIError.notFound("Clipboard history is empty.")
    }
    return latest
}

private func handlePaste(args: [String], store: ClipStore, config: MultiClipConfig) throws {
    var selector: String?
    var wantRich = false
    var wantHTML = false
    var wantRTF = false
    var wantPath = false
    var wantRaw = false

    for arg in args {
        switch arg {
        case "--rich": wantRich = true
        case "--html": wantHTML = true
        case "--rtf": wantRTF = true
        case "--path": wantPath = true
        case "--raw": wantRaw = true
        default:
            if arg.hasPrefix("-") {
                throw CLIError.usage("Unknown option '\(arg)'. Usage: mclip paste [index|#id] [--rich|--html|--rtf|--path|--raw]")
            }
            guard selector == nil else {
                throw CLIError.usage("Unexpected argument '\(arg)'. Usage: mclip paste [index|#id] [--rich|--html|--rtf|--path|--raw]")
            }
            selector = arg
        }
    }

    let item = try resolveItemForRead(selector: selector, store: store, config: config)

    if wantPath {
        guard let path = item.browsablePath else {
            throw CLIError.failed("Item #\(item.id) (\(item.kind.rawValue)) has no file path.")
        }
        print(path)
        return
    }

    switch item.kind {
    case .text, .richText:
        if wantHTML, let html = item.htmlData {
            FileHandle.standardOutput.write(html)
            return
        }
        if wantRTF, let rtf = item.rtfData {
            FileHandle.standardOutput.write(rtf)
            return
        }
        if wantRich {
            if let html = item.htmlData {
                FileHandle.standardOutput.write(html)
                return
            }
            if let rtf = item.rtfData {
                FileHandle.standardOutput.write(rtf)
                return
            }
        }
        if let text = item.plainText {
            FileHandle.standardOutput.write(Data(text.utf8))
        }

    case .image:
        guard let path = item.imagePath else {
            throw CLIError.failed("Image item #\(item.id) has no materialized file.")
        }
        if isatty(STDOUT_FILENO) != 0 && !wantRaw {
            fputs("Image item (pipe stdout or pass --raw for PNG bytes). Path:\n", stderr)
            print(path)
            return
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        FileHandle.standardOutput.write(data)

    case .file:
        let out = item.filePaths.joined(separator: "\n")
        FileHandle.standardOutput.write(Data((out + "\n").utf8))
    }
}

private func handlePath(args: [String], store: ClipStore, config: MultiClipConfig) throws {
    let selector = args.first
    if let selector {
        let item = try resolveItemForRead(selector: selector, store: store, config: config)
        guard let path = item.browsablePath else {
            throw CLIError.failed("Item #\(item.id) (\(item.kind.rawValue)) has no file path.")
        }
        print(path)
        return
    }
    _ = try? PasteboardService.captureCurrent(from: .general, store: store, config: config)
    // If latest item is image or file, return it; otherwise return the most recent image!
    if let latest = try store.item(atIndex: 0), let path = latest.browsablePath {
        print(path)
        return
    }
    if let latestImage = try store.list(limit: 1, kind: .image).first, let path = latestImage.imagePath {
        print(path)
        return
    }
    throw CLIError.notFound("No image or file item in clipboard history.")
}

private func handleUse(args: [String], store: ClipStore, config: MultiClipConfig) throws {
    var selector: String?
    var mode: PasteMode = config.plainTextDefault ? .plain : .rich

    for arg in args {
        switch arg {
        case "--rich": mode = .rich
        case "--plain": mode = .plain
        case "--file": mode = .fileReference
        case "--path": mode = .filePath
        default:
            if arg.hasPrefix("-") {
                throw CLIError.usage("Unknown option '\(arg)'. Usage: mclip use <index|#id> [--plain|--rich|--file|--path]")
            }
            guard selector == nil else {
                throw CLIError.usage("Unexpected argument '\(arg)'. Usage: mclip use <index|#id> [--plain|--rich|--file|--path]")
            }
            selector = arg
        }
    }

    guard let selector else {
        throw CLIError.usage("Usage: mclip use <index|#id> [--plain|--rich|--file|--path]")
    }
    guard let item = try store.resolve(selector: selector) else {
        throw CLIError.notFound("No clipboard item matching '\(selector)'")
    }
    guard PasteboardService.write(item: item, mode: mode, to: .general, markInternal: true) else {
        throw CLIError.failed("Could not write item #\(item.id) to clipboard in mode '\(mode.rawValue)'")
    }
    print("Copied #\(item.id) [\(item.kind.rawValue)] (\(mode.rawValue)) to clipboard.")
}

private func handleList(args: [String], store: ClipStore) throws {
    var limit = 20
    var kind: ClipKind?
    var pinnedOnly = false
    var asJSON = false
    var reveal = false

    var i = 0
    while i < args.count {
        switch args[i] {
        case "-n", "--limit":
            i += 1
            guard i < args.count, let n = Int(args[i]) else {
                throw CLIError.usage("Invalid value for -n/--limit")
            }
            limit = max(1, n)
        case "--type", "-t":
            i += 1
            guard i < args.count else { throw CLIError.usage("Missing value for --type") }
            let raw = args[i] == "rich" ? "rich_text" : args[i]
            guard let parsed = ClipKind(rawValue: raw) else {
                throw CLIError.usage("Invalid --type '\(args[i])'. Expected: text, rich_text, image, file")
            }
            kind = parsed
        case "--pinned":
            pinnedOnly = true
        case "--reveal":
            reveal = true
        case "--json":
            asJSON = true
        default:
            throw CLIError.usage("Unknown option '\(args[i])'")
        }
        i += 1
    }

    let items = try store.list(limit: limit, kind: kind, pinnedOnly: pinnedOnly, includeBlobs: false)
    try printItems(items, asJSON: asJSON, reveal: reveal)
}

private func handleSearch(args: [String], store: ClipStore) throws {
    var limit = 20
    var asJSON = false
    var reveal = false
    var queryParts: [String] = []

    var i = 0
    while i < args.count {
        switch args[i] {
        case "-n", "--limit":
            i += 1
            guard i < args.count, let n = Int(args[i]) else {
                throw CLIError.usage("Invalid value for -n/--limit")
            }
            limit = max(1, n)
        case "--reveal":
            reveal = true
        case "--json":
            asJSON = true
        default:
            queryParts.append(args[i])
        }
        i += 1
    }

    let query = queryParts.joined(separator: " ")
    guard !query.isEmpty else {
        throw CLIError.usage("Usage: mclip search <query> [-n N] [--reveal] [--json]")
    }

    let items = try store.list(limit: limit, search: query, includeBlobs: false)
    try printItems(items, asJSON: asJSON, reveal: reveal)
}

private func printItems(_ items: [ClipItem], asJSON: Bool, reveal: Bool) throws {
    let iso = ISO8601DateFormatter()
    if asJSON {
        let payload = items.enumerated().map { idx, item in
            let safePlainText = (item.masked && !reveal) ? (item.maskedText ?? item.previewLine) : item.plainText
            return JSONClipOutput(
                index: idx,
                id: item.id,
                kind: item.kind.rawValue,
                preview: item.previewLine(revealed: reveal),
                plainText: safePlainText,
                hasFormatting: item.isRichFormatted,
                imagePath: item.imagePath,
                imageWidth: item.imageWidth,
                imageHeight: item.imageHeight,
                filePaths: item.filePaths,
                sourceApp: item.sourceApp,
                sourceURL: item.sourceURL,
                byteSize: item.byteSize,
                pinned: item.pinned,
                masked: item.masked,
                updatedAt: iso.string(from: item.updatedAt)
            )
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(payload)
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data("\n".utf8))
        return
    }

    if items.isEmpty {
        print("(no items)")
        return
    }

    let rel = RelativeDateTimeFormatter()
    rel.unitsStyle = .abbreviated
    let now = Date()

    for (idx, item) in items.enumerated() {
        let pinMark = item.pinned ? "*" : " "
        let badge: String
        if item.masked {
            badge = "MASK"
        } else {
            switch item.kind {
            case .text: badge = "TEXT"
            case .richText: badge = "RICH"
            case .image: badge = "IMG "
            case .file: badge = "FILE"
            }
        }
        let when = rel.localizedString(for: item.updatedAt, relativeTo: now)
        let idxPad = String(idx).padding(toLength: 2, withPad: " ", startingAt: 0)
        let idPad = "#\(item.id)".padding(toLength: 5, withPad: " ", startingAt: 0)
        print("[\(idxPad)] \(idPad) \(pinMark) \(badge)  \(item.previewLine(revealed: reveal))  (\(item.formattedByteSize), \(when))")
    }
}

private func handlePin(args: [String], pinned: Bool, store: ClipStore) throws {
    guard let selector = args.first else {
        throw CLIError.usage("Usage: mclip \(pinned ? "pin" : "unpin") <index|#id>")
    }
    guard let item = try store.resolve(selector: selector) else {
        throw CLIError.notFound("No clipboard item matching '\(selector)'")
    }
    try store.setPinned(id: item.id, pinned: pinned)
    print("\(pinned ? "Pinned" : "Unpinned") #\(item.id): \(item.previewLine)")
}

private func handleDelete(args: [String], store: ClipStore, config: MultiClipConfig) throws {
    guard let selector = args.first else {
        throw CLIError.usage("Usage: mclip delete <index|#id>")
    }
    guard let item = try store.resolve(selector: selector) else {
        throw CLIError.notFound("No clipboard item matching '\(selector)'")
    }
    try store.delete(id: item.id, imagesDir: config.resolvedImagesURL)
    print("Deleted #\(item.id)")
}

private func handleClear(args: [String], store: ClipStore, config: MultiClipConfig) throws {
    var includePinned = false
    for arg in args {
        switch arg {
        case "--all":
            includePinned = true
        default:
            throw CLIError.usage("Unknown option '\(arg)'. Usage: mclip clear [--all]")
        }
    }
    try store.clear(includePinned: includePinned, imagesDir: config.resolvedImagesURL)
    print(includePinned ? "Cleared all clipboard history." : "Cleared unpinned clipboard history.")
}

private func handleConfig(args: [String], config: inout MultiClipConfig, store: ClipStore, paths: MultiClipPaths) throws {
    if args.isEmpty {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config)
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data("\n".utf8))
        return
    }

    switch args[0] {
    case "get":
        guard args.count >= 2 else { throw CLIError.usage("Usage: mclip config get <key>") }
        guard let value = config.stringValue(forKey: args[1]) else {
            throw ConfigError.unknownKey(args[1])
        }
        print(value)
    case "set":
        guard args.count >= 3 else { throw CLIError.usage("Usage: mclip config set <key> <value>") }
        let key = args[1]
        let value = args.dropFirst(2).joined(separator: " ")
        try config.setValue(value, forKey: key)
        try ConfigStore.save(config, paths: paths)
        try store.prune(config: config)
        print("\(key) = \(config.stringValue(forKey: key) ?? value)")
    case "path":
        print(paths.configURL.path)
    default:
        throw CLIError.usage("Usage: mclip config [get <key> | set <key> <value> | path]")
    }
}

private func handleStats(store: ClipStore, config: MultiClipConfig, paths: MultiClipPaths) throws {
    let stats = try store.stats()
    let sizeStr = ByteCountFormatter.string(fromByteCount: stats.totalBytes, countStyle: .file)
    let expiryStr = config.expiryHours == 0 ? "never" : "\(config.expiryHours)h"
    let sensitiveStr = config.sensitiveExpiryMinutes == 0 ? "same as normal" : "\(config.sensitiveExpiryMinutes)m"
    print("""
    Items:             \(stats.totalItems) (\(stats.pinnedItems) pinned, \(stats.imageItems) images)
    Storage used:      \(sizeStr) / \(config.maxStorageMB == 0 ? "unlimited" : "\(config.maxStorageMB) MB")
    Max items:         \(config.maxItems)
    Auto-expire:       \(expiryStr)
    Sensitive expiry:  \(sensitiveStr)
    Plain-text default:\(config.plainTextDefault ? " ON" : " OFF")
    Mask PII/secrets:  \(config.maskSensitiveData ? "ON" : "OFF")
    Images folder:     \(config.resolvedImagesURL.path)
    Database:          \(paths.databaseURL.path)
    Config:            \(paths.configURL.path)
    """)
}

do {
    try run()
} catch {
    fputs("error: \(error.localizedDescription)\n", stderr)
    exit(1)
}
