import CryptoKit
import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum StoreError: LocalizedError {
    case openFailed(String)
    case sqlFailed(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let msg): return "SQLite open failed: \(msg)"
        case .sqlFailed(let msg): return "SQLite error: \(msg)"
        }
    }
}

public final class ClipStore: @unchecked Sendable {
    private let db: OpaquePointer
    private let lock = NSLock()
    public let paths: MultiClipPaths

    public init(paths: MultiClipPaths = .default) throws {
        self.paths = paths
        let fm = FileManager.default
        try fm.createDirectory(
            at: paths.appSupportDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        Self.excludeFromBackup(paths.appSupportDir)

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(paths.databaseURL.path, &handle, flags, nil) != SQLITE_OK {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            if let handle { sqlite3_close(handle) }
            throw StoreError.openFailed(msg)
        }
        guard let handle else {
            throw StoreError.openFailed("null handle")
        }
        self.db = handle
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: paths.databaseURL.path)
        Self.excludeFromBackup(paths.databaseURL)

        try execute("PRAGMA busy_timeout=5000;")
        try execute("PRAGMA secure_delete=ON;")
        try execute("PRAGMA journal_mode=WAL;")
        try execute("PRAGMA synchronous=NORMAL;")
        Self.hardenSQLiteSidecars(databaseURL: paths.databaseURL)
        try migrate()
    }

    public static func excludeFromBackup(_ url: URL) {
        var mutableURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutableURL.setResourceValues(values)
    }

    public static func prepareSecureImagesDirectory(at imagesDir: URL) throws {
        let fm = FileManager.default
        let existed = fm.fileExists(atPath: imagesDir.path)
        try fm.createDirectory(
            at: imagesDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        if !existed {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: imagesDir.path)
        }
        excludeFromBackup(imagesDir)
    }

    private static func hardenSQLiteSidecars(databaseURL: URL) {
        let fm = FileManager.default
        for suffix in ["-wal", "-shm"] {
            let sidecar = URL(fileURLWithPath: databaseURL.path + suffix)
            if fm.fileExists(atPath: sidecar.path) {
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: sidecar.path)
                excludeFromBackup(sidecar)
            }
        }
    }

    deinit {
        sqlite3_close(db)
    }

    private func migrate() throws {
        try execute("""
        CREATE TABLE IF NOT EXISTS clips (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            kind TEXT NOT NULL,
            content_hash TEXT NOT NULL UNIQUE,
            plain_text TEXT,
            rtf_data BLOB,
            html_data BLOB,
            image_path TEXT,
            image_width INTEGER,
            image_height INTEGER,
            file_paths_json TEXT NOT NULL DEFAULT '[]',
            source_app TEXT,
            source_url TEXT,
            byte_size INTEGER NOT NULL DEFAULT 0,
            pinned INTEGER NOT NULL DEFAULT 0,
            masked INTEGER NOT NULL DEFAULT 0,
            masked_text TEXT,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_clips_updated_at ON clips(updated_at DESC);
        CREATE INDEX IF NOT EXISTS idx_clips_kind ON clips(kind);
        """)
        try ensureColumnExists(table: "clips", column: "masked", definition: "INTEGER NOT NULL DEFAULT 0")
        try ensureColumnExists(table: "clips", column: "masked_text", definition: "TEXT")
    }

    private func ensureColumnExists(table: String, column: String, definition: String) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(\(table));", -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw StoreError.sqlFailed(currentError())
        }
        var found = false
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let name = readOptionalText(stmt, index: 1), name == column {
                found = true
                break
            }
        }
        sqlite3_finalize(stmt)
        if !found {
            try execute("ALTER TABLE \(table) ADD COLUMN \(column) \(definition);")
        }
    }

    private func execute(_ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? currentError()
            sqlite3_free(errMsg)
            throw StoreError.sqlFailed(msg)
        }
    }

    private func currentError() -> String {
        String(cString: sqlite3_errmsg(db))
    }

    @discardableResult
    public func save(draft rawDraft: ClipDraft, config: MultiClipConfig, now: Date = Date()) throws -> ClipItem? {
        let maxBytes = config.maxItemSizeMB * 1024 * 1024
        guard rawDraft.estimatedByteSize <= maxBytes else {
            return nil
        }

        // Detect PII/secrets so the viewer and CLI list hide them by default while copy/paste & reveal still work.
        var draft = rawDraft
        var wasMasked = false
        var maskedDisplayText: String?
        if config.maskSensitiveData {
            var effectiveSourceURL = rawDraft.sourceURL
            var sourceURLMasked = false
            if let url = rawDraft.sourceURL {
                let urlMask = SensitiveDataMasker.mask(url)
                if urlMask.didMask {
                    effectiveSourceURL = urlMask.text
                    sourceURLMasked = true
                }
            }

            if rawDraft.kind == .text || rawDraft.kind == .richText {
                let plainResult = rawDraft.plainText.map { SensitiveDataMasker.mask($0) }
                let plainMasked = plainResult?.didMask ?? false
                let htmlHasSensitive = Self.dataContainsSensitive(rawDraft.htmlData)
                let rtfHasSensitive = Self.dataContainsSensitive(rawDraft.rtfData)

                if plainMasked || sourceURLMasked || htmlHasSensitive || rtfHasSensitive {
                    wasMasked = true
                    if plainMasked {
                        maskedDisplayText = plainResult?.text
                    } else {
                        maskedDisplayText = "•••••••• (sensitive content)"
                    }
                    if sourceURLMasked {
                        draft = ClipDraft(
                            kind: rawDraft.kind,
                            plainText: rawDraft.plainText,
                            rtfData: rawDraft.rtfData,
                            htmlData: rawDraft.htmlData,
                            sourceApp: rawDraft.sourceApp,
                            sourceURL: effectiveSourceURL
                        )
                    }
                }
            } else if sourceURLMasked {
                wasMasked = true
                draft = ClipDraft(
                    kind: rawDraft.kind,
                    plainText: rawDraft.plainText,
                    rtfData: rawDraft.rtfData,
                    htmlData: rawDraft.htmlData,
                    pngData: rawDraft.pngData,
                    imageWidth: rawDraft.imageWidth,
                    imageHeight: rawDraft.imageHeight,
                    filePaths: rawDraft.filePaths,
                    sourceApp: rawDraft.sourceApp,
                    sourceURL: effectiveSourceURL
                )
            }
        }

        let hash = computeHash(for: draft)

        lock.lock()
        defer { lock.unlock() }

        let nowTs = now.timeIntervalSince1970

        try execute("BEGIN IMMEDIATE;")
        var newlyWrittenImagePath: String?
        do {
            let savedItem: ClipItem?
            if let existing = try fetchByHashLocked(hash) {
                var resolvedImagePath = existing.imagePath
                if draft.kind == .image, let pngData = draft.pngData {
                    let needsMaterialize = resolvedImagePath.map { !FileManager.default.fileExists(atPath: $0) } ?? true
                    if needsMaterialize {
                        let written = try materializeImage(
                            pngData: pngData,
                            hash: hash,
                            sourceApp: draft.sourceApp,
                            imagesDir: config.resolvedImagesURL,
                            now: now
                        )
                        newlyWrittenImagePath = written
                        resolvedImagePath = written
                    }
                }

                let sql = """
                UPDATE clips
                SET updated_at = ?,
                    image_path = COALESCE(?, image_path),
                    source_app = COALESCE(?, source_app),
                    source_url = COALESCE(?, source_url),
                    masked = CASE WHEN ? = 1 THEN 1 ELSE masked END,
                    masked_text = COALESCE(?, masked_text)
                WHERE id = ?;
                """
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                    throw StoreError.sqlFailed(currentError())
                }
                defer { sqlite3_finalize(stmt) }
                sqlite3_bind_double(stmt, 1, nowTs)
                bindOptionalText(stmt, index: 2, value: resolvedImagePath)
                bindOptionalText(stmt, index: 3, value: draft.sourceApp)
                bindOptionalText(stmt, index: 4, value: draft.sourceURL)
                sqlite3_bind_int(stmt, 5, wasMasked ? 1 : 0)
                bindOptionalText(stmt, index: 6, value: maskedDisplayText)
                sqlite3_bind_int64(stmt, 7, existing.id)
                if sqlite3_step(stmt) != SQLITE_DONE {
                    throw StoreError.sqlFailed(currentError())
                }

                try pruneLocked(config: config, now: now)
                savedItem = try fetchByIdLocked(existing.id)
            } else {
                var imagePath: String?
                if draft.kind == .image, let pngData = draft.pngData {
                    let written = try materializeImage(
                        pngData: pngData,
                        hash: hash,
                        sourceApp: draft.sourceApp,
                        imagesDir: config.resolvedImagesURL,
                        now: now
                    )
                    newlyWrittenImagePath = written
                    imagePath = written
                }

                let filePathsJSON = (try? String(data: JSONEncoder().encode(draft.filePaths), encoding: .utf8)) ?? "[]"
                let sql = """
                INSERT INTO clips (
                    kind, content_hash, plain_text, rtf_data, html_data,
                    image_path, image_width, image_height, file_paths_json,
                    source_app, source_url, byte_size, pinned, masked, masked_text, created_at, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?, ?, ?);
                """
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                    throw StoreError.sqlFailed(currentError())
                }
                defer { sqlite3_finalize(stmt) }

                bindText(stmt, index: 1, value: draft.kind.rawValue)
                bindText(stmt, index: 2, value: hash)
                bindOptionalText(stmt, index: 3, value: draft.plainText)
                bindOptionalBlob(stmt, index: 4, value: draft.rtfData)
                bindOptionalBlob(stmt, index: 5, value: draft.htmlData)
                bindOptionalText(stmt, index: 6, value: imagePath)
                bindOptionalInt(stmt, index: 7, value: draft.imageWidth)
                bindOptionalInt(stmt, index: 8, value: draft.imageHeight)
                bindText(stmt, index: 9, value: filePathsJSON)
                bindOptionalText(stmt, index: 10, value: draft.sourceApp)
                bindOptionalText(stmt, index: 11, value: draft.sourceURL)
                sqlite3_bind_int64(stmt, 12, Int64(draft.estimatedByteSize))
                sqlite3_bind_int(stmt, 13, wasMasked ? 1 : 0)
                bindOptionalText(stmt, index: 14, value: maskedDisplayText)
                sqlite3_bind_double(stmt, 15, nowTs)
                sqlite3_bind_double(stmt, 16, nowTs)

                if sqlite3_step(stmt) != SQLITE_DONE {
                    throw StoreError.sqlFailed(currentError())
                }
                let insertedId = sqlite3_last_insert_rowid(db)

                try pruneLocked(config: config, now: now)
                savedItem = try fetchByIdLocked(insertedId)
            }

            try execute("COMMIT;")
            return savedItem
        } catch {
            try? execute("ROLLBACK;")
            if let path = newlyWrittenImagePath {
                try? FileManager.default.removeItem(atPath: path)
            }
            throw error
        }
    }

    public func list(
        limit: Int = 100,
        offset: Int = 0,
        kind: ClipKind? = nil,
        kinds: [ClipKind]? = nil,
        pinnedOnly: Bool = false,
        search: String? = nil,
        includeBlobs: Bool = true
    ) throws -> [ClipItem] {
        if let kinds, kinds.isEmpty {
            return []
        }

        lock.lock()
        defer { lock.unlock() }

        var clauses: [String] = []
        var textBinds: [String] = []

        if let kind {
            clauses.append("kind = ?")
            textBinds.append(kind.rawValue)
        }
        if let kinds {
            let placeholders = Array(repeating: "?", count: kinds.count).joined(separator: ", ")
            clauses.append("kind IN (\(placeholders))")
            textBinds.append(contentsOf: kinds.map(\.rawValue))
        }
        if pinnedOnly {
            clauses.append("pinned = 1")
        }
        if let search = search?.trimmingCharacters(in: .whitespacesAndNewlines), !search.isEmpty {
            let escaped = search
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%")
                .replacingOccurrences(of: "_", with: "\\_")
            // Search only visible (masked) text on masked items so queries cannot probe hidden digits/keys.
            clauses.append("(CASE WHEN masked = 1 THEN COALESCE(masked_text, '') ELSE COALESCE(plain_text, '') END LIKE ? ESCAPE '\\' OR file_paths_json LIKE ? ESCAPE '\\' OR image_path LIKE ? ESCAPE '\\' OR source_app LIKE ? ESCAPE '\\' OR source_url LIKE ? ESCAPE '\\')")
            let pattern = "%\(escaped)%"
            for _ in 0..<5 { textBinds.append(pattern) }
        }

        let whereClause = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        let blobCols = includeBlobs ? "rtf_data, html_data" : "NULL, NULL"
        let sql = """
        SELECT id, kind, content_hash, plain_text, \(blobCols),
               image_path, image_width, image_height, file_paths_json,
               source_app, source_url, byte_size, pinned, masked, masked_text, created_at, updated_at,
               (kind = 'rich_text' AND (rtf_data IS NOT NULL OR html_data IS NOT NULL)) AS has_formatting
        FROM clips
        \(whereClause)
        ORDER BY updated_at DESC
        LIMIT ? OFFSET ?;
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw StoreError.sqlFailed(currentError())
        }
        defer { sqlite3_finalize(stmt) }

        var idx: Int32 = 1
        for value in textBinds {
            bindText(stmt, index: idx, value: value)
            idx += 1
        }
        sqlite3_bind_int64(stmt, idx, Int64(max(0, limit)))
        sqlite3_bind_int64(stmt, idx + 1, Int64(max(0, offset)))

        var results: [ClipItem] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let item = readRow(stmt, hasFormattingColumn: 18) {
                results.append(item)
            }
        }
        return results
    }

    public func item(atIndex index: Int) throws -> ClipItem? {
        guard index >= 0 else { return nil }
        return try list(limit: 1, offset: index).first
    }

    public func item(byId id: Int64) throws -> ClipItem? {
        lock.lock()
        defer { lock.unlock() }
        return try fetchByIdLocked(id)
    }

    public func resolve(selector: String) throws -> ClipItem? {
        if selector.hasPrefix("#"), let id = Int64(selector.dropFirst()) {
            return try item(byId: id)
        }
        if let index = Int(selector), index >= 0 {
            return try item(atIndex: index)
        }
        return nil
    }

    public func setPinned(id: Int64, pinned: Bool) throws {
        lock.lock()
        defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "UPDATE clips SET pinned = ? WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw StoreError.sqlFailed(currentError())
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, pinned ? 1 : 0)
        sqlite3_bind_int64(stmt, 2, id)
        if sqlite3_step(stmt) != SQLITE_DONE {
            throw StoreError.sqlFailed(currentError())
        }
    }

    public func delete(id: Int64, imagesDir: URL) throws {
        lock.lock()
        defer { lock.unlock() }
        if let existing = try fetchByIdLocked(id) {
            try deleteRowsLocked(idsAndPaths: [(existing.id, existing.imagePath)], imagesDir: imagesDir)
        }
    }

    public func clear(includePinned: Bool, imagesDir: URL) throws {
        lock.lock()
        defer { lock.unlock() }
        let sql = includePinned
            ? "SELECT id, image_path FROM clips;"
            : "SELECT id, image_path FROM clips WHERE pinned = 0;"
        let rows = try fetchIdAndPathsLocked(sql: sql)
        try deleteRowsLocked(idsAndPaths: rows, imagesDir: imagesDir)
        // Truncate WAL and compact free pages so deleted secrets don't linger on disk.
        try? execute("PRAGMA wal_checkpoint(TRUNCATE);")
        try? execute("VACUUM;")
        Self.hardenSQLiteSidecars(databaseURL: paths.databaseURL)
    }

    @discardableResult
    public func prune(config: MultiClipConfig, now: Date = Date()) throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        return try pruneLocked(config: config, now: now)
    }

    public func stats() throws -> ClipStats {
        lock.lock()
        defer { lock.unlock() }
        let sql = """
        SELECT COUNT(*),
               COALESCE(SUM(CASE WHEN pinned = 1 THEN 1 ELSE 0 END), 0),
               COALESCE(SUM(CASE WHEN kind = 'image' THEN 1 ELSE 0 END), 0),
               COALESCE(SUM(byte_size), 0)
        FROM clips;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw StoreError.sqlFailed(currentError())
        }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else {
            return ClipStats(totalItems: 0, pinnedItems: 0, imageItems: 0, totalBytes: 0)
        }
        return ClipStats(
            totalItems: Int(sqlite3_column_int64(stmt, 0)),
            pinnedItems: Int(sqlite3_column_int64(stmt, 1)),
            imageItems: Int(sqlite3_column_int64(stmt, 2)),
            totalBytes: sqlite3_column_int64(stmt, 3)
        )
    }

    // MARK: - Private helpers

    @discardableResult
    private func pruneLocked(config: MultiClipConfig, now: Date) throws -> Int {
        let imagesDir = config.resolvedImagesURL
        var deletedCount = 0

        // 0. Short TTL for unpinned masked/sensitive items (e.g. 15 minutes)
        if config.sensitiveExpiryMinutes > 0 {
            let cutoff = now.timeIntervalSince1970 - Double(config.sensitiveExpiryMinutes) * 60.0
            let expiredSensitive = try fetchIdAndPathsLocked(
                sql: "SELECT id, image_path FROM clips WHERE pinned = 0 AND masked = 1 AND updated_at < ?;",
                doubleArg: cutoff
            )
            deletedCount += expiredSensitive.count
            try deleteRowsLocked(idsAndPaths: expiredSensitive, imagesDir: imagesDir)
        }

        // 1. TTL expiration (unpinned only)
        if config.expiryHours > 0 {
            let cutoff = now.timeIntervalSince1970 - Double(config.expiryHours) * 3600.0
            let expired = try fetchIdAndPathsLocked(
                sql: "SELECT id, image_path FROM clips WHERE pinned = 0 AND updated_at < ?;",
                doubleArg: cutoff
            )
            deletedCount += expired.count
            try deleteRowsLocked(idsAndPaths: expired, imagesDir: imagesDir)
        }

        // 2. Max unpinned item count
        if config.maxItems > 0 {
            let overflow = try fetchIdAndPathsLocked(
                sql: """
                SELECT id, image_path FROM clips
                WHERE pinned = 0
                ORDER BY updated_at DESC
                LIMIT -1 OFFSET ?;
                """,
                intArg: Int64(config.maxItems)
            )
            deletedCount += overflow.count
            try deleteRowsLocked(idsAndPaths: overflow, imagesDir: imagesDir)
        }

        // 3. Max disk budget for unpinned items
        if config.maxStorageMB > 0 {
            let maxBytes = Int64(config.maxStorageMB) * 1024 * 1024
            let sql = "SELECT id, image_path, byte_size FROM clips WHERE pinned = 0 ORDER BY updated_at DESC;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw StoreError.sqlFailed(currentError())
            }
            var running: Int64 = 0
            var keptCount = 0
            var toDelete: [(Int64, String?)] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let id = sqlite3_column_int64(stmt, 0)
                let path = readOptionalText(stmt, index: 1)
                let size = sqlite3_column_int64(stmt, 2)
                running += size
                // Keep at least the newest item even if it alone exceeds maxStorageMB.
                if running > maxBytes && keptCount > 0 {
                    toDelete.append((id, path))
                } else {
                    keptCount += 1
                }
            }
            sqlite3_finalize(stmt)
            deletedCount += toDelete.count
            try deleteRowsLocked(idsAndPaths: toDelete, imagesDir: imagesDir)
        }

        return deletedCount
    }

    private static let maxBlobScanBytes = 512 * 1024

    private static func dataContainsSensitive(_ data: Data?) -> Bool {
        guard let data, !data.isEmpty else { return false }
        let slice = data.count > maxBlobScanBytes ? data.prefix(maxBlobScanBytes) : data
        let decoded = String(decoding: slice, as: UTF8.self)
        return SensitiveDataMasker.containsSensitiveData(decoded)
    }

    private func deleteRowsLocked(idsAndPaths: [(Int64, String?)], imagesDir: URL) throws {
        guard !idsAndPaths.isEmpty else { return }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "DELETE FROM clips WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw StoreError.sqlFailed(currentError())
        }
        defer { sqlite3_finalize(stmt) }

        let resolvedDir = imagesDir.resolvingSymlinksInPath().standardizedFileURL.path
        let managedPrefix = resolvedDir.hasSuffix("/") ? resolvedDir : resolvedDir + "/"
        let fm = FileManager.default

        for (id, imagePath) in idsAndPaths {
            sqlite3_reset(stmt)
            sqlite3_bind_int64(stmt, 1, id)
            if sqlite3_step(stmt) != SQLITE_DONE {
                throw StoreError.sqlFailed(currentError())
            }
            // Only remove regular files whose resolved location stays strictly inside imagesDir.
            if let imagePath {
                var rawStat = stat()
                guard lstat(imagePath, &rawStat) == 0,
                      (rawStat.st_mode & S_IFMT) != S_IFLNK else {
                    continue
                }
                let resolvedPath = URL(fileURLWithPath: imagePath).resolvingSymlinksInPath().standardizedFileURL.path
                guard resolvedPath.hasPrefix(managedPrefix) else {
                    continue
                }
                var resolvedStat = stat()
                guard lstat(resolvedPath, &resolvedStat) == 0,
                      (resolvedStat.st_mode & S_IFMT) == S_IFREG else {
                    continue
                }
                try? fm.removeItem(atPath: resolvedPath)
            }
        }
    }

    private func fetchIdAndPathsLocked(sql: String, doubleArg: Double? = nil, intArg: Int64? = nil) throws -> [(Int64, String?)] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw StoreError.sqlFailed(currentError())
        }
        defer { sqlite3_finalize(stmt) }
        if let doubleArg { sqlite3_bind_double(stmt, 1, doubleArg) }
        if let intArg { sqlite3_bind_int64(stmt, 1, intArg) }

        var rows: [(Int64, String?)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append((sqlite3_column_int64(stmt, 0), readOptionalText(stmt, index: 1)))
        }
        return rows
    }

    private func fetchByIdLocked(_ id: Int64) throws -> ClipItem? {
        let sql = """
        SELECT id, kind, content_hash, plain_text, rtf_data, html_data,
               image_path, image_width, image_height, file_paths_json,
               source_app, source_url, byte_size, pinned, masked, masked_text, created_at, updated_at
        FROM clips WHERE id = ? LIMIT 1;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw StoreError.sqlFailed(currentError())
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, id)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return readRow(stmt)
    }

    private func fetchByHashLocked(_ hash: String) throws -> ClipItem? {
        let sql = """
        SELECT id, kind, content_hash, plain_text, rtf_data, html_data,
               image_path, image_width, image_height, file_paths_json,
               source_app, source_url, byte_size, pinned, masked, masked_text, created_at, updated_at
        FROM clips WHERE content_hash = ? LIMIT 1;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw StoreError.sqlFailed(currentError())
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: hash)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return readRow(stmt)
    }

    private func materializeImage(
        pngData: Data,
        hash: String,
        sourceApp: String?,
        imagesDir: URL,
        now: Date
    ) throws -> String {
        try Self.prepareSecureImagesDirectory(at: imagesDir)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let stamp = formatter.string(from: now)
        let shortHash = String(hash.prefix(6))

        let appTag: String
        if let last = sourceApp?.split(separator: ".").last {
            let cleaned = String(last).filter { $0.isLetter || $0.isNumber || $0 == "-" }
            appTag = cleaned.isEmpty ? "" : "_\(cleaned.prefix(16))"
        } else {
            appTag = ""
        }

        let filename = "\(stamp)\(appTag)_\(shortHash).png"
        let fileURL = imagesDir.appendingPathComponent(filename, isDirectory: false)
        try pngData.write(to: fileURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        Self.excludeFromBackup(fileURL)
        return fileURL.path
    }

    private func computeHash(for draft: ClipDraft) -> String {
        var hasher = SHA256()
        hasher.update(data: Data(draft.kind.rawValue.utf8))
        hasher.update(data: Data([0]))
        switch draft.kind {
        case .image:
            if let png = draft.pngData { hasher.update(data: png) }
        case .file:
            for path in draft.filePaths {
                hasher.update(data: Data(path.utf8))
                hasher.update(data: Data([0]))
            }
        case .text, .richText:
            if let text = draft.plainText { hasher.update(data: Data(text.utf8)) }
            hasher.update(data: Data([0]))
            if let rtf = draft.rtfData { hasher.update(data: rtf) }
            hasher.update(data: Data([0]))
            if let html = draft.htmlData { hasher.update(data: html) }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func readRow(_ stmt: OpaquePointer, hasFormattingColumn: Int32? = nil) -> ClipItem? {
        guard let kindStr = readOptionalText(stmt, index: 1),
              let kind = ClipKind(rawValue: kindStr),
              let hash = readOptionalText(stmt, index: 2) else {
            return nil
        }
        let filePathsJSON = readOptionalText(stmt, index: 9) ?? "[]"
        let filePaths = (try? JSONDecoder().decode([String].self, from: Data(filePathsJSON.utf8))) ?? []
        let hasFormatting = hasFormattingColumn.map { sqlite3_column_int(stmt, $0) != 0 }

        return ClipItem(
            id: sqlite3_column_int64(stmt, 0),
            kind: kind,
            contentHash: hash,
            plainText: readOptionalText(stmt, index: 3),
            maskedText: readOptionalText(stmt, index: 15),
            rtfData: readOptionalBlob(stmt, index: 4),
            htmlData: readOptionalBlob(stmt, index: 5),
            imagePath: readOptionalText(stmt, index: 6),
            imageWidth: readOptionalInt(stmt, index: 7),
            imageHeight: readOptionalInt(stmt, index: 8),
            filePaths: filePaths,
            sourceApp: readOptionalText(stmt, index: 10),
            sourceURL: readOptionalText(stmt, index: 11),
            byteSize: Int(sqlite3_column_int64(stmt, 12)),
            pinned: sqlite3_column_int(stmt, 13) != 0,
            masked: sqlite3_column_int(stmt, 14) != 0,
            hasFormatting: hasFormatting,
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 16)),
            updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 17))
        )
    }

    private func bindText(_ stmt: OpaquePointer, index: Int32, value: String) {
        sqlite3_bind_text(stmt, index, value, -1, SQLITE_TRANSIENT)
    }

    private func bindOptionalText(_ stmt: OpaquePointer, index: Int32, value: String?) {
        if let value {
            sqlite3_bind_text(stmt, index, value, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func bindOptionalBlob(_ stmt: OpaquePointer, index: Int32, value: Data?) {
        if let value {
            _ = value.withUnsafeBytes { buf in
                sqlite3_bind_blob(stmt, index, buf.baseAddress, Int32(value.count), SQLITE_TRANSIENT)
            }
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func bindOptionalInt(_ stmt: OpaquePointer, index: Int32, value: Int?) {
        if let value {
            sqlite3_bind_int64(stmt, index, Int64(value))
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func readOptionalText(_ stmt: OpaquePointer, index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let ptr = sqlite3_column_text(stmt, index) else {
            return nil
        }
        return String(cString: ptr)
    }

    private func readOptionalBlob(_ stmt: OpaquePointer, index: Int32) -> Data? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let ptr = sqlite3_column_blob(stmt, index) else {
            return nil
        }
        let count = Int(sqlite3_column_bytes(stmt, index))
        return Data(bytes: ptr, count: count)
    }

    private func readOptionalInt(_ stmt: OpaquePointer, index: Int32) -> Int? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return Int(sqlite3_column_int64(stmt, index))
    }
}
