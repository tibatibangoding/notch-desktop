import AppKit
import SwiftUI

struct ConverterSettingsTab: View {
    @ObservedObject var settingsStore: SettingsStore
    @ObservedObject var converterManager: ConverterManager

    @State private var copiedHintID: String? = nil
    @State private var copiedHintResetTask: Task<Void, Never>? = nil
    @State private var binaryRefreshTask: Task<Void, Never>? = nil

    private static let overridableBinaries = ["ffmpeg", "pandoc", "7zz", "magick"]
    private static let defaultOutputFolder = "~/Downloads/TibaTibaNotch"

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsSectionCard("Output & Quality") {
                SettingsRow(title: "Output Location") {
                    Picker("", selection: outputModeBinding) {
                        Text("Same as source").tag(OutputLocationMode.sameAsSource)
                        Text("Custom folder").tag(OutputLocationMode.custom)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 236)
                }

                if case let .custom(path) = settingsStore.settings.converterOutputLocation {
                    HStack(spacing: 8) {
                        Text(path.isEmpty ? Self.defaultOutputFolder : path)
                            .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                            .foregroundColor(Color.white.opacity(0.75))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(SettingsPalette.recessedFill)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .stroke(SettingsPalette.cardBorder, lineWidth: 0.75)
                            )

                        Button("Choose…") {
                            chooseOutputFolder()
                        }
                        .buttonStyle(.bordered)
                    }
                }

                SettingsCardDivider()

                SettingsRow(
                    title: "Default Quality Preset",
                    subtitle: settingsStore.settings.defaultQualityPreset.summary
                ) {
                    Picker("", selection: $settingsStore.settings.defaultQualityPreset) {
                        ForEach(QualityPreset.allCases) { preset in
                            Text(preset.displayName).tag(preset)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 170)
                }
            }

            SettingsSectionCard(
                "Custom Binary Path Overrides",
                footer: "Leave empty to auto-detect tools in Homebrew and system directories."
            ) {
                VStack(spacing: 9) {
                    ForEach(Array(Self.overridableBinaries.enumerated()), id: \.element) { index, binaryName in
                        HStack(spacing: 8) {
                            Text(binaryName)
                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                .foregroundColor(Color.white.opacity(0.88))
                                .frame(width: 62, alignment: .center)
                                .padding(.vertical, 4)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(SettingsPalette.recessedFill)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .stroke(SettingsPalette.cardBorder, lineWidth: 0.75)
                                )

                            TextField(
                                "Auto-detect",
                                text: binaryPathBinding(for: binaryName)
                            )
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5, weight: .regular, design: .monospaced))

                            Button("Browse…") {
                                chooseBinary(for: binaryName)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button("Clear") {
                                setBinaryPath("", for: binaryName)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(currentBinaryPath(for: binaryName).isEmpty)
                        }

                        if index < Self.overridableBinaries.count - 1 {
                            SettingsCardDivider()
                        }
                    }
                }
            }

            SettingsSectionCard("Detected Tools") {
                HStack {
                    let availableCount = converterManager.binaryStatuses.filter { $0.isAvailable }.count
                    let totalCount = converterManager.binaryStatuses.count
                    SettingsStatusBadge(
                        text: "\(availableCount) / \(totalCount) detected",
                        color: availableCount == totalCount ? NotchTheme.successGreen : NotchTheme.accentBlue
                    )

                    Spacer()

                    Button("Refresh") {
                        BinaryLocator.invalidateCache()
                        converterManager.refreshBinaryStatuses()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                SettingsCardDivider()

                VStack(spacing: 8) {
                    ForEach(Array(converterManager.binaryStatuses.enumerated()), id: \.element.id) { index, status in
                        binaryStatusRow(status)
                        if index < converterManager.binaryStatuses.count - 1 {
                            SettingsCardDivider()
                        }
                    }
                }
            }
        }
        .onAppear {
            converterManager.refreshBinaryStatuses()
        }
        .onDisappear {
            binaryRefreshTask?.cancel()
            binaryRefreshTask = nil
            copiedHintResetTask?.cancel()
            copiedHintResetTask = nil
        }
    }

    private func binaryStatusRow(_ status: BinaryStatus) -> some View {
        let brewCommand = Self.extractBrewCommand(from: status.installHint)
        let isCopied = copiedHintID == status.id

        return HStack(alignment: .center, spacing: 10) {
            Circle()
                .fill(status.isAvailable ? NotchTheme.successGreen : NotchTheme.warningAmber)
                .frame(width: 7, height: 7)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(status.name)
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundColor(.white)

                    Text(status.isAvailable ? "Detected" : "Missing")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(status.isAvailable ? NotchTheme.successGreen : NotchTheme.warningAmber)
                }

                if let resolvedPath = status.path, status.isAvailable {
                    Text(resolvedPath)
                        .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                        .foregroundColor(Color.white.opacity(0.48))
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else {
                    Text(status.installHint)
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundColor(Color.white.opacity(0.54))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer()

            if !status.isAvailable, let brewCommand = brewCommand {
                Button {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(brewCommand, forType: .string)
                    copiedHintID = status.id
                    copiedHintResetTask?.cancel()
                    copiedHintResetTask = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 1_800_000_000)
                        guard !Task.isCancelled else { return }
                        if copiedHintID == status.id {
                            copiedHintID = nil
                        }
                    }
                } label: {
                    Text(isCopied ? "Copied" : "Copy Hint")
                        .foregroundColor(isCopied ? NotchTheme.successGreen : .white)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    private enum OutputLocationMode: Hashable {
        case sameAsSource
        case custom
    }

    private var outputModeBinding: Binding<OutputLocationMode> {
        Binding(
            get: {
                switch settingsStore.settings.converterOutputLocation {
                case .sameAsSource:
                    return .sameAsSource
                case .custom:
                    return .custom
                }
            },
            set: { mode in
                switch mode {
                case .sameAsSource:
                    settingsStore.settings.converterOutputLocation = .sameAsSource
                case .custom:
                    let existingPath: String
                    if case let .custom(path) = settingsStore.settings.converterOutputLocation, !path.isEmpty {
                        existingPath = path
                    } else {
                        existingPath = Self.defaultOutputFolder
                    }
                    settingsStore.settings.converterOutputLocation = .custom(existingPath)
                }
            }
        )
    }

    private func currentBinaryPath(for name: String) -> String {
        settingsStore.settings.customBinaryPaths[name] ?? ""
    }

    private func binaryPathBinding(for name: String) -> Binding<String> {
        Binding(
            get: { settingsStore.settings.customBinaryPaths[name] ?? "" },
            set: { newValue in
                setBinaryPath(newValue, for: name)
            }
        )
    }

    private func setBinaryPath(_ path: String, for name: String, debounce: Bool = true) {
        settingsStore.settings.customBinaryPaths[name] = path
        binaryRefreshTask?.cancel()
        binaryRefreshTask = Task { @MainActor in
            if debounce {
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            guard !Task.isCancelled else { return }
            BinaryLocator.invalidateCache()
            converterManager.refreshBinaryStatuses()
        }
    }

    private func chooseOutputFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Select Folder"

        if case let .custom(path) = settingsStore.settings.converterOutputLocation, !path.isEmpty {
            let expanded = NSString(string: path).expandingTildeInPath
            panel.directoryURL = URL(fileURLWithPath: expanded, isDirectory: true)
        }

        if panel.runModal() == .OK, let url = panel.url {
            settingsStore.settings.converterOutputLocation = .custom(url.path)
        }
    }

    private func chooseBinary(for name: String) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.prompt = "Select \(name)"

        let fm = FileManager.default
        if fm.fileExists(atPath: "/opt/homebrew/bin") {
            panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/bin", isDirectory: true)
        } else if fm.fileExists(atPath: "/usr/local/bin") {
            panel.directoryURL = URL(fileURLWithPath: "/usr/local/bin", isDirectory: true)
        }

        if panel.runModal() == .OK, let url = panel.url {
            setBinaryPath(url.path, for: name, debounce: false)
        }
    }

    private static func extractBrewCommand(from hint: String) -> String? {
        guard let range = hint.range(of: "brew install ") else { return nil }
        let remainder = hint[range.lowerBound...]
        if let end = remainder.range(of: " or ") {
            return String(remainder[..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return String(remainder).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    }
}
