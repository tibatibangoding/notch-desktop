import AppKit
import AVFoundation
import Combine
import Foundation
import WebKit

private final class NotchDiscordWKWebView: WKWebView {
    var onReloadShortcut: (() -> Void)?
    var onZoomInShortcut: (() -> Void)?
    var onZoomOutShortcut: (() -> Void)?
    var onZoomResetShortcut: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        if let window = self.window {
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(self)
        }
        super.mouseDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard flags.contains(.command),
              !flags.contains(.option),
              !flags.contains(.control),
              let chars = event.charactersIgnoringModifiers?.lowercased() else {
            return super.performKeyEquivalent(with: event)
        }

        let isFocusedInsideSelf: Bool = {
            guard let responder = window?.firstResponder else { return false }
            if responder === self { return true }
            if let responderView = responder as? NSView {
                return responderView.isDescendant(of: self)
            }
            return false
        }()

        guard window?.isKeyWindow == true && isFocusedInsideSelf else {
            return super.performKeyEquivalent(with: event)
        }

        let hasShift = flags.contains(.shift)

        switch chars {
        case "c" where !hasShift:
            return NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self)
        case "v" where !hasShift:
            return NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self)
        case "x" where !hasShift:
            return NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self)
        case "a" where !hasShift:
            return NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: self)
        case "z":
            let selector = hasShift ? Selector(("redo:")) : Selector(("undo:"))
            return NSApp.sendAction(selector, to: nil, from: self)
        case "r" where !hasShift:
            onReloadShortcut?()
            return true
        case "=", "+":
            onZoomInShortcut?()
            return true
        case "-" where !hasShift:
            onZoomOutShortcut?()
            return true
        case "0" where !hasShift:
            onZoomResetShortcut?()
            return true
        default:
            return super.performKeyEquivalent(with: event)
        }
    }
}

private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var owner: DiscordWebViewManager?

    init(owner: DiscordWebViewManager) {
        self.owner = owner
        super.init()
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        let name = message.name
        let body = message.body
        owner?.handleScriptMessage(name: name, body: body)
    }
}

@MainActor
public final class DiscordWebViewManager: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    public nonisolated static let microphoneSettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!

    @Published public private(set) var isLoading: Bool = false
    @Published public private(set) var hasLoadedOnce: Bool = false
    @Published public private(set) var isSuspended: Bool = false
    @Published public private(set) var isWebViewActive: Bool = false
    @Published public private(set) var isInWebVoiceCall: Bool = false
    @Published public private(set) var isRoutingVoiceToDesktop: Bool = false
    @Published public private(set) var microphoneAuthorizationStatus: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    internal var currentURL: URL? = nil
    internal var pageTitle: String = ""
    @Published public private(set) var activeLocation: DiscordWebActiveLocation = .empty
    @Published public private(set) var loadError: String? = nil
    @Published public private(set) var zoomLevel: Double

    public private(set) var webView: WKWebView? = nil

    private let appState: AppState
    private let settingsStore: SettingsStore
    private var lastVisitedURL: URL = DiscordOLEDStyle.discordAppURL
    private var isTabVisible: Bool = false
    private var isClearingSession: Bool = false
    private var idleSuspendTask: Task<Void, Never>? = nil
    private var lastIdleSuspendMinutes: Int
    private var settingsCancellable: AnyCancellable? = nil
    private weak var rpcManager: DiscordRPCManager? = nil
    private var desktopVoiceCancellables: Set<AnyCancellable> = []
    private var desktopVoiceSyncTask: Task<Void, Never>? = nil
    private var lastPushedVoiceChannelIds: [String] = []
    private var webContentCrashTimestamps: [Date] = []

    private static let migratedZoom75Key = "TibaTibaNotch.MigratedDiscordZoom75.v3"
    private static let maxWebContentCrashes = 3
    private static let webContentCrashWindowSeconds: TimeInterval = 30.0

    private static var isRunningInTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    public init(appState: AppState, settingsStore: SettingsStore) {
        self.appState = appState
        self.settingsStore = settingsStore
        if !Self.isRunningInTests && !UserDefaults.standard.bool(forKey: Self.migratedZoom75Key) {
            UserDefaults.standard.set(true, forKey: Self.migratedZoom75Key)
            settingsStore.settings.discordWebZoom = DiscordOLEDStyle.defaultZoom
        }
        self.zoomLevel = DiscordOLEDStyle.clampedZoom(settingsStore.settings.discordWebZoom)
        self.lastIdleSuspendMinutes = settingsStore.settings.discordIdleSuspendMinutes
        super.init()

        self.settingsCancellable = settingsStore.$settings
            .receive(on: RunLoop.main)
            .sink { [weak self] updated in
                guard let self = self else { return }
                let clamped = DiscordOLEDStyle.clampedZoom(updated.discordWebZoom)
                if abs(self.zoomLevel - clamped) > 0.0001 {
                    self.zoomLevel = clamped
                    self.applyZoomToWebView()
                }
                if updated.discordIdleSuspendMinutes != self.lastIdleSuspendMinutes {
                    self.lastIdleSuspendMinutes = updated.discordIdleSuspendMinutes
                    if updated.discordIdleSuspendMinutes <= 0 {
                        self.idleSuspendTask?.cancel()
                        self.idleSuspendTask = nil
                    } else if !self.isTabVisible {
                        self.scheduleIdleSuspensionIfNeeded()
                    }
                }
            }
    }

    // MARK: - Desktop Voice RPC Routing

    public func attachDesktopVoiceRPC(_ rpcManager: DiscordRPCManager) {
        self.rpcManager = rpcManager
        desktopVoiceCancellables.removeAll()

        Publishers.CombineLatest3(
            rpcManager.$connectionState.removeDuplicates(),
            settingsStore.$settings.map(\.discordRouteVoiceToDesktop).removeDuplicates(),
            $activeLocation.map(\.guildId).removeDuplicates()
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _, _, _ in
            self?.syncDesktopVoiceRouting()
        }
        .store(in: &desktopVoiceCancellables)

        syncDesktopVoiceRouting()
    }

    private func syncDesktopVoiceRouting() {
        let enabled = settingsStore.settings.discordRouteVoiceToDesktop && (rpcManager?.connectionState == .connected)
        isRoutingVoiceToDesktop = enabled
        desktopVoiceSyncTask?.cancel()
        desktopVoiceSyncTask = nil

        guard enabled else {
            lastPushedVoiceChannelIds = []
            pushDesktopVoiceConfigToWebView()
            return
        }

        lastPushedVoiceChannelIds = []
        pushDesktopVoiceConfigToWebView()

        guard let guildId = activeLocation.guildId,
              !guildId.isEmpty,
              guildId != "@me",
              let rpc = rpcManager else {
            return
        }

        desktopVoiceSyncTask = Task { @MainActor [weak self, weak rpc] in
            guard let rpc = rpc else { return }
            let ids = await rpc.fetchVoiceChannelIds(forGuildId: guildId)
            guard !Task.isCancelled,
                  let self = self,
                  self.isRoutingVoiceToDesktop,
                  self.activeLocation.guildId == guildId else {
                return
            }
            self.lastPushedVoiceChannelIds = ids.sorted()
            self.pushDesktopVoiceConfigToWebView()
        }
    }

    private func pushDesktopVoiceConfigToWebView() {
        let script = DiscordOLEDStyle.desktopVoiceConfigScript(
            enabled: isRoutingVoiceToDesktop,
            voiceChannelIds: lastPushedVoiceChannelIds
        )
        webView?.evaluateJavaScript(script, completionHandler: nil)
    }

    private func pushTabVisibilityToWebView() {
        let visibleLiteral = isTabVisible ? "true" : "false"
        webView?.evaluateJavaScript(
            "window.__ttnSetTabVisible && window.__ttnSetTabVisible(\(visibleLiteral));",
            completionHandler: nil
        )
    }

    // MARK: - Visibility & Lifecycle

    public func setTabVisible(_ visible: Bool) {
        isTabVisible = visible
        if visible {
            idleSuspendTask?.cancel()
            idleSuspendTask = nil
            ensureWebViewLoaded()
            pushTabVisibilityToWebView()
        } else {
            pushTabVisibilityToWebView()
            if appState.isTextInputActive {
                appState.isTextInputActive = false
            }
            scheduleIdleSuspensionIfNeeded()
        }
    }

    private func scheduleIdleSuspensionIfNeeded() {
        idleSuspendTask?.cancel()
        idleSuspendTask = nil

        guard webView != nil, !isInWebVoiceCall else { return }
        let minutes = settingsStore.settings.discordIdleSuspendMinutes
        guard minutes > 0 else { return }

        let delayNanoseconds = UInt64(minutes) * 60 * 1_000_000_000
        idleSuspendTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delayNanoseconds)
            guard !Task.isCancelled, let self = self, !self.isTabVisible, !self.isInWebVoiceCall else { return }
            self.suspendNow()
        }
    }

    private func ensureWebViewLoaded() {
        guard !Self.isRunningInTests, !isClearingSession else { return }
        microphoneAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        if webView != nil {
            return
        }

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.mediaTypesRequiringUserActionForPlayback = []

        let userContentController = WKUserContentController()
        let userScript = WKUserScript(
            source: DiscordOLEDStyle.bridgeScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        )
        userContentController.addUserScript(userScript)
        userContentController.add(
            WeakScriptMessageHandler(owner: self),
            name: DiscordOLEDStyle.bridgeMessageHandlerName
        )
        config.userContentController = userContentController

        let created = NotchDiscordWKWebView(frame: .zero, configuration: config)
        created.customUserAgent = DiscordOLEDStyle.desktopUserAgent
        created.setValue(false, forKey: "drawsBackground")
        created.wantsLayer = true
        created.layer?.backgroundColor = NSColor.black.cgColor
        created.allowsMagnification = false
        created.allowsBackForwardNavigationGestures = true
        created.pageZoom = zoomLevel
        created.navigationDelegate = self
        created.uiDelegate = self
        created.onReloadShortcut = { [weak self] in
            self?.reload()
        }
        created.onZoomInShortcut = { [weak self] in
            self?.zoomIn()
        }
        created.onZoomOutShortcut = { [weak self] in
            self?.zoomOut()
        }
        created.onZoomResetShortcut = { [weak self] in
            self?.resetZoom()
        }

        webView = created
        isSuspended = false
        isWebViewActive = true
        isLoading = true
        loadError = nil
        created.load(URLRequest(url: lastVisitedURL))
    }

    // MARK: - Actions

    public func reload() {
        guard !Self.isRunningInTests else { return }
        loadError = nil
        if let wv = webView {
            isLoading = true
            if wv.url != nil {
                wv.reload()
            } else {
                wv.load(URLRequest(url: lastVisitedURL))
            }
        } else {
            ensureWebViewLoaded()
        }
    }

    public func openActiveLocationInDiscordDesktop(fallback: () -> Void) {
        let deepLink = activeLocation.deepLinkURL
            ?? DiscordOLEDStyle.desktopDeepLinkURL(from: currentURL ?? lastVisitedURL)
        if let deepLink = deepLink,
           NSWorkspace.shared.urlForApplication(toOpen: deepLink) != nil {
            NSWorkspace.shared.open(deepLink)
        } else {
            fallback()
        }
        appState.collapse()
    }

    public func zoomIn() {
        setZoom(zoomLevel + 0.05)
    }

    public func zoomOut() {
        setZoom(zoomLevel - 0.05)
    }

    public func resetZoom() {
        setZoom(DiscordOLEDStyle.defaultZoom)
    }

    private func applyZoomToWebView() {
        webView?.pageZoom = zoomLevel
    }

    public func setZoom(_ value: Double) {
        let clamped = DiscordOLEDStyle.clampedZoom(value)
        let rounded = (clamped * 100).rounded() / 100
        zoomLevel = rounded
        applyZoomToWebView()
        if abs(settingsStore.settings.discordWebZoom - rounded) > 0.0001 {
            settingsStore.settings.discordWebZoom = rounded
        }
    }

    public func refreshMicrophoneAuthorizationStatus() {
        microphoneAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    }

    public func requestMicrophonePermission() {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        switch status {
        case .notDetermined:
            Task { @MainActor [weak self] in
                _ = await Self.ensureAVCaptureAccess(for: .audio)
                self?.refreshMicrophoneAuthorizationStatus()
                if self?.microphoneAuthorizationStatus == .authorized, self?.webView != nil {
                    self?.reload()
                }
            }
        case .denied, .restricted:
            NSWorkspace.shared.open(Self.microphoneSettingsURL)
        case .authorized:
            refreshMicrophoneAuthorizationStatus()
        @unknown default:
            refreshMicrophoneAuthorizationStatus()
        }
    }

    private nonisolated static func ensureAVCaptureAccess(for mediaType: AVMediaType) async -> Bool {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return false
        }
        switch AVCaptureDevice.authorizationStatus(for: mediaType) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: mediaType)
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    private func detachWebView() {
        if let wv = webView {
            wv.stopLoading()
            wv.navigationDelegate = nil
            wv.uiDelegate = nil
            wv.configuration.userContentController.removeScriptMessageHandler(
                forName: DiscordOLEDStyle.bridgeMessageHandlerName
            )
            wv.removeFromSuperview()
        }
        webView = nil
        isWebViewActive = false
        isInWebVoiceCall = false
        isLoading = false
    }

    public func suspendNow() {
        idleSuspendTask?.cancel()
        idleSuspendTask = nil

        if let url = webView?.url, Self.isDiscordURL(url) {
            lastVisitedURL = url
        }

        detachWebView()
        if hasLoadedOnce {
            isSuspended = true
        }
        if appState.isTextInputActive {
            appState.isTextInputActive = false
        }
    }

    public func clearWebSession() {
        guard !Self.isRunningInTests, !isClearingSession else { return }
        isClearingSession = true

        idleSuspendTask?.cancel()
        idleSuspendTask = nil
        desktopVoiceSyncTask?.cancel()
        desktopVoiceSyncTask = nil
        detachWebView()

        lastVisitedURL = DiscordOLEDStyle.discordAppURL
        currentURL = nil
        pageTitle = ""
        hasLoadedOnce = false
        loadError = nil
        activeLocation = .empty
        if appState.discordMentionCount != 0 {
            appState.discordMentionCount = 0
        }
        if appState.discordUnreadCount != 0 {
            appState.discordUnreadCount = 0
        }
        isSuspended = false
        webContentCrashTimestamps.removeAll()
        if appState.isTextInputActive {
            appState.isTextInputActive = false
        }

        let store = WKWebsiteDataStore.default()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        store.fetchDataRecords(ofTypes: types) { [weak self] records in
            let discordRecords = records.filter {
                $0.displayName.lowercased().contains("discord")
            }
            store.removeData(ofTypes: types, for: discordRecords) { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    self.isClearingSession = false
                    self.currentURL = nil
                    self.pageTitle = ""
                    self.activeLocation = .empty
                    if self.isTabVisible {
                        self.ensureWebViewLoaded()
                    }
                }
            }
        }
    }

    public func teardown() {
        idleSuspendTask?.cancel()
        idleSuspendTask = nil
        desktopVoiceSyncTask?.cancel()
        desktopVoiceSyncTask = nil
        desktopVoiceCancellables.removeAll()
        settingsCancellable?.cancel()
        settingsCancellable = nil
        isTabVisible = false
        isClearingSession = false

        detachWebView()
        if appState.isTextInputActive {
            appState.isTextInputActive = false
        }
    }

    // MARK: - JS Bridge Handling

    fileprivate func handleScriptMessage(name: String, body: Any) {
        guard name == DiscordOLEDStyle.bridgeMessageHandlerName,
              let dict = body as? [String: Any],
              let type = dict["type"] as? String else {
            return
        }

        switch type {
        case "unread":
            let title = (dict["title"] as? String) ?? ""
            let urlString = (dict["url"] as? String) ?? ""
            let inVoice = (dict["inVoice"] as? Bool) ?? false
            let parsedURL = URL(string: urlString).flatMap { Self.isDiscordURL($0) ? $0 : nil }
            if let url = parsedURL {
                lastVisitedURL = url
                currentURL = url
            }
            pageTitle = title
            let parsed = DiscordOLEDStyle.parseUnreadFromTitle(title)
            let newMentionCount = parsed.mentionCount
            if appState.discordMentionCount != newMentionCount {
                appState.discordMentionCount = newMentionCount
            }
            let newUnreadCount = parsed.hasUnread ? max(parsed.mentionCount, 1) : 0
            if appState.discordUnreadCount != newUnreadCount {
                appState.discordUnreadCount = newUnreadCount
            }
            activeLocation = DiscordOLEDStyle.parseActiveLocation(
                title: title,
                url: parsedURL ?? currentURL ?? lastVisitedURL
            )
            if inVoice != isInWebVoiceCall {
                isInWebVoiceCall = inVoice
                if inVoice {
                    idleSuspendTask?.cancel()
                    idleSuspendTask = nil
                } else if !isTabVisible {
                    scheduleIdleSuspensionIfNeeded()
                }
            }

        case "inputFocus":
            let focused = (dict["focused"] as? Bool) ?? false
            if isTabVisible && appState.notchState == .expandedDiscord {
                appState.isTextInputActive = focused
            }

        case "joinDesktopVoice":
            let channelId = (dict["channelId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !channelId.isEmpty,
                  isRoutingVoiceToDesktop,
                  let rpc = rpcManager,
                  rpc.connectionState == .connected else {
                return
            }
            rpc.joinVoiceChannel(id: channelId)

        default:
            break
        }
    }

    private static func isDiscordURL(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "discord.com" || host.hasSuffix(".discord.com")
    }

    // MARK: - WKNavigationDelegate

    public func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
        loadError = nil
        if let url = webView.url, Self.isDiscordURL(url) {
            currentURL = url
            lastVisitedURL = url
            activeLocation = DiscordOLEDStyle.parseActiveLocation(
                title: webView.title ?? pageTitle,
                url: url
            )
        }
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        hasLoadedOnce = true
        loadError = nil
        webContentCrashTimestamps.removeAll()
        if let url = webView.url, Self.isDiscordURL(url) {
            currentURL = url
            lastVisitedURL = url
        }
        activeLocation = DiscordOLEDStyle.parseActiveLocation(
            title: webView.title ?? pageTitle,
            url: currentURL ?? lastVisitedURL
        )
        webView.pageZoom = zoomLevel
        webView.evaluateJavaScript(DiscordOLEDStyle.bridgeScript, completionHandler: nil)
        applyZoomToWebView()
        pushDesktopVoiceConfigToWebView()
        pushTabVisibilityToWebView()
    }

    public func webView(
        _ webView: WKWebView,
        didFail navigation: WKNavigation!,
        withError error: Error
    ) {
        handleNavigationError(error)
    }

    public func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        handleNavigationError(error)
    }

    private func handleNavigationError(_ error: Error) {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return
        }
        isLoading = false
        loadError = error.localizedDescription
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        let now = Date()
        webContentCrashTimestamps.removeAll { now.timeIntervalSince($0) > Self.webContentCrashWindowSeconds }
        webContentCrashTimestamps.append(now)

        if webContentCrashTimestamps.count > Self.maxWebContentCrashes {
            isLoading = false
            loadError = "Discord Web stopped unexpectedly multiple times. Click Retry to reload."
            return
        }

        isLoading = true
        loadError = nil
        webView.load(URLRequest(url: lastVisitedURL))
    }

    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        if navigationAction.navigationType == .linkActivated,
           let url = navigationAction.request.url,
           DiscordOLEDStyle.shouldOpenExternally(url) {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    // MARK: - WKUIDelegate

    public func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url,
           let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            if DiscordOLEDStyle.shouldOpenExternally(url) {
                NSWorkspace.shared.open(url)
            } else {
                webView.load(URLRequest(url: url))
            }
        }
        return nil
    }

    public func webView(
        _ webView: WKWebView,
        runOpenPanelWith parameters: WKOpenPanelParameters,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void
    ) {
        appState.isTextInputActive = true

        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.canChooseFiles = true
        panel.level = .floating

        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self] response in
            let selectedURLs: [URL]? = (response == .OK) ? panel.urls : nil
            Task { @MainActor [weak self] in
                completionHandler(selectedURLs)
                guard let self = self else { return }
                guard self.isTabVisible && self.appState.notchState == .expandedDiscord,
                      let wv = self.webView else {
                    self.appState.isTextInputActive = false
                    return
                }
                let js = """
                (function() {
                    var el = document.activeElement;
                    if (!el || el.nodeType !== 1) return false;
                    var tag = el.tagName;
                    if (tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT') return true;
                    if (el.isContentEditable) return true;
                    if (typeof el.closest === 'function' && el.closest('[contenteditable="true"], [role="textbox"]')) return true;
                    return false;
                })();
                """
                let result = try? await wv.evaluateJavaScript(js)
                guard !Task.isCancelled else { return }
                if self.isTabVisible && self.appState.notchState == .expandedDiscord {
                    self.appState.isTextInputActive = (result as? Bool) ?? false
                } else {
                    self.appState.isTextInputActive = false
                }
            }
        }
    }

    public func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void
    ) {
        guard origin.protocol.lowercased() == "https",
              DiscordOLEDStyle.shouldGrantMediaCapture(forHost: origin.host) else {
            decisionHandler(.deny)
            return
        }

        let needsAudio = (type == .microphone || type == .cameraAndMicrophone)
        let needsVideo = (type == .camera || type == .cameraAndMicrophone)

        Task { @MainActor [weak self] in
            var granted = true
            if needsAudio {
                let audioGranted = await Self.ensureAVCaptureAccess(for: .audio)
                granted = granted && audioGranted
            }
            if granted && needsVideo {
                let videoGranted = await Self.ensureAVCaptureAccess(for: .video)
                granted = granted && videoGranted
            }
            self?.refreshMicrophoneAuthorizationStatus()
            decisionHandler(granted ? .grant : .deny)
        }
    }
}
