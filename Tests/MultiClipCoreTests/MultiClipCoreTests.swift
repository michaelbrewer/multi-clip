import AppKit
import Foundation
import XCTest
@testable import MultiClipCore

final class MultiClipCoreTests: XCTestCase {
    private var tempRoot: URL!
    private var paths: MultiClipPaths!
    private var config: MultiClipConfig!
    private var store: ClipStore!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("multiclip-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        paths = MultiClipPaths(
            baseDir: tempRoot,
            defaultImagesDir: tempRoot.appendingPathComponent("images", isDirectory: true)
        )
        config = MultiClipConfig(imagesDir: paths.defaultImagesDir.path)
        store = try ClipStore(paths: paths)
    }

    override func tearDownWithError() throws {
        store = nil
        try? FileManager.default.removeItem(at: tempRoot)
    }

    private func makeTestImageTIFF(width: Int = 8, height: Int = 6) -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.systemBlue.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.tiffRepresentation!
    }

    func testSaveDedupeAndRecencyOrdering() throws {
        let t0 = Date(timeIntervalSince1970: 1_000)
        let first = try store.save(draft: ClipDraft(kind: .text, plainText: "alpha"), config: config, now: t0)
        let second = try store.save(draft: ClipDraft(kind: .text, plainText: "beta"), config: config, now: t0.addingTimeInterval(10))
        XCTAssertNotNil(first)
        XCTAssertNotNil(second)

        // Re-copying "alpha" bumps it to index 0 without duplicating
        let bumped = try store.save(draft: ClipDraft(kind: .text, plainText: "alpha"), config: config, now: t0.addingTimeInterval(20))
        XCTAssertEqual(bumped?.id, first?.id)

        let items = try store.list(limit: 10)
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0].plainText, "alpha")
        XCTAssertEqual(items[1].plainText, "beta")
    }

    func testRetentionExpiryMaxItemsAndPinExemption() throws {
        var cfg = config!
        cfg.maxItems = 2
        cfg.expiryHours = 1

        let base = Date(timeIntervalSince1970: 10_000)
        let pinnedItem = try store.save(draft: ClipDraft(kind: .text, plainText: "keep-me"), config: cfg, now: base)!
        try store.setPinned(id: pinnedItem.id, pinned: true)

        _ = try store.save(draft: ClipDraft(kind: .text, plainText: "old-expired"), config: cfg, now: base.addingTimeInterval(5))
        _ = try store.save(draft: ClipDraft(kind: .text, plainText: "fresh-1"), config: cfg, now: base.addingTimeInterval(5_000))
        _ = try store.save(draft: ClipDraft(kind: .text, plainText: "fresh-2"), config: cfg, now: base.addingTimeInterval(5_010))
        _ = try store.save(draft: ClipDraft(kind: .text, plainText: "fresh-3"), config: cfg, now: base.addingTimeInterval(5_020))

        let items = try store.list(limit: 20)
        let texts = Set(items.compactMap(\.plainText))
        // Pinned item survives both expiry and maxItems=2; only newest 2 unpinned survive.
        XCTAssertEqual(texts, ["keep-me", "fresh-2", "fresh-3"])

        // Clear unpinned leaves pinned intact
        try store.clear(includePinned: false, imagesDir: cfg.resolvedImagesURL)
        let afterClear = try store.list(limit: 20)
        XCTAssertEqual(afterClear.map(\.plainText), ["keep-me"])
    }

    func testImageMaterializationAndSafeDeletion() throws {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }

        let tiff = makeTestImageTIFF(width: 12, height: 10)
        pb.clearContents()
        pb.setData(tiff, forType: .tiff)

        let saved = try PasteboardService.captureCurrent(from: pb, store: store, config: config, frontmostApp: "com.apple.Safari")
        XCTAssertNotNil(saved)
        XCTAssertEqual(saved?.kind, .image)
        XCTAssertEqual(saved?.imageWidth, 12)
        XCTAssertEqual(saved?.imageHeight, 10)

        let imgPath = try XCTUnwrap(saved?.imagePath)
        XCTAssertTrue(imgPath.hasSuffix(".png"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: imgPath))
        // Verify PNG magic header
        let diskBytes = try Data(contentsOf: URL(fileURLWithPath: imgPath))
        XCTAssertEqual(Array(diskBytes.prefix(4)), [0x89, 0x50, 0x4E, 0x47])

        // Deleting image item cleans up the managed PNG file
        try store.delete(id: saved!.id, imagesDir: config.resolvedImagesURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: imgPath))
    }

    func testFinderFileURLTakesPrecedenceOverIconAndFilenameAndNeverDeletesUserFile() throws {
        let userFile = tempRoot.appendingPathComponent("real-doc.txt")
        try "hello file".write(to: userFile, atomically: true, encoding: .utf8)

        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }

        // Mimic Finder Cmd+C: puts fileURL + filename string + file icon TIFF simultaneously
        pb.clearContents()
        let pbItem = NSPasteboardItem()
        pbItem.setString(userFile.absoluteString, forType: .fileURL)
        pbItem.setString("real-doc.txt", forType: .string)
        pbItem.setData(makeTestImageTIFF(width: 16, height: 16), forType: .tiff)
        pb.writeObjects([pbItem])

        let saved = try PasteboardService.captureCurrent(from: pb, store: store, config: config)
        XCTAssertEqual(saved?.kind, .file)
        XCTAssertEqual(saved?.filePaths, [userFile.standardizedFileURL.path])

        // Live pasteboard must still have fileURL (not stripped to plain text)
        XCTAssertNotNil(pb.string(forType: .fileURL))

        // Deleting the history entry must NEVER delete the user's real file on disk
        try store.delete(id: saved!.id, imagesDir: config.resolvedImagesURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: userFile.path))
    }

    func testPlainTextDefaultCaptureFirstStripSecondAndRestoreRich() throws {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }

        let html = Data("<b>Hello</b> <i>World</i>".utf8)
        let rtf = Data(#"{\rtf1\ansi {\b Hello} World}"#.utf8)

        pb.clearContents()
        let pbItem = NSPasteboardItem()
        pbItem.setString("Hello World", forType: .string)
        pbItem.setData(html, forType: .html)
        pbItem.setData(rtf, forType: .rtf)
        pb.writeObjects([pbItem])

        var cfg = config!
        cfg.plainTextDefault = true

        let saved = try PasteboardService.captureCurrent(from: pb, store: store, config: cfg, frontmostApp: "com.google.Chrome")
        XCTAssertEqual(saved?.kind, .richText)
        XCTAssertEqual(saved?.plainText, "Hello World")
        XCTAssertEqual(saved?.htmlData, html)
        XCTAssertEqual(saved?.rtfData, rtf)

        // Live pasteboard should now be stripped to plain text only (plus internal marker)
        XCTAssertEqual(pb.string(forType: .string), "Hello World")
        XCTAssertNil(pb.data(forType: .html))
        XCTAssertNil(pb.data(forType: .rtf))

        // Re-reading our own stripped pasteboard must be ignored (no loop)
        let secondCapture = try PasteboardService.captureCurrent(from: pb, store: store, config: cfg, frontmostApp: "com.google.Chrome")
        XCTAssertNil(secondCapture)

        // Restoring with .rich brings HTML + RTF back
        XCTAssertTrue(PasteboardService.write(item: saved!, mode: .rich, to: pb, markInternal: true))
        XCTAssertEqual(pb.data(forType: .html), html)
        XCTAssertEqual(pb.data(forType: .rtf), rtf)

        // With plainTextDefault = false, live formatting stays untouched on copy
        cfg.plainTextDefault = false
        pb.clearContents()
        let pbItem2 = NSPasteboardItem()
        pbItem2.setString("Keep Format", forType: .string)
        pbItem2.setData(html, forType: .html)
        pb.writeObjects([pbItem2])
        _ = try PasteboardService.captureCurrent(from: pb, store: store, config: cfg, frontmostApp: "com.google.Chrome")
        XCTAssertEqual(pb.data(forType: .html), html)
    }

    func testConcealedTransientRemoteAndIgnoredAppsAreSkipped() throws {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }

        // 1. Concealed password
        pb.clearContents()
        let secret = NSPasteboardItem()
        secret.setString("super-secret-password", forType: .string)
        secret.setData(Data(), forType: .concealed)
        pb.writeObjects([secret])
        XCTAssertNil(try PasteboardService.captureCurrent(from: pb, store: store, config: config))

        // 2. Transient snippet
        pb.clearContents()
        let transient = NSPasteboardItem()
        transient.setString("expanded snippet", forType: .string)
        transient.setData(Data(), forType: .transient)
        pb.writeObjects([transient])
        XCTAssertNil(try PasteboardService.captureCurrent(from: pb, store: store, config: config))

        // 3. Ignored app (e.g. 1Password)
        pb.clearContents()
        pb.setString("from-1password", forType: .string)
        XCTAssertNil(try PasteboardService.captureCurrent(from: pb, store: store, config: config, frontmostApp: "com.1password.1password"))

        // 4. Remote clipboard when ignoreRemoteClipboard = true
        var cfg = config!
        cfg.ignoreRemoteClipboard = true
        pb.clearContents()
        let remote = NSPasteboardItem()
        remote.setString("from-iphone", forType: .string)
        remote.setData(Data(), forType: .remoteClipboard)
        pb.writeObjects([remote])
        XCTAssertNil(try PasteboardService.captureCurrent(from: pb, store: store, config: cfg))

        XCTAssertEqual(try store.list(limit: 10).count, 0)
    }

    func testConfigPersistenceAndCLIKeyMutations() throws {
        var cfg = config!
        try cfg.setValue("false", forKey: "plainTextDefault")
        try cfg.setValue("false", forKey: "maskSensitiveData")
        try cfg.setValue("500", forKey: "maxItems")
        try cfg.setValue("24", forKey: "expiryHours")
        try cfg.setValue("com.apple.iWork.Keynote, com.microsoft.Word", forKey: "excludedPlainTextApps")
        try ConfigStore.save(cfg, paths: paths)

        let reloaded = ConfigStore.load(paths: paths)
        XCTAssertEqual(reloaded.plainTextDefault, false)
        XCTAssertEqual(reloaded.maskSensitiveData, false)
        XCTAssertEqual(reloaded.maxItems, 500)
        XCTAssertEqual(reloaded.expiryHours, 24)
        XCTAssertEqual(reloaded.excludedPlainTextApps, ["com.apple.iWork.Keynote", "com.microsoft.Word"])
    }

    func testConfigDecodingIgnoresLegacyUnknownKeys() throws {
        let legacyJSON = Data("""
        {
          "plainTextDefault": false,
          "maxItems": 300,
          "autoPasteOnSelect": true
        }
        """.utf8)
        let decoded = try JSONDecoder().decode(MultiClipConfig.self, from: legacyJSON)
        XCTAssertFalse(decoded.plainTextDefault)
        XCTAssertEqual(decoded.maxItems, 300)
    }

    func testSensitiveDataMaskerCreditCardsSSNsAndSecrets() throws {
        // Valid Visa, Mastercard, Amex, Discover (hyphenated, spaced, contiguous)
        let cards = SensitiveDataMasker.mask(
            "Visa 4242-4242-4242-4242 MC 5555 5555 5555 4444 Amex 3782 822463 10005 Disc 6011111111111117"
        )
        XCTAssertTrue(cards.didMask)
        XCTAssertEqual(cards.categories, ["credit_card"])
        XCTAssertEqual(
            cards.text,
            "Visa ••••-••••-••••-4242 MC •••• •••• •••• 4444 Amex •••• •••••• •0005 Disc ••••••••••••1117"
        )

        // Invalid Luhn checksum and normal numbers must NOT be masked
        let nonCard = SensitiveDataMasker.mask("Order 4242-4242-4242-4241 and build 1234567890123456")
        XCTAssertFalse(nonCard.didMask)
        XCTAssertEqual(nonCard.text, "Order 4242-4242-4242-4241 and build 1234567890123456")

        // Valid SSN masked; invalid SSA area prefixes (000, 666, 9xx) ignored
        let ssn = SensitiveDataMasker.mask("SSN: 123-45-6789, invalid: 000-45-6789 666-12-3456 912-34-5678")
        XCTAssertTrue(ssn.didMask)
        XCTAssertEqual(ssn.categories, ["ssn"])
        XCTAssertEqual(ssn.text, "SSN: •••-••-6789, invalid: 000-45-6789 666-12-3456 912-34-5678")

        // API keys, labeled AWS secrets, DB password, JWT, and PEM private keys
        let secrets = SensitiveDataMasker.mask("""
        STRIPE=sk_live_1234567890abcdef1234
        GH=ghp_abcdefghijklmnopqrstuvwxyz123456
        AWS=AKIAIOSFODNN7EXAMPLE
        AWS_SECRET_ACCESS_KEY=wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY
        aws_session_token = FwoGZXIvYXdzEBYaDExampleSessionTokenValue9999
        "SecretAccessKey": "aBcDeFgHiJkLmNoPqRsTuVwXyZ0123456789+/"
        DB=postgresql://admin:supersecret@db.internal:5432/prod
        JWT=eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U
        -----BEGIN OPENSSH PRIVATE KEY-----
        b3BlbnNzaC1rZXktdjEAAAAABG5vbmU=
        -----END OPENSSH PRIVATE KEY-----
        """)
        XCTAssertTrue(secrets.didMask)
        XCTAssertFalse(secrets.text.contains("supersecret"))
        XCTAssertFalse(secrets.text.contains("1234567890abcdef"))
        XCTAssertFalse(secrets.text.contains("b3BlbnNzaC"))
        XCTAssertFalse(secrets.text.contains("wJalrXUtnFEMI"))
        XCTAssertFalse(secrets.text.contains("FwoGZXIvYXdzEBYa"))
        XCTAssertFalse(secrets.text.contains("aBcDeFgHiJkLmNoP"))
        XCTAssertTrue(secrets.text.contains("sk_live_••••••••1234"))
        XCTAssertTrue(secrets.text.contains("ghp_••••••••3456"))
        XCTAssertTrue(secrets.text.contains("AKIA••••••••MPLE"))
        XCTAssertTrue(secrets.text.contains("AWS_SECRET_ACCESS_KEY=••••••••EKEY"))
        XCTAssertTrue(secrets.text.contains("aws_session_token = ••••••••9999"))
        XCTAssertTrue(secrets.text.contains(#""SecretAccessKey": "••••••••89+/"#))
        XCTAssertTrue(secrets.text.contains("postgresql://admin:••••••••@db.internal:5432/prod"))
        XCTAssertTrue(secrets.text.contains("[REDACTED PRIVATE KEY]"))
    }

    func testPIIMaskingHidesInViewerWhilePreservingCopyPasteAndReveal() throws {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }

        let rawCard = "4532-1488-0343-6464"
        let html = Data("<b>\(rawCard)</b>".utf8)
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setString(rawCard, forType: .string)
        item.setData(html, forType: .html)
        pb.writeObjects([item])

        var cfg = config!
        cfg.maskSensitiveData = true
        cfg.plainTextDefault = true

        let saved = try XCTUnwrap(
            PasteboardService.captureCurrent(from: pb, store: store, config: cfg, frontmostApp: "com.apple.Safari")
        )

        // Viewer preview is masked by default, reveal returns real text, and underlying value stays copyable
        XCTAssertTrue(saved.masked)
        XCTAssertEqual(saved.maskedText, "••••-••••-••••-6464")
        XCTAssertEqual(saved.previewLine, "••••-••••-••••-6464")
        XCTAssertEqual(saved.previewLine(revealed: true), rawCard)
        XCTAssertEqual(saved.plainText, rawCard)

        // Live clipboard still holds the unmasked card so immediate Cmd+V works
        XCTAssertEqual(pb.string(forType: .string), rawCard)

        // Restoring the masked item from history puts the REAL card back onto the pasteboard
        pb.clearContents()
        pb.setString("something-else", forType: .string)
        XCTAssertTrue(PasteboardService.write(item: saved, mode: .plain, to: pb, markInternal: true))
        XCTAssertEqual(pb.string(forType: .string), rawCard)

        // Searching hidden middle digits must NOT match; searching visible last 4 matches
        XCTAssertTrue(try store.list(limit: 10, search: "1488").isEmpty)
        XCTAssertEqual(try store.list(limit: 10, search: "6464").map(\.id), [saved.id])

        // With maskSensitiveData = false, new items are not masked
        cfg.maskSensitiveData = false
        let otherCard = "4242-4242-4242-4242"
        let unmasked = try XCTUnwrap(
            store.save(draft: ClipDraft(kind: .text, plainText: otherCard), config: cfg)
        )
        XCTAssertFalse(unmasked.masked)
        XCTAssertEqual(unmasked.previewLine, otherCard)
    }

    func testCardTrailingCVVExpiryFullwidthAndPEMLinearScan() throws {
        // Card + trailing CVV and card + trailing expiry must still be detected and masked
        let cvv = SensitiveDataMasker.mask("4242 4242 4242 4242 123")
        XCTAssertTrue(cvv.didMask)
        XCTAssertEqual(cvv.text, "•••• •••• •••• 4242 123")

        let expiry = SensitiveDataMasker.mask("4242-4242-4242-4242 08/28")
        XCTAssertTrue(expiry.didMask)
        XCTAssertEqual(expiry.text, "••••-••••-••••-4242 08/28")

        // Fullwidth digits (grouped and contiguous) and fullwidth SSN
        let fullwidthGrouped = SensitiveDataMasker.mask("４２４２ ４２４２ ４２４２ ４２４２")
        XCTAssertTrue(fullwidthGrouped.didMask)
        XCTAssertEqual(fullwidthGrouped.text, "•••• •••• •••• ４２４２")

        let fullwidthContiguous = SensitiveDataMasker.mask("４２４２４２４２４２４２４２４２")
        XCTAssertTrue(fullwidthContiguous.didMask)
        XCTAssertEqual(fullwidthContiguous.text, "••••••••••••４２４２")

        let fullwidthSSN = SensitiveDataMasker.mask("１２３-４５-６７８９")
        XCTAssertTrue(fullwidthSSN.didMask)
        XCTAssertEqual(fullwidthSSN.text, "•••-••-６７８９")

        // Linear PEM scan: unclosed BEGIN must not swallow benign text before a later closed PEM block
        let pemInput = """
        -----BEGIN PRIVATE KEY-----
        benign text between headers
        -----BEGIN RSA PRIVATE KEY-----
        supersecretbody
        -----END RSA PRIVATE KEY-----
        tail
        """
        let pemMasked = SensitiveDataMasker.mask(pemInput)
        XCTAssertTrue(pemMasked.didMask)
        XCTAssertTrue(pemMasked.text.contains("benign text between headers"))
        XCTAssertFalse(pemMasked.text.contains("supersecretbody"))
        XCTAssertTrue(pemMasked.text.contains("[REDACTED PRIVATE KEY]"))

        // Many unclosed BEGIN headers must complete fast without backtracking
        let adversarial = String(repeating: "-----BEGIN PRIVATE KEY-----\n", count: 2_000)
        XCTAssertFalse(SensitiveDataMasker.containsSensitiveData(adversarial))
    }

    func testPIIMaskingInHTMLRTFAndSourceURL() throws {
        var cfg = config!
        cfg.maskSensitiveData = true

        // 1. Secret hidden inside htmlData link href with benign plainText -> flagged masked, real value still copyable
        let htmlDraft = ClipDraft(
            kind: .richText,
            plainText: "link",
            htmlData: Data(#"<a href="postgresql://u:secret@db/app">link</a>"#.utf8)
        )
        let savedHTML = try XCTUnwrap(store.save(draft: htmlDraft, config: cfg))
        XCTAssertTrue(savedHTML.masked)
        XCTAssertEqual(savedHTML.previewLine, "•••••••• (sensitive content)")
        XCTAssertEqual(savedHTML.previewLine(revealed: true), "link")
        XCTAssertEqual(savedHTML.plainText, "link")

        // 2. Secret hidden inside rtfData with benign plainText
        let rtfDraft = ClipDraft(
            kind: .richText,
            plainText: "API docs",
            rtfData: Data(#"{\rtf1\ansi sk_live_1234567890abcdef1234}"#.utf8)
        )
        let savedRTF = try XCTUnwrap(store.save(draft: rtfDraft, config: cfg))
        XCTAssertTrue(savedRTF.masked)
        XCTAssertEqual(savedRTF.previewLine, "•••••••• (sensitive content)")
        XCTAssertEqual(savedRTF.plainText, "API docs")

        // 3. Secret inside sourceURL gets masked in metadata while clip stays usable
        let urlDraft = ClipDraft(
            kind: .richText,
            plainText: "dashboard",
            htmlData: Data("<b>dashboard</b>".utf8),
            sourceURL: "postgresql://u:secret@db/app"
        )
        let savedURL = try XCTUnwrap(store.save(draft: urlDraft, config: cfg))
        XCTAssertTrue(savedURL.masked)
        XCTAssertEqual(savedURL.sourceURL, "postgresql://u:••••••••@db/app")
        XCTAssertEqual(savedURL.plainText, "dashboard")
    }

    func testMaxStorageMBPruningBudget() throws {
        var cfg = config!
        cfg.maxItems = 100
        cfg.expiryHours = 0
        cfg.maxStorageMB = 1 // 1 MB budget for unpinned items

        let chunk = String(repeating: "a", count: 600_000) // ~600 KB each
        let base = Date(timeIntervalSince1970: 20_000)

        let pinned = try XCTUnwrap(
            store.save(draft: ClipDraft(kind: .text, plainText: "P" + chunk), config: cfg, now: base)
        )
        try store.setPinned(id: pinned.id, pinned: true)

        _ = try store.save(draft: ClipDraft(kind: .text, plainText: "1" + chunk), config: cfg, now: base.addingTimeInterval(10))
        _ = try store.save(draft: ClipDraft(kind: .text, plainText: "2" + chunk), config: cfg, now: base.addingTimeInterval(20))
        _ = try store.save(draft: ClipDraft(kind: .text, plainText: "3" + chunk), config: cfg, now: base.addingTimeInterval(30))

        let items = try store.list(limit: 20)
        let prefixes = Set(items.compactMap { $0.plainText.map { String($0.prefix(1)) } })
        // Pinned item is exempt; among unpinned 600 KB items, only the newest fits within 1 MB.
        XCTAssertEqual(prefixes, ["P", "3"])
    }

    func testListKindsWithoutBlobsAndEscapedLIKESearch() throws {
        let base = Date(timeIntervalSince1970: 30_000)
        let html = Data("<b>foo_bar</b>".utf8)
        let rtf = Data(#"{\rtf1\ansi foo_bar}"#.utf8)

        _ = try store.save(draft: ClipDraft(kind: .text, plainText: "100% done"), config: config, now: base)
        _ = try store.save(draft: ClipDraft(kind: .text, plainText: "1000 done"), config: config, now: base.addingTimeInterval(1))
        _ = try store.save(draft: ClipDraft(kind: .text, plainText: "fooXbar"), config: config, now: base.addingTimeInterval(2))
        let rich = try XCTUnwrap(
            store.save(
                draft: ClipDraft(kind: .richText, plainText: "foo_bar", rtfData: rtf, htmlData: html),
                config: config,
                now: base.addingTimeInterval(3)
            )
        )
        let png = try XCTUnwrap(PasteboardService.normalizeToPNG(data: makeTestImageTIFF(), isAlreadyPNG: false))
        _ = try store.save(
            draft: ClipDraft(kind: .image, pngData: png.pngData, imageWidth: png.width, imageHeight: png.height),
            config: config,
            now: base.addingTimeInterval(4)
        )
        _ = try store.save(
            draft: ClipDraft(kind: .file, plainText: "/tmp/a.txt", filePaths: ["/tmp/a.txt"]),
            config: config,
            now: base.addingTimeInterval(5)
        )

        // kinds filter + includeBlobs: false keeps hasFormatting/isRichFormatted without loading BLOB bytes
        let textOnly = try store.list(limit: 20, kinds: [.text, .richText], includeBlobs: false)
        XCTAssertEqual(textOnly.count, 4)
        XCTAssertTrue(textOnly.allSatisfy { $0.kind == .text || $0.kind == .richText })
        let listedRich = try XCTUnwrap(textOnly.first { $0.id == rich.id })
        XCTAssertTrue(listedRich.hasFormatting)
        XCTAssertTrue(listedRich.isRichFormatted)
        XCTAssertNil(listedRich.rtfData)
        XCTAssertNil(listedRich.htmlData)
        let listedPlain = try XCTUnwrap(textOnly.first { $0.plainText == "100% done" })
        XCTAssertFalse(listedPlain.hasFormatting)
        XCTAssertFalse(listedPlain.isRichFormatted)

        // Direct item(byId:) still returns blobs for rich restore
        let fullRich = try XCTUnwrap(store.item(byId: rich.id))
        XCTAssertEqual(fullRich.htmlData, html)
        XCTAssertEqual(fullRich.rtfData, rtf)

        // LIKE search escapes '%' and '_'
        let pctMatches = try store.list(limit: 20, search: "100%", includeBlobs: false)
        XCTAssertEqual(pctMatches.map(\.plainText), ["100% done"])

        let underscoreMatches = try store.list(limit: 20, search: "foo_bar", includeBlobs: false)
        XCTAssertEqual(underscoreMatches.map(\.plainText), ["foo_bar"])
    }

    func testWriteMissingImageDoesNotWipePasteboardAndHTMLFallbackStripsTags() throws {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }

        pb.clearContents()
        pb.setString("preserve-me", forType: .string)

        let missingItem = ClipItem(
            id: 999,
            kind: .image,
            contentHash: "deadbeef",
            plainText: nil,
            rtfData: nil,
            htmlData: nil,
            imagePath: tempRoot.appendingPathComponent("does-not-exist.png").path,
            imageWidth: 10,
            imageHeight: 10,
            filePaths: [],
            sourceApp: nil,
            sourceURL: nil,
            byteSize: 100,
            pinned: false,
            createdAt: Date(),
            updatedAt: Date()
        )

        XCTAssertFalse(PasteboardService.write(item: missingItem, mode: .plain, to: pb, markInternal: true))
        XCTAssertEqual(pb.string(forType: .string), "preserve-me")
        XCTAssertFalse(PasteboardService.write(item: missingItem, mode: .fileReference, to: pb, markInternal: true))
        XCTAssertEqual(pb.string(forType: .string), "preserve-me")

        // HTML-only pasteboard capture uses pure-Swift stripper (no WebKit fetch/hang)
        let htmlOnly = Data(#"<script>evil()</script><style>body{}</style><p>Hello &amp; &lt;b&gt;World&lt;/b&gt;&#39;&quot;&nbsp;ok</p>"#.utf8)
        pb.clearContents()
        let pbItem = NSPasteboardItem()
        pbItem.setData(htmlOnly, forType: .html)
        pb.writeObjects([pbItem])

        var cfg = config!
        cfg.plainTextDefault = false
        let captured = try XCTUnwrap(PasteboardService.captureCurrent(from: pb, store: store, config: cfg))
        XCTAssertEqual(captured.kind, .richText)
        XCTAssertEqual(captured.plainText, "Hello & <b>World</b>'\" ok")
    }

    func testSymlinkInsideImagesDirDoesNotDeleteOutsideTarget() throws {
        let fm = FileManager.default
        let imagesDir = config.resolvedImagesURL
        try fm.createDirectory(at: imagesDir, withIntermediateDirectories: true)

        // 1. Direct file symlink inside imagesDir pointing to an outside file
        let outsideFile = tempRoot.appendingPathComponent("outside-keep.png")
        let png = try XCTUnwrap(PasteboardService.normalizeToPNG(data: makeTestImageTIFF(width: 4, height: 4), isAlreadyPNG: false))
        try png.pngData.write(to: outsideFile)

        let saved = try XCTUnwrap(
            store.save(
                draft: ClipDraft(kind: .image, pngData: png.pngData, imageWidth: png.width, imageHeight: png.height),
                config: config
            )
        )
        let savedPath = try XCTUnwrap(saved.imagePath)
        try fm.removeItem(atPath: savedPath)
        try fm.createSymbolicLink(atPath: savedPath, withDestinationPath: outsideFile.path)

        try store.delete(id: saved.id, imagesDir: imagesDir)
        XCTAssertTrue(fm.fileExists(atPath: outsideFile.path))

        // 2. Directory symlink inside imagesDir pointing to an outside directory
        let outsideDir = tempRoot.appendingPathComponent("outside-dir", isDirectory: true)
        try fm.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        let subLink = imagesDir.appendingPathComponent("sub-link", isDirectory: true)
        try fm.createSymbolicLink(at: subLink, withDestinationURL: outsideDir)

        var subCfg = config!
        subCfg.imagesDir = subLink.path
        let png2 = try XCTUnwrap(PasteboardService.normalizeToPNG(data: makeTestImageTIFF(width: 6, height: 6), isAlreadyPNG: false))
        let savedThroughDirLink = try XCTUnwrap(
            store.save(
                draft: ClipDraft(kind: .image, pngData: png2.pngData, imageWidth: png2.width, imageHeight: png2.height),
                config: subCfg
            )
        )
        let savedThroughPath = try XCTUnwrap(savedThroughDirLink.imagePath)
        let realOutsideTarget = outsideDir.appendingPathComponent(URL(fileURLWithPath: savedThroughPath).lastPathComponent)
        XCTAssertTrue(fm.fileExists(atPath: realOutsideTarget.path))

        try store.delete(id: savedThroughDirLink.id, imagesDir: imagesDir)
        XCTAssertTrue(fm.fileExists(atPath: realOutsideTarget.path))
    }

    func testSensitiveShortTTLAndMonitorPause() throws {
        var cfg = config!
        cfg.expiryHours = 168
        cfg.sensitiveExpiryMinutes = 15
        cfg.maskSensitiveData = true

        let t0 = Date(timeIntervalSince1970: 50_000)
        _ = try store.save(draft: ClipDraft(kind: .text, plainText: "normal-note"), config: cfg, now: t0)
        _ = try store.save(draft: ClipDraft(kind: .text, plainText: "4242-4242-4242-4242"), config: cfg, now: t0)
        let pinnedCard = try XCTUnwrap(
            store.save(draft: ClipDraft(kind: .text, plainText: "5555 5555 5555 4444"), config: cfg, now: t0)
        )
        try store.setPinned(id: pinnedCard.id, pinned: true)

        // 16 minutes later: unpinned masked card expires, normal note and pinned card survive
        let pruned = try store.prune(config: cfg, now: t0.addingTimeInterval(16 * 60))
        XCTAssertEqual(pruned, 1)
        let remaining = try store.list(limit: 10)
        XCTAssertEqual(Set(remaining.compactMap(\.plainText)), ["normal-note", "5555 5555 5555 4444"])

        // Paused monitor drops copies and does not backfill on resume
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        let monitor = PasteboardMonitor(pasteboard: pb, store: store, paths: paths, config: cfg)
        monitor.isPaused = true

        pb.clearContents()
        pb.setString("copied-while-paused", forType: .string)
        monitor.tick(now: t0.addingTimeInterval(20 * 60))

        monitor.isPaused = false
        monitor.tick(now: t0.addingTimeInterval(20 * 60 + 1))

        let allTexts = Set(try store.list(limit: 20).compactMap(\.plainText))
        XCTAssertFalse(allTexts.contains("copied-while-paused"))
    }

    func testBackupExclusionPermissionsSecureDeleteAndConcealedRestore() throws {
        // 1. Time Machine exclusion on appSupportDir and DB
        let dirValues = try paths.appSupportDir.resourceValues(forKeys: [.isExcludedFromBackupKey])
        let dbValues = try paths.databaseURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(dirValues.isExcludedFromBackup, true)
        XCTAssertEqual(dbValues.isExcludedFromBackup, true)

        // 2. Materialized image gets 0600 permissions + backup exclusion
        let png = try XCTUnwrap(PasteboardService.normalizeToPNG(data: makeTestImageTIFF(width: 4, height: 4), isAlreadyPNG: false))
        let imgItem = try XCTUnwrap(
            store.save(
                draft: ClipDraft(kind: .image, pngData: png.pngData, imageWidth: png.width, imageHeight: png.height),
                config: config
            )
        )
        let imgURL = URL(fileURLWithPath: try XCTUnwrap(imgItem.imagePath))
        let imgValues = try imgURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(imgValues.isExcludedFromBackup, true)
        let perms = try FileManager.default.attributesOfItem(atPath: imgURL.path)[.posixPermissions] as? Int
        XCTAssertEqual(perms, 0o600)

        // 3. Restoring a masked item tags pasteboard with ConcealedType + TransientType
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        let secretMarker = "sk_" + "test_" + "UniqueDeleteVerify99887766"
        let secretItem = try XCTUnwrap(
            store.save(draft: ClipDraft(kind: .text, plainText: secretMarker), config: config)
        )
        XCTAssertTrue(secretItem.masked)
        XCTAssertTrue(PasteboardService.write(item: secretItem, mode: .plain, to: pb, markInternal: true))
        let restoredTypes = Set(pb.types ?? [])
        XCTAssertTrue(restoredTypes.contains(.concealed))
        XCTAssertTrue(restoredTypes.contains(.transient))
        XCTAssertEqual(pb.string(forType: .string), secretMarker)

        // Normal item does NOT set ConcealedType
        let normalItem = try XCTUnwrap(
            store.save(draft: ClipDraft(kind: .text, plainText: "ordinary text"), config: config)
        )
        XCTAssertTrue(PasteboardService.write(item: normalItem, mode: .plain, to: pb, markInternal: true))
        XCTAssertFalse(Set(pb.types ?? []).contains(.concealed))

        // 4. clear() with secure_delete + wal_checkpoint + VACUUM physically removes deleted secret bytes from disk
        try store.clear(includePinned: true, imagesDir: config.resolvedImagesURL)
        let dbBytes = try Data(contentsOf: paths.databaseURL)
        XCTAssertNil(dbBytes.range(of: Data(secretMarker.utf8)))
    }

    func testDisplaySanitizerStripsANSIEscapesAndControlChars() throws {
        let hostile = "\u{001B}[31mFake Error\u{001B}[0m\u{001B}]52;c;ZGF0YQ==\u{0007}\r\u{0000}safe\ttext\u{001B}[2J"
        let cleaned = ClipItem.sanitizeForDisplay(hostile)
        XCTAssertEqual(cleaned, "Fake Error safe text")
        XCTAssertFalse(cleaned.contains("\u{001B}"))
        XCTAssertFalse(cleaned.contains("\r"))
    }
}
