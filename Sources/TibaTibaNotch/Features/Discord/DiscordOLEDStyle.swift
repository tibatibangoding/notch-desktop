import Foundation

public struct DiscordWebActiveLocation: Sendable, Equatable {
    public let guildId: String?
    public let channelId: String?
    public let serverName: String?
    public let channelName: String?
    public let deepLinkURL: URL?

    public init(
        guildId: String?,
        channelId: String?,
        serverName: String?,
        channelName: String?,
        deepLinkURL: URL?
    ) {
        self.guildId = guildId
        self.channelId = channelId
        self.serverName = serverName
        self.channelName = channelName
        self.deepLinkURL = deepLinkURL
    }

    public static let empty = DiscordWebActiveLocation(
        guildId: nil,
        channelId: nil,
        serverName: nil,
        channelName: nil,
        deepLinkURL: nil
    )

    public var hasDisplayLabel: Bool {
        serverName != nil || channelName != nil
    }

    public var tooltipText: String {
        if let server = serverName, let channel = channelName {
            return "Open \(server) (\(channel)) in Discord Desktop"
        } else if let server = serverName {
            return "Open \(server) in Discord Desktop"
        } else if let channel = channelName {
            return "Open \(channel) in Discord Desktop"
        } else {
            return "Open Discord Desktop"
        }
    }
}

public enum DiscordOLEDStyle: Sendable {
    public static let discordAppURL = URL(string: "https://discord.com/channels/@me")!

    public static let desktopUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Safari/605.1.15"

    public static let bridgeMessageHandlerName = "ttnDiscord"

    public static let defaultZoom: Double = 0.75
    public static let minZoom: Double = 0.65
    public static let maxZoom: Double = 1.05

    public static let oledCSS: String = """
    html:not(.theme-light),
    html:not(.theme-light) body,
    html:not(.theme-light) #app-mount {
        background-color: #000000 !important;
        color-scheme: dark !important;
    }

    :root:not(.theme-light), .theme-dark, .theme-darker, .theme-midnight {
        --background-primary: #000000 !important;
        --background-secondary: #08080A !important;
        --background-secondary-alt: #050507 !important;
        --background-tertiary: #000000 !important;
        --background-floating: #111115 !important;
        --bg-base-primary: #000000 !important;
        --bg-base-secondary: #08080A !important;
        --bg-base-tertiary: #000000 !important;
        --bg-overlay-app-frame: #000000 !important;
        --background-base-low: #08080A !important;
        --background-base-lower: #050507 !important;
        --background-base-lowest: #000000 !important;
        --background-surface-high: #121216 !important;
        --background-surface-higher: #18181D !important;
        --background-surface-highest: #1E1E24 !important;
        --channeltextarea-background: #121216 !important;
        --chat-background-default: #000000 !important;
        --scrollbar-auto-track: transparent !important;
        --scrollbar-thin-track: transparent !important;
        --scrollbar-auto-thumb: rgba(255,255,255,0.16) !important;
        --scrollbar-thin-thumb: rgba(255,255,255,0.16) !important;
    }

    [aria-label="Download Apps"] {
        display: none !important;
    }

    [class*="folderButtonInner_"],
    [class*="folderButtonContent_"],
    [class*="folderIconWrapper_"],
    [class*="folderIcon_"],
    [class*="folderPreviewWrapper_"],
    [class*="folderPreview_"],
    [class*="folderPreviewGuildIcon_"] {
        position: static !important;
    }

    [class*="folderButtonContent_"] {
        transform: none !important;
        transition: none !important;
        will-change: auto !important;
    }

    [class*="folderGroup_"]:not([class*="isExpanded_"]) [class*="folderIconWrapper_"] {
        display: none !important;
    }

    [class*="folderGroup_"][class*="isExpanded_"] [class*="folderPreviewWrapper_"] {
        display: none !important;
    }

    [class*="acronym_"] {
        padding: 0 3px !important;
        font-size: 13px !important;
        box-sizing: border-box !important;
    }

    ::-webkit-scrollbar {
        width: 6px !important;
        height: 6px !important;
    }

    ::-webkit-scrollbar-track {
        background: transparent !important;
    }

    ::-webkit-scrollbar-thumb {
        background: rgba(255, 255, 255, 0.16) !important;
        border-radius: 3px !important;
    }

    ::-webkit-scrollbar-thumb:hover {
        background: rgba(255, 255, 255, 0.28) !important;
    }
    """

    public static let bridgeScript: String = {
        let cssLiteral = jsStringLiteral(oledCSS)
        let handlerName = jsStringLiteral(bridgeMessageHandlerName)
        return """
        (function() {
            const STYLE_ID = 'ttn-discord-oled';
            const CSS_TEXT = \(cssLiteral);
            const HANDLER_NAME = \(handlerName);

            function ensureOLEDStyle() {
                const head = document.head || document.documentElement;
                if (!head) return;
                let style = document.getElementById(STYLE_ID);
                if (!style) {
                    style = document.createElement('style');
                    style.id = STYLE_ID;
                    style.type = 'text/css';
                    style.textContent = CSS_TEXT;
                    head.appendChild(style);
                } else if (style.textContent !== CSS_TEXT) {
                    style.textContent = CSS_TEXT;
                }
            }

            if (window.__ttnDiscordBridgeInstalled) {
                ensureOLEDStyle();
                return;
            }
            window.__ttnDiscordBridgeInstalled = true;

            function postToNative(payload) {
                try {
                    const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers[HANDLER_NAME];
                    if (handler && typeof handler.postMessage === 'function') {
                        handler.postMessage(payload);
                    }
                } catch (_) {}
            }

            ensureOLEDStyle();

            window.__ttnTabVisible = true;
            window.__ttnSetTabVisible = function(v) {
                window.__ttnTabVisible = Boolean(v);
                if (v) {
                    attachTitleObserver();
                    syncUnreadState();
                }
            };

            let lastTitle = null;
            let lastHref = null;
            let lastInVoice = null;
            function detectInVoice() {
                return Boolean(
                    document.querySelector(
                        'button[aria-label="Disconnect"], button[aria-label="Putuskan"], button[aria-label*="Disconnect" i], [class*="rtcConnectionStatus_"]'
                    )
                );
            }
            function syncUnreadState() {
                ensureOLEDStyle();
                const currentTitle = document.title || '';
                const currentHref = location.href || '';
                const inVoice = detectInVoice();
                if (currentTitle !== lastTitle || currentHref !== lastHref || inVoice !== lastInVoice) {
                    lastTitle = currentTitle;
                    lastHref = currentHref;
                    lastInVoice = inVoice;
                    postToNative({
                        type: 'unread',
                        title: currentTitle,
                        url: currentHref,
                        inVoice: inVoice
                    });
                }
            }

            syncUnreadState();

            function scheduleNavigationSync() {
                syncUnreadState();
                setTimeout(syncUnreadState, 120);
            }

            try {
                if (window.history && typeof window.history.pushState === 'function') {
                    const origPushState = window.history.pushState;
                    window.history.pushState = function() {
                        const result = origPushState.apply(this, arguments);
                        scheduleNavigationSync();
                        return result;
                    };
                }
                if (window.history && typeof window.history.replaceState === 'function') {
                    const origReplaceState = window.history.replaceState;
                    window.history.replaceState = function() {
                        const result = origReplaceState.apply(this, arguments);
                        scheduleNavigationSync();
                        return result;
                    };
                }
                window.addEventListener('popstate', scheduleNavigationSync);
            } catch (_) {}

            let titleObserver = null;
            let observedTitleEl = null;
            function attachTitleObserver() {
                const titleEl = document.querySelector('title');
                if (!titleEl) return;
                if (titleObserver && observedTitleEl && observedTitleEl.isConnected && observedTitleEl === titleEl) {
                    return;
                }
                if (titleObserver) {
                    titleObserver.disconnect();
                    titleObserver = null;
                    observedTitleEl = null;
                }
                titleObserver = new MutationObserver(syncUnreadState);
                titleObserver.observe(titleEl, { childList: true, characterData: true, subtree: true });
                observedTitleEl = titleEl;
            }
            attachTitleObserver();

            if (document.head) {
                const headObserver = new MutationObserver(function() {
                    ensureOLEDStyle();
                    attachTitleObserver();
                    syncUnreadState();
                });
                headObserver.observe(document.head, { childList: true });
            }

            setInterval(function() {
                attachTitleObserver();
                if (!window.__ttnTabVisible && !lastInVoice) {
                    return;
                }
                syncUnreadState();
            }, 3000);

            function isEditableElement(el) {
                if (!el || el.nodeType !== 1) return false;
                const tag = el.tagName;
                if (tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT') return true;
                if (el.isContentEditable) return true;
                if (typeof el.closest === 'function' && el.closest('[contenteditable="true"], [role="textbox"]')) {
                    return true;
                }
                return false;
            }

            let blurTimer = null;
            let lastFocused = null;
            function emitFocus(focused) {
                if (focused === lastFocused) return;
                lastFocused = focused;
                postToNative({
                    type: 'inputFocus',
                    focused: Boolean(focused)
                });
            }

            document.addEventListener('focusin', function(event) {
                if (blurTimer) {
                    clearTimeout(blurTimer);
                    blurTimer = null;
                }
                emitFocus(isEditableElement(event.target));
            }, true);

            document.addEventListener('focusout', function() {
                if (blurTimer) {
                    clearTimeout(blurTimer);
                }
                blurTimer = setTimeout(function() {
                    blurTimer = null;
                    emitFocus(isEditableElement(document.activeElement));
                }, 150);
            }, true);

            window.__ttnRouteVoiceToDesktop = false;
            window.__ttnDesktopVoiceChannelIds = new Set();
            window.__ttnUpdateDesktopVoiceConfig = function(enabled, ids) {
                window.__ttnRouteVoiceToDesktop = Boolean(enabled);
                window.__ttnDesktopVoiceChannelIds = new Set(Array.isArray(ids) ? ids.map(String) : []);
            };

            function looksLikeVoiceChannel(el) {
                const aria = (el.getAttribute('aria-label') || '').toLowerCase();
                if (
                    aria.indexOf('(voice channel)') !== -1 ||
                    aria.indexOf('(stage channel)') !== -1 ||
                    aria.indexOf('voice channel') !== -1 ||
                    aria.indexOf('(saluran suara)') !== -1 ||
                    aria.indexOf('(saluran panggung)') !== -1
                ) {
                    return true;
                }
                const li = typeof el.closest === 'function' ? el.closest('li') : null;
                if (li && li.querySelector('[aria-label="Open Chat"], [aria-label="Buka Obrolan"]')) {
                    return true;
                }
                return false;
            }

            document.addEventListener('click', function(event) {
                if (!window.__ttnRouteVoiceToDesktop) return;
                if (event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;

                const rawTarget = event.target;
                const target = rawTarget && rawTarget.nodeType === 1 ? rawTarget : (rawTarget && rawTarget.parentElement);
                if (!target || typeof target.closest !== 'function') return;

                const el = target.closest('[data-list-item-id^="channels___"], a[href*="/channels/"]');
                if (!el) return;

                const innerBtn = target.closest('button, [role="button"]');
                if (innerBtn && innerBtn !== el && el.contains(innerBtn)) return;

                let channelId = '';
                let guildId = '';

                const href = el.getAttribute('href') || '';
                const hrefMatch = href.match(/\\/channels\\/([^/?#]+)\\/(\\d+)/);
                if (hrefMatch) {
                    guildId = hrefMatch[1];
                    channelId = hrefMatch[2];
                }

                if (!channelId) {
                    const listItemId = el.getAttribute('data-list-item-id') || '';
                    const itemMatch = listItemId.match(/^channels___(\\d+)$/);
                    if (itemMatch) {
                        channelId = itemMatch[1];
                    }
                }

                if (!guildId) {
                    const pathMatch = (location.pathname || '').match(/^\\/channels\\/([^/?#]+)/);
                    if (pathMatch) {
                        guildId = pathMatch[1];
                    }
                }

                if (!channelId || guildId === '@me') return;

                const isVoice = (window.__ttnDesktopVoiceChannelIds && window.__ttnDesktopVoiceChannelIds.has(channelId)) ||
                    looksLikeVoiceChannel(el);
                if (!isVoice) return;

                event.preventDefault();
                event.stopPropagation();
                event.stopImmediatePropagation();

                postToNative({
                    type: 'joinDesktopVoice',
                    guildId: guildId || '',
                    channelId: channelId
                });
            }, true);
        })();
        """
    }()

    public static func desktopVoiceConfigScript(enabled: Bool, voiceChannelIds: [String]) -> String {
        let filtered = Array(Set(
            voiceChannelIds
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { isAllASCIIDigits($0) }
        )).sorted()
        let idsJSON: String
        if let data = try? JSONSerialization.data(withJSONObject: filtered, options: []),
           let json = String(data: data, encoding: .utf8) {
            idsJSON = json
        } else {
            idsJSON = "[]"
        }
        return "window.__ttnUpdateDesktopVoiceConfig && window.__ttnUpdateDesktopVoiceConfig(\(enabled ? "true" : "false"), \(idsJSON));"
    }

    public static func parseUnreadFromTitle(_ title: String) -> (mentionCount: Int, hasUnread: Bool) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return (0, false)
        }

        if trimmed.hasPrefix("(") {
            let afterOpen = trimmed.dropFirst()
            if let closeIndex = afterOpen.firstIndex(of: ")") {
                var token = String(afterOpen[..<closeIndex]).trimmingCharacters(in: .whitespaces)
                if token.hasSuffix("+") {
                    token.removeLast()
                }
                if !token.isEmpty, let count = Int(token), count > 0 {
                    return (count, true)
                }
            }
        }

        if trimmed.hasPrefix("•") || trimmed.hasPrefix("●") {
            return (0, true)
        }

        return (0, false)
    }

    public static func desktopDeepLinkURL(from webURL: URL?) -> URL? {
        guard let route = extractChannelRoute(from: webURL) else {
            return nil
        }

        var path = "discord://discord.com/channels/\(route.guildId)"
        if let channelId = route.channelId {
            path += "/\(channelId)"
            if let messageId = route.messageId {
                path += "/\(messageId)"
            }
        }
        return URL(string: path)
    }

    public static func parseActiveLocation(title: String, url: URL?) -> DiscordWebActiveLocation {
        let route = extractChannelRoute(from: url)
        let deepLinkURL = desktopDeepLinkURL(from: url)

        let strippedTitle = stripUnreadPrefix(from: title)
        var segments = strippedTitle
            .components(separatedBy: " | ")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        if let first = segments.first, first.caseInsensitiveCompare("Discord") == .orderedSame {
            segments.removeFirst()
        }

        let serverName: String?
        let channelName: String?

        if segments.count >= 2 {
            serverName = segments.last
            channelName = segments.dropLast().joined(separator: " | ")
        } else if segments.count == 1 {
            if let guildId = route?.guildId, guildId != "@me" {
                serverName = segments[0]
                channelName = nil
            } else {
                serverName = nil
                channelName = segments[0]
            }
        } else {
            serverName = nil
            channelName = nil
        }

        return DiscordWebActiveLocation(
            guildId: route?.guildId,
            channelId: route?.channelId,
            serverName: serverName,
            channelName: channelName,
            deepLinkURL: deepLinkURL
        )
    }

    private static let desktopWebDomains: [String] = [
        "discord.com",
        "discordapp.com"
    ]

    private static func extractChannelRoute(
        from webURL: URL?
    ) -> (guildId: String, channelId: String?, messageId: String?)? {
        guard let webURL = webURL,
              let scheme = webURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = webURL.host?.lowercased(),
              !host.isEmpty else {
            return nil
        }

        if matchesDomain(host, in: externalDiscordDomains) {
            return nil
        }
        guard matchesDomain(host, in: desktopWebDomains) else {
            return nil
        }

        let components = webURL.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        guard components.count >= 2, components[0] == "channels" else {
            return nil
        }

        let guildId = components[1]
        if guildId == "@me" {
            if components.count == 2 {
                return ("@me", nil, nil)
            } else if components.count == 3, isAllASCIIDigits(components[2]) {
                return ("@me", components[2], nil)
            } else if components.count == 4, isAllASCIIDigits(components[2]), isAllASCIIDigits(components[3]) {
                return ("@me", components[2], components[3])
            } else {
                return nil
            }
        }

        guard isAllASCIIDigits(guildId) else {
            return nil
        }

        switch components.count {
        case 2:
            return (guildId, nil, nil)
        case 3:
            guard isAllASCIIDigits(components[2]) else { return nil }
            return (guildId, components[2], nil)
        case 4:
            guard isAllASCIIDigits(components[2]), isAllASCIIDigits(components[3]) else { return nil }
            return (guildId, components[2], components[3])
        default:
            return nil
        }
    }

    private static func stripUnreadPrefix(from title: String) -> String {
        var working = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !working.isEmpty else {
            return ""
        }

        if working.hasPrefix("(") {
            let afterOpen = working.dropFirst()
            if let closeIndex = afterOpen.firstIndex(of: ")") {
                var token = String(afterOpen[..<closeIndex]).trimmingCharacters(in: .whitespaces)
                if token.hasSuffix("+") {
                    token.removeLast()
                }
                if !token.isEmpty, isAllASCIIDigits(token) {
                    working = String(afterOpen[afterOpen.index(after: closeIndex)...])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        } else if working.hasPrefix("•") || working.hasPrefix("●") {
            working = String(working.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return working
    }

    private static func isAllASCIIDigits(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { $0 >= 48 && $0 <= 57 }
    }

    public static func shouldGrantMediaCapture(forHost host: String) -> Bool {
        let normalized = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else {
            return false
        }
        if matchesDomain(normalized, in: externalDiscordDomains) {
            return false
        }
        return matchesDomain(normalized, in: desktopWebDomains)
    }

    public static func shouldOpenExternally(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return false
        }

        guard let host = url.host?.lowercased(), !host.isEmpty else {
            return false
        }

        if matchesDomain(host, in: externalDiscordDomains) {
            return true
        }

        if matchesDomain(host, in: internalAllowedDomains) {
            return false
        }

        return true
    }

    public static func clampedZoom(_ value: Double) -> Double {
        guard value.isFinite else {
            return defaultZoom
        }
        return min(max(value, minZoom), maxZoom)
    }

    private static let externalDiscordDomains: [String] = [
        "cdn.discordapp.com",
        "media.discordapp.net"
    ]

    private static let internalAllowedDomains: [String] = [
        "discord.com",
        "discordapp.com",
        "discord.gg",
        "hcaptcha.com",
        "challenges.cloudflare.com",
        "accounts.google.com",
        "appleid.apple.com"
    ]

    private static func matchesDomain(_ host: String, in domains: [String]) -> Bool {
        for domain in domains {
            if host == domain || host.hasSuffix(".\(domain)") {
                return true
            }
        }
        return false
    }

    private static func jsStringLiteral(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value], options: []),
              let json = String(data: data, encoding: .utf8),
              json.count >= 2 else {
            return "\"\""
        }
        return String(json.dropFirst().dropLast())
    }
}
