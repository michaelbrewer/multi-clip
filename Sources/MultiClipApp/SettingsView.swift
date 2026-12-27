import AppKit
import MultiClipCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @State private var draft: MultiClipConfig
    @State private var excludedPlainTextInput: String
    @State private var ignoredAppsInput: String

    init(model: AppModel) {
        self.model = model
        _draft = State(initialValue: model.config)
        _excludedPlainTextInput = State(initialValue: model.config.excludedPlainTextApps.joined(separator: ", "))
        _ignoredAppsInput = State(initialValue: model.config.ignoredApps.joined(separator: ", "))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button {
                    applyAndClose()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                        Text("Back")
                    }
                }
                .buttonStyle(.borderless)
                Spacer()
                Text("Settings")
                    .font(.headline)
                Spacer()
                Button("Save") {
                    apply()
                    model.showToast("Settings saved")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    section("Formatting") {
                        Toggle("Plain-text default for formatted text", isOn: $draft.plainTextDefault)
                            .onChange(of: draft.plainTextDefault) { _, _ in apply() }
                        Text("Strips rich formatting on copy so normal ⌘V pastes plain text. Original RTF/HTML stays saved in history (use ⇧↩ to paste formatted).")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Keep formatting for apps (bundle IDs)")
                                .font(.caption.weight(.medium))
                            TextField("com.apple.iWork.Keynote, com.microsoft.Word", text: $excludedPlainTextInput)
                                .textFieldStyle(.roundedBorder)
                                .font(.caption)
                        }
                    }

                    section("Clipboard Limits & Expiry") {
                        Picker("Max history items", selection: $draft.maxItems) {
                            ForEach(mergedOptions([50, 100, 200, 500, 1000, 2000], current: draft.maxItems), id: \.self) { count in
                                Text(count == 1 ? "1 item" : "\(count) items").tag(count)
                            }
                        }
                        .onChange(of: draft.maxItems) { _, _ in apply() }

                        Picker("Auto-expire unpinned after", selection: $draft.expiryHours) {
                            ForEach(mergedOptions([1, 6, 24, 168, 720, 0], current: draft.expiryHours, zeroAtEnd: true), id: \.self) { hours in
                                Text(expiryLabel(hours)).tag(hours)
                            }
                        }
                        .onChange(of: draft.expiryHours) { _, _ in apply() }

                        Picker("Auto-expire masked secrets after", selection: $draft.sensitiveExpiryMinutes) {
                            ForEach(mergedOptions([1, 5, 15, 60, 0], current: draft.sensitiveExpiryMinutes, zeroAtEnd: true), id: \.self) { mins in
                                Text(sensitiveExpiryLabel(mins)).tag(mins)
                            }
                        }
                        .onChange(of: draft.sensitiveExpiryMinutes) { _, _ in apply() }

                        Picker("Max storage budget", selection: $draft.maxStorageMB) {
                            ForEach(mergedOptions([50, 100, 250, 500, 1024, 0], current: draft.maxStorageMB, zeroAtEnd: true), id: \.self) { mb in
                                Text(storageLabel(mb)).tag(mb)
                            }
                        }
                        .onChange(of: draft.maxStorageMB) { _, _ in apply() }

                        Picker("Skip single items over", selection: $draft.maxItemSizeMB) {
                            ForEach(mergedOptions([5, 10, 25, 50, 100], current: draft.maxItemSizeMB), id: \.self) { mb in
                                Text("\(mb) MB").tag(mb)
                            }
                        }
                        .onChange(of: draft.maxItemSizeMB) { _, _ in apply() }
                    }

                    section("Browsable Images Folder") {
                        Text(draft.imagesDir)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                        HStack {
                            Button("Open in Finder") {
                                model.openImagesFolder()
                            }
                            Button("Choose Folder…") {
                                model.chooseImagesFolder()
                                draft.imagesDir = model.config.imagesDir
                            }
                        }
                        Text("Tip: Drag this folder into Finder’s Favorites sidebar to pick copied screenshots from any file upload dialog.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    section("Behavior & Privacy") {
                        Toggle("Auto-mask credit cards, SSNs & API keys", isOn: $draft.maskSensitiveData)
                            .onChange(of: draft.maskSensitiveData) { _, _ in apply() }
                        Text("Hides detected cards, SSNs & keys in the viewer until you click Reveal; selecting or pasting still copies the real value.")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Toggle("Ignore Universal Clipboard (iPhone/iPad)", isOn: $draft.ignoreRemoteClipboard)
                            .onChange(of: draft.ignoreRemoteClipboard) { _, _ in apply() }

                        let pbStatus = PasteboardService.currentAccessStatus()
                        if pbStatus != .unsupported {
                            HStack {
                                Text("Pasteboard permission: \(pbStatus.rawValue)")
                                    .font(.caption)
                                    .foregroundStyle(pbStatus == .alwaysAllow ? .green : .orange)
                                Spacer()
                                if pbStatus != .alwaysAllow {
                                    Button("Open Privacy Settings") {
                                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy") {
                                            NSWorkspace.shared.open(url)
                                        }
                                    }
                                    .font(.caption)
                                }
                            }
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Ignored apps (never recorded)")
                                .font(.caption.weight(.medium))
                            TextField("Bundle IDs separated by commas", text: $ignoredAppsInput)
                                .textFieldStyle(.roundedBorder)
                                .font(.caption)
                        }
                    }
                }
                .padding(12)
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 8) {
                content()
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func mergedOptions(_ presets: [Int], current: Int, zeroAtEnd: Bool = false) -> [Int] {
        var values = presets
        if !values.contains(current) {
            values.append(current)
        }
        if zeroAtEnd {
            let nonZero = values.filter { $0 > 0 }.sorted()
            return values.contains(0) ? nonZero + [0] : nonZero
        }
        return values.sorted()
    }

    private func expiryLabel(_ hours: Int) -> String {
        switch hours {
        case 0: return "Never"
        case 1: return "1 hour"
        case 168: return "7 days"
        case 720: return "30 days"
        default: return "\(hours) hours"
        }
    }

    private func sensitiveExpiryLabel(_ minutes: Int) -> String {
        switch minutes {
        case 0: return "Same as normal"
        case 1: return "1 minute"
        case 60: return "1 hour"
        default: return "\(minutes) minutes"
        }
    }

    private func storageLabel(_ mb: Int) -> String {
        switch mb {
        case 0: return "Unlimited"
        case 1024: return "1 GB"
        default:
            if mb > 1024 && mb % 1024 == 0 {
                return "\(mb / 1024) GB"
            }
            return "\(mb) MB"
        }
    }

    private func apply() {
        var next = draft
        next.excludedPlainTextApps = MultiClipConfig.parseCommaList(excludedPlainTextInput)
        next.ignoredApps = MultiClipConfig.parseCommaList(ignoredAppsInput)
        model.saveConfig(next)
        draft = model.config
    }

    private func applyAndClose() {
        apply()
        model.showingSettings = false
    }
}
