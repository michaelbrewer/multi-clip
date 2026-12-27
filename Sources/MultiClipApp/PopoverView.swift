import AppKit
import MultiClipCore
import SwiftUI

struct PopoverView: View {
    @ObservedObject var model: AppModel
    @FocusState private var searchFocused: Bool
    @State private var revealedIDs: Set<Int64> = []

    var body: some View {
        VStack(spacing: 0) {
            if model.showingSettings {
                SettingsView(model: model)
            } else {
                headerBar
                if model.isPaused {
                    HStack(spacing: 6) {
                        Image(systemName: "pause.circle.fill")
                        Text("Recording paused — new copies won’t be saved")
                        Spacer()
                        Button("Resume") { model.togglePaused() }
                            .buttonStyle(.borderless)
                            .font(.caption.weight(.semibold))
                    }
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.orange.opacity(0.12))
                }
                Divider()
                filterBar
                Divider()
                historyList
                Divider()
                footerBar
            }
        }
        .frame(width: 450, height: 540)
        .overlay(alignment: .bottom) {
            if let toast = model.toastMessage {
                Text(toast)
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.ultraThickMaterial, in: Capsule())
                    .shadow(radius: 3)
                    .padding(.bottom, 42)
                    .transition(.opacity)
            }
        }
        .onAppear {
            searchFocused = true
        }
        .onDisappear {
            searchFocused = false
            revealedIDs.removeAll()
        }
        .onChange(of: model.focusSearchTrigger) { _, _ in
            revealedIDs.removeAll()
            searchFocused = false
            DispatchQueue.main.async {
                searchFocused = true
            }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search clipboard…", text: $model.searchText)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                if !model.searchText.isEmpty {
                    Button {
                        model.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))

            Button {
                model.togglePlainTextDefault()
            } label: {
                Text("Aa")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(
                        model.config.plainTextDefault
                            ? Color.accentColor.opacity(0.2)
                            : Color.secondary.opacity(0.12),
                        in: RoundedRectangle(cornerRadius: 6)
                    )
                    .foregroundStyle(model.config.plainTextDefault ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
            .help(model.config.plainTextDefault
                  ? "Plain-text default is ON (click to keep formatting)"
                  : "Plain-text default is OFF (click to strip formatting)")

            Button {
                model.togglePaused()
            } label: {
                Image(systemName: model.isPaused ? "play.circle.fill" : "pause.circle")
                    .foregroundStyle(model.isPaused ? Color.orange : Color.secondary)
            }
            .buttonStyle(.borderless)
            .help(model.isPaused ? "Resume clipboard recording" : "Pause clipboard recording (for screen sharing / sensitive sessions)")

            Button {
                model.openImagesFolder()
            } label: {
                Image(systemName: "photo.on.rectangle.angled")
            }
            .buttonStyle(.borderless)
            .help("Open browsable copied images folder in Finder")

            Button {
                model.showingSettings = true
            } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.borderless)
            .help("Settings")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private var filterBar: some View {
        HStack(spacing: 6) {
            ForEach(ClipFilter.allCases) { f in
                Button {
                    model.filter = f
                } label: {
                    Text(f.rawValue)
                        .font(.caption.weight(model.filter == f ? .semibold : .regular))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            model.filter == f ? Color.accentColor.opacity(0.18) : Color.clear,
                            in: Capsule()
                        )
                        .foregroundStyle(model.filter == f ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.plain)
            }
            Spacer()
            Text("⌥⇧V")
                .font(.caption2.monospaced())
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }

    private var historyList: some View {
        Group {
            if model.items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "clipboard")
                        .font(.system(size: 28))
                        .foregroundStyle(.tertiary)
                    Text(model.searchText.isEmpty ? "No clipboard items yet" : "No matching items")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("Copy text, screenshots, or files — images auto-save to your browsable folder.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(model.items.enumerated()), id: \.element.id) { idx, item in
                                ClipRowView(
                                    item: item,
                                    isSelected: idx == model.selectedIndex,
                                    isRevealed: revealedIDs.contains(item.id),
                                    onToggleReveal: {
                                        if revealedIDs.contains(item.id) {
                                            revealedIDs.remove(item.id)
                                        } else {
                                            revealedIDs.insert(item.id)
                                        }
                                    },
                                    model: model
                                )
                                .id(item.id)
                                .onTapGesture {
                                    model.selectedIndex = idx
                                    model.select(item)
                                }
                            }
                        }
                        .padding(6)
                    }
                    .onChange(of: model.selectedIndex) { _, newIdx in
                        if model.items.indices.contains(newIdx) {
                            withAnimation(.easeOut(duration: 0.1)) {
                                proxy.scrollTo(model.items[newIdx].id, anchor: .center)
                            }
                        }
                    }
                }
            }
        }
    }

    private var footerBar: some View {
        HStack {
            let sizeStr = ByteCountFormatter.string(fromByteCount: model.stats.totalBytes, countStyle: .file)
            Text("\(model.stats.totalItems) items · \(sizeStr)")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Clear") {
                model.clearUnpinned()
            }
            .buttonStyle(.borderless)
            .font(.caption)
            .help("Clear unpinned history")

            Button("Quit") {
                NSApp.terminate(nil)
            }
            .buttonStyle(.borderless)
            .font(.caption)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }
}

private struct ClipRowView: View {
    let item: ClipItem
    let isSelected: Bool
    let isRevealed: Bool
    let onToggleReveal: () -> Void
    @ObservedObject var model: AppModel
    @State private var isHovered = false

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }()

    var body: some View {
        let content = HStack(alignment: .center, spacing: 10) {
            leadingVisual

            VStack(alignment: .leading, spacing: 3) {
                Text(item.previewLine(revealed: isRevealed))
                    .font(.system(size: 12.5))
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .foregroundStyle(.primary)

                HStack(spacing: 5) {
                    if item.pinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(.orange)
                    }
                    if item.masked {
                        HStack(spacing: 3) {
                            Image(systemName: isRevealed ? "eye" : "lock.shield.fill")
                            Text(isRevealed ? "REVEALED" : "MASKED")
                        }
                        .font(.system(size: 9, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1.5)
                        .background((isRevealed ? Color.orange : Color.teal).opacity(0.16), in: RoundedRectangle(cornerRadius: 3))
                        .foregroundStyle(isRevealed ? .orange : .teal)
                    }
                    if item.isRichFormatted {
                        Text("RICH")
                            .font(.system(size: 9, weight: .semibold))
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1.5)
                            .background(Color.purple.opacity(0.16), in: RoundedRectangle(cornerRadius: 3))
                            .foregroundStyle(.purple)
                    }
                    if let app = shortAppName(item.sourceApp) {
                        Text(app)
                            .font(.caption2)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .foregroundStyle(.secondary)
                    }
                    Text(item.formattedByteSize)
                        .font(.caption2)
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundStyle(.tertiary)
                    Text(Self.relativeFormatter.localizedString(for: item.updatedAt, relativeTo: Date()))
                        .font(.caption2)
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if isHovered || isSelected || isRevealed {
                actionButtons
                    .fixedSize()
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(isSelected ? Color.accentColor.opacity(0.16) : (isHovered ? Color.secondary.opacity(0.08) : Color.clear))
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }

        if let path = item.browsablePath, FileManager.default.fileExists(atPath: path) {
            content.draggable(URL(fileURLWithPath: path))
        } else {
            content
        }
    }

    @ViewBuilder
    private var leadingVisual: some View {
        switch item.kind {
        case .image:
            if let path = item.imagePath, let thumb = model.thumbnail(for: path) {
                Image(nsImage: thumb)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 40, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.2), lineWidth: 0.5))
            } else {
                iconBox("photo")
            }
        case .file:
            if let first = item.filePaths.first {
                Image(nsImage: NSWorkspace.shared.icon(forFile: first))
                    .resizable()
                    .frame(width: 28, height: 28)
                    .frame(width: 34, height: 34)
            } else {
                iconBox("doc")
            }
        case .richText:
            iconBox("doc.richtext")
        case .text:
            iconBox("text.alignleft")
        }
    }

    private func iconBox(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 14))
            .foregroundStyle(.secondary)
            .frame(width: 34, height: 34)
            .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
    }

    private var actionButtons: some View {
        HStack(spacing: 4) {
            if item.masked {
                Button {
                    onToggleReveal()
                } label: {
                    Image(systemName: isRevealed ? "eye.slash" : "eye")
                        .font(.system(size: 11))
                        .foregroundStyle(isRevealed ? .orange : .teal)
                }
                .buttonStyle(.borderless)
                .help(isRevealed ? "Hide sensitive text" : "Temporarily reveal (auto-hides on close)")
            }

            if item.isRichFormatted {
                Button {
                    model.select(item, mode: .rich)
                } label: {
                    Image(systemName: "textformat")
                        .font(.system(size: 11))
                }
                .buttonStyle(.borderless)
                .help("Copy WITH original formatting (⇧↩)")
            }

            if let path = item.browsablePath {
                Button {
                    model.select(item, mode: .filePath, closeAfter: false)
                } label: {
                    Image(systemName: "link")
                        .font(.system(size: 11))
                }
                .buttonStyle(.borderless)
                .help("Copy file path (paste with ⌘⇧G in file dialogs)")

                Button {
                    model.revealInFinder(path)
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 11))
                }
                .buttonStyle(.borderless)
                .help("Reveal file in Finder")
            }

            Button {
                model.togglePin(item)
            } label: {
                Image(systemName: item.pinned ? "pin.slash" : "pin")
                    .font(.system(size: 11))
            }
            .buttonStyle(.borderless)
            .help(item.pinned ? "Unpin" : "Pin (never expires)")

            Button {
                model.delete(item)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("Delete")
        }
    }

    private func shortAppName(_ bundleID: String?) -> String? {
        guard let bundleID, !bundleID.isEmpty else { return nil }
        return bundleID.split(separator: ".").last.map(String.init)
    }
}
