import AppKit
import SwiftUI
import UniformTypeIdentifiers

public struct ConverterView: View {
    @ObservedObject private var manager: ConverterManager

    @State private var isDropTargeted: Bool = false
    @State private var copiedJobID: UUID?

    public init(manager: ConverterManager) {
        self.manager = manager
    }

    public var body: some View {
        VStack(spacing: 6) {
            stagingSection

            if !manager.stagedURLs.isEmpty {
                controlsBar
            }

            if !manager.jobs.isEmpty {
                jobsSection
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
    }

    // MARK: - Drop Zone / Staging Area

    @ViewBuilder
    private var stagingSection: some View {
        if manager.stagedURLs.isEmpty {
            emptyDropZone
        } else {
            stagedFilesBar
        }
    }

    private var emptyDropZone: some View {
        Button {
            openFilePicker()
        } label: {
            let compact = !manager.jobs.isEmpty
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.doc.fill")
                    .font(.system(size: compact ? 13 : 16, weight: .medium))
                    .foregroundColor(isDropTargeted ? NotchTheme.accentBlue : NotchTheme.secondaryText)

                VStack(alignment: .leading, spacing: 1) {
                    Text(isDropTargeted ? "Release to stage files" : "Drop files here or click to browse")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(NotchTheme.primaryText)

                    if !compact {
                        Text("Images, Video, Audio, Documents & Archives")
                            .font(.system(size: 10, weight: .regular))
                            .foregroundColor(NotchTheme.tertiaryText)
                    }
                }

                Spacer(minLength: 0)

                Text("Browse")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(NotchTheme.accentBlue)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(NotchTheme.accentBlue.opacity(0.16))
                    )
            }
            .padding(.horizontal, 12)
            .padding(.vertical, compact ? 7 : 14)
            .frame(maxWidth: .infinity, maxHeight: compact ? 38 : .infinity)
            .background(
                RoundedRectangle(cornerRadius: NotchTheme.cardCornerRadius, style: .continuous)
                    .fill(isDropTargeted ? NotchTheme.accentBlue.opacity(0.14) : NotchTheme.cardSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: NotchTheme.cardCornerRadius, style: .continuous)
                    .stroke(
                        isDropTargeted ? NotchTheme.accentBlue.opacity(0.9) : NotchTheme.hairlineStroke,
                        style: StrokeStyle(lineWidth: 1, dash: [5, 3])
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var stagedFilesBar: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(manager.stagedURLs, id: \.self) { url in
                        stagedFileChip(url)
                    }
                }
            }

            Button {
                openFilePicker()
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(NotchTheme.secondaryText)
                    .frame(width: 22, height: 22)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(NotchTheme.cardSurface)
                    )
            }
            .buttonStyle(.plain)
            .help("Add more files")

            Button {
                manager.clearStaged()
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(NotchTheme.tertiaryText)
                    .frame(width: 22, height: 22)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(NotchTheme.cardSurface)
                    )
            }
            .buttonStyle(.plain)
            .help("Clear staged files")
        }
        .frame(height: 26)
    }

    private func stagedFileChip(_ url: URL) -> some View {
        let detected = FormatRegistry.detectFormat(for: url)
        return HStack(spacing: 4) {
            Image(systemName: detected?.category.iconName ?? "doc.fill")
                .font(.system(size: 9, weight: .medium))
                .foregroundColor(NotchTheme.accentBlue)

            Text(url.lastPathComponent)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(NotchTheme.primaryText)
                .lineLimit(1)
                .frame(maxWidth: 120, alignment: .leading)

            Button {
                manager.removeStagedFile(url)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundColor(NotchTheme.tertiaryText)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(NotchTheme.cardSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(NotchTheme.hairlineStroke, lineWidth: 1)
        )
    }

    // MARK: - Target Format & Quality Controls

    private var controlsBar: some View {
        let isExtractSelected = (manager.selectedTargetFormat?.id == FormatRegistry.extractFormat.id)

        return VStack(spacing: 5) {
            // Target format pills
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    Text("To:")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(NotchTheme.tertiaryText)
                        .padding(.trailing, 2)

                    ForEach(manager.availableTargets) { format in
                        targetPill(for: format)
                    }
                }
            }
            .frame(height: 22)

            // Quality preset segmented picker + Convert button
            HStack(spacing: 8) {
                if !isExtractSelected {
                    presetPicker
                } else {
                    Text("Extracts archive into a new folder")
                        .font(.system(size: 10, weight: .regular))
                        .foregroundColor(NotchTheme.secondaryText)
                    Spacer(minLength: 0)
                }

                Spacer(minLength: 4)

                Button {
                    manager.startBatchConversion()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: isExtractSelected ? "archivebox" : "arrow.triangle.2.circlepath")
                            .font(.system(size: 10, weight: .semibold))
                        Text("\(isExtractSelected ? "Extract" : "Convert") (\(manager.stagedURLs.count))")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(manager.selectedTargetFormat != nil ? NotchTheme.accentBlue : NotchTheme.hoverSurface)
                    )
                }
                .buttonStyle(.plain)
                .disabled(manager.selectedTargetFormat == nil)
            }
            .frame(height: 26)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: NotchTheme.cardCornerRadius, style: .continuous)
                .fill(NotchTheme.cardSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: NotchTheme.cardCornerRadius, style: .continuous)
                .stroke(NotchTheme.hairlineStroke, lineWidth: 1)
        )
    }

    private func targetPill(for format: FileFormat) -> some View {
        let isSelected = (manager.selectedTargetFormat?.id == format.id)
        return Button {
            manager.selectedTargetFormat = format
        } label: {
            Text(format.displayName)
                .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                .foregroundColor(isSelected ? .white : NotchTheme.secondaryText)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule()
                        .fill(isSelected ? NotchTheme.accentBlue : NotchTheme.hoverSurface.opacity(0.65))
                )
        }
        .buttonStyle(.plain)
    }

    private var presetPicker: some View {
        HStack(spacing: 2) {
            ForEach(QualityPreset.allCases) { preset in
                let isSelected = (manager.selectedPreset == preset)
                let label = preset == .webOptimized ? "Web" : preset.displayName
                Button {
                    manager.selectedPreset = preset
                } label: {
                    Text(label)
                        .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                        .foregroundColor(isSelected ? NotchTheme.primaryText : NotchTheme.secondaryText)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(isSelected ? NotchTheme.hoverSurface : Color.clear)
                        )
                }
                .buttonStyle(.plain)
                .help(preset.summary)
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.black.opacity(0.35))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(NotchTheme.hairlineStroke, lineWidth: 1)
        )
    }

    // MARK: - Batch Job List

    private var jobsSection: some View {
        VStack(spacing: 4) {
            HStack {
                Text("Queue (\(manager.jobs.count))")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(NotchTheme.secondaryText)

                Spacer(minLength: 0)

                if hasFinishedJobs {
                    Button {
                        manager.clearCompletedJobs()
                    } label: {
                        Text("Clear Done")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(NotchTheme.tertiaryText)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 2)

            ScrollView(.vertical, showsIndicators: true) {
                VStack(spacing: 4) {
                    ForEach(manager.jobs) { job in
                        jobRow(job)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func jobRow(_ job: ConversionJob) -> some View {
        HStack(spacing: 7) {
            statusIcon(for: job.status)
                .frame(width: 14, height: 14)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(job.sourceURL.lastPathComponent)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(NotchTheme.primaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Text("→ \(job.targetFormat.displayName)")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(NotchTheme.accentBlue)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(NotchTheme.accentBlue.opacity(0.14))
                        )

                    Spacer(minLength: 0)
                }

                statusDetail(for: job.status)
            }

            jobActions(for: job)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(NotchTheme.cardSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(NotchTheme.hairlineStroke, lineWidth: 1)
        )
    }

    @ViewBuilder
    private func statusIcon(for status: ConversionStatus) -> some View {
        switch status {
        case .pending:
            Image(systemName: "clock")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(NotchTheme.tertiaryText)
        case .running:
            ProgressView()
                .scaleEffect(0.55)
                .frame(width: 14, height: 14)
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(NotchTheme.successGreen)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(NotchTheme.dangerRed)
        case .cancelled:
            Image(systemName: "slash.circle")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(NotchTheme.warningAmber)
        }
    }

    @ViewBuilder
    private func statusDetail(for status: ConversionStatus) -> some View {
        switch status {
        case .pending:
            Text("Waiting…")
                .font(.system(size: 9.5, weight: .regular))
                .foregroundColor(NotchTheme.tertiaryText)

        case let .running(progress):
            HStack(spacing: 6) {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.12))
                            .frame(height: 3.5)

                        Capsule()
                            .fill(NotchTheme.accentBlue)
                            .frame(
                                width: max(4, proxy.size.width * CGFloat(min(1, max(0, progress)))),
                                height: 3.5
                            )
                    }
                    .frame(maxHeight: .infinity, alignment: .center)
                }
                .frame(height: 6)

                Text("\(Int((progress * 100).rounded()))%")
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundColor(NotchTheme.secondaryText)
                    .frame(width: 28, alignment: .trailing)
            }

        case let .completed(url):
            Text(url.lastPathComponent)
                .font(.system(size: 9.5, weight: .regular))
                .foregroundColor(NotchTheme.secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)

        case let .failed(message):
            Text(message)
                .font(.system(size: 9.5, weight: .regular))
                .foregroundColor(NotchTheme.dangerRed)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(message)

        case .cancelled:
            Text("Cancelled")
                .font(.system(size: 9.5, weight: .regular))
                .foregroundColor(NotchTheme.warningAmber)
        }
    }

    @ViewBuilder
    private func jobActions(for job: ConversionJob) -> some View {
        switch job.status {
        case .pending, .running:
            rowIconButton(systemName: "xmark.circle", tint: NotchTheme.secondaryText, help: "Cancel") {
                manager.cancelJob(job.id)
            }

        case .failed, .cancelled:
            rowIconButton(systemName: "arrow.clockwise", tint: NotchTheme.accentBlue, help: "Retry") {
                manager.retryJob(job.id)
            }

        case let .completed(outputURL):
            HStack(spacing: 4) {
                DraggableFileView(fileURL: outputURL)
                    .frame(width: 22, height: 20)

                rowIconButton(
                    systemName: copiedJobID == job.id ? "checkmark" : "doc.on.doc",
                    tint: copiedJobID == job.id ? NotchTheme.successGreen : NotchTheme.secondaryText,
                    help: "Copy file"
                ) {
                    manager.copyFileToPasteboard(outputURL)
                    copiedJobID = job.id
                    let targetID = job.id
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 1_400_000_000)
                        if copiedJobID == targetID {
                            copiedJobID = nil
                        }
                    }
                }

                rowIconButton(systemName: "folder", tint: NotchTheme.secondaryText, help: "Reveal in Finder") {
                    manager.revealInFinder(outputURL)
                }
            }
        }
    }

    private func rowIconButton(
        systemName: String,
        tint: Color,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundColor(tint)
                .frame(width: 22, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.white.opacity(0.06))
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }

    // MARK: - Helpers

    private var hasFinishedJobs: Bool {
        manager.jobs.contains { job in
            switch job.status {
            case .completed, .failed, .cancelled:
                return true
            case .pending, .running:
                return false
            }
        }
    }

    private func openFilePicker() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.title = "Select files to convert"
        panel.prompt = "Add"
        if panel.runModal() == .OK {
            manager.stageFiles(panel.urls)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let typeIdentifier = UTType.fileURL.identifier
        let matching = providers.filter { $0.hasItemConformingToTypeIdentifier(typeIdentifier) }
        guard !matching.isEmpty else { return false }

        let group = DispatchGroup()
        let collector = ConverterURLCollector()

        for provider in matching {
            group.enter()
            provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, _ in
                if let url = ConverterDropURLParser.extractURL(from: item) {
                    collector.append(url)
                }
                group.leave()
            }
        }

        group.notify(queue: .main) {
            let urls = collector.snapshot()
            guard !urls.isEmpty else { return }
            Task { @MainActor in
                manager.stageFiles(urls)
            }
        }
        return true
    }

}

private enum ConverterDropURLParser {
    static func extractURL(from item: NSSecureCoding?) -> URL? {
        if let url = item as? URL {
            return url
        }
        if let nsURL = item as? NSURL {
            return nsURL as URL
        }
        if let data = item as? Data,
           let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            if let url = URL(string: raw), url.isFileURL {
                return url
            }
            return URL(fileURLWithPath: raw)
        }
        if let string = item as? String, !string.isEmpty {
            if let url = URL(string: string), url.isFileURL {
                return url
            }
            return URL(fileURLWithPath: string)
        }
        return nil
    }
}

private final class ConverterURLCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []

    func append(_ url: URL) {
        lock.lock()
        urls.append(url)
        lock.unlock()
    }

    func snapshot() -> [URL] {
        lock.lock()
        defer { lock.unlock() }
        return urls
    }
}
