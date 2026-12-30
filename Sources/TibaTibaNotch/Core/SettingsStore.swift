import Combine
import Foundation
import ServiceManagement

@MainActor
public final class SettingsStore: ObservableObject {
    public static let storageKey = "com.tibatibangoding.tibatibanotch.settings.v1"
    public static let launchAgentLabel = "com.tibatibangoding.tibatibanotch"

    @Published public var settings: AppSettings {
        didSet {
            guard isInitialized, settings != oldValue else { return }
            isDirty = true
            if debounceInterval <= 0 {
                flush()
            } else {
                scheduleDebouncedPersist()
            }
        }
    }

    private let userDefaults: UserDefaults
    private let encoder = JSONEncoder()
    private let debounceInterval: TimeInterval
    private var pendingPersistTask: Task<Void, Never>?
    private var isDirty = false
    private var isInitialized = false

    public init(userDefaults: UserDefaults = .standard, debounceInterval: TimeInterval? = nil) {
        self.userDefaults = userDefaults
        let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        self.debounceInterval = debounceInterval ?? (isRunningTests ? 0 : 0.25)
        self.settings = Self.load(from: userDefaults)
        self.isInitialized = true
    }

    public func resetToDefaults() {
        settings = .default
        flush()
    }

    public func flush() {
        pendingPersistTask?.cancel()
        pendingPersistTask = nil
        guard isDirty else { return }
        persist()
        isDirty = false
    }

    public func isAgentEnabled(_ agent: AgentKind) -> Bool {
        settings.enabledAgents[agent] ?? true
    }

    public func applyLaunchAtLogin(_ enabled: Bool) {
        if #available(macOS 13.0, *) {
            let service = SMAppService.mainApp
            do {
                if enabled {
                    if service.status != .enabled {
                        try service.register()
                    }
                } else {
                    if service.status == .enabled || service.status == .requiresApproval {
                        try service.unregister()
                    }
                }
            } catch {
                // Keep UI preference consistent while avoiding crashes in unsigned dev builds.
                NSLog("[SettingsStore] SMAppService update failed: %@", error.localizedDescription)
            }
        } else {
            applyLegacyLaunchAgent(enabled)
        }
    }

    private func applyLegacyLaunchAgent(_ enabled: Bool) {
        let fileManager = FileManager.default
        let launchAgentsURL = fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("LaunchAgents", isDirectory: true)
        let plistURL = launchAgentsURL
            .appendingPathComponent("\(Self.launchAgentLabel).plist", isDirectory: false)

        if enabled {
            do {
                try fileManager.createDirectory(
                    at: launchAgentsURL,
                    withIntermediateDirectories: true,
                    attributes: nil
                )

                let executablePath: String
                if let bundleExec = Bundle.main.executablePath {
                    executablePath = bundleExec
                } else {
                    executablePath = Bundle.main.bundleURL
                        .appendingPathComponent("Contents/MacOS/Tiba Tiba Notch")
                        .path
                }

                let plistDict: [String: Any] = [
                    "Label": Self.launchAgentLabel,
                    "ProgramArguments": [executablePath],
                    "RunAtLoad": true,
                    "KeepAlive": false
                ]

                let data = try PropertyListSerialization.data(
                    fromPropertyList: plistDict,
                    format: .xml,
                    options: 0
                )
                try data.write(to: plistURL, options: .atomic)
            } catch {
                NSLog("[SettingsStore] Failed to write LaunchAgent plist: %@", error.localizedDescription)
            }
        } else {
            if fileManager.fileExists(atPath: plistURL.path) {
                do {
                    try fileManager.removeItem(at: plistURL)
                } catch {
                    NSLog("[SettingsStore] Failed to remove LaunchAgent plist: %@", error.localizedDescription)
                }
            }
        }
    }

    private func scheduleDebouncedPersist() {
        pendingPersistTask?.cancel()
        let delayNanos = UInt64(max(0, debounceInterval) * 1_000_000_000)
        pendingPersistTask = Task { @MainActor [weak self] in
            if delayNanos > 0 {
                try? await Task.sleep(nanoseconds: delayNanos)
            }
            guard !Task.isCancelled, let self = self else { return }
            self.flush()
        }
    }

    private func persist() {
        guard let data = try? encoder.encode(settings) else { return }
        userDefaults.set(data, forKey: Self.storageKey)
    }

    private static func load(from userDefaults: UserDefaults) -> AppSettings {
        guard let data = userDefaults.data(forKey: storageKey) else {
            return .default
        }
        let decoder = JSONDecoder()
        return (try? decoder.decode(AppSettings.self, from: data)) ?? .default
    }
}
