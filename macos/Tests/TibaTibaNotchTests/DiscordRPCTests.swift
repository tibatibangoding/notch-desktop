import AppKit
import Foundation
import XCTest
@testable import TibaTibaNotch

final class DiscordRPCTests: XCTestCase {
    func testIPCFrameEncodeDecodeRoundTrip() throws {
        let handshakeObject: [String: Any] = [
            "v": 1,
            "client_id": "123456789012345678"
        ]
        let handshakeData = try DiscordRPCClient.encodeFrame(
            opcode: .handshake,
            jsonObject: handshakeObject
        )

        // Verify 8-byte little-endian header.
        XCTAssertGreaterThan(handshakeData.count, 8)
        XCTAssertEqual(readUInt32LE(handshakeData, offset: 0), DiscordIPCOpcode.handshake.rawValue)
        XCTAssertEqual(readUInt32LE(handshakeData, offset: 4), UInt32(handshakeData.count - 8))

        var buffer = handshakeData
        let decodedHandshake = try XCTUnwrap(DiscordRPCClient.decodeFrame(from: &buffer))
        XCTAssertEqual(decodedHandshake.opcode, .handshake)
        XCTAssertTrue(buffer.isEmpty)

        let decodedHandshakeJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: decodedHandshake.payload) as? [String: Any]
        )
        XCTAssertEqual(decodedHandshakeJSON["v"] as? Int, 1)
        XCTAssertEqual(decodedHandshakeJSON["client_id"] as? String, "123456789012345678")

        // Verify regular frame encode/decode.
        let frameObject: [String: Any] = [
            "cmd": "GET_VOICE_SETTINGS",
            "args": [String: Any](),
            "nonce": "abc-123"
        ]
        let frameData = try DiscordRPCClient.encodeFrame(opcode: .frame, jsonObject: frameObject)
        XCTAssertEqual(readUInt32LE(frameData, offset: 0), DiscordIPCOpcode.frame.rawValue)
        XCTAssertEqual(readUInt32LE(frameData, offset: 4), UInt32(frameData.count - 8))

        var frameBuffer = frameData
        let decodedFrame = try XCTUnwrap(DiscordRPCClient.decodeFrame(from: &frameBuffer))
        XCTAssertEqual(decodedFrame.opcode, .frame)
        XCTAssertTrue(frameBuffer.isEmpty)

        let decodedFrameJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: decodedFrame.payload) as? [String: Any]
        )
        XCTAssertEqual(decodedFrameJSON["cmd"] as? String, "GET_VOICE_SETTINGS")
        XCTAssertEqual(decodedFrameJSON["nonce"] as? String, "abc-123")
    }

    func testIPCFrameDecodeHandlesPartialAndMultiFrameBuffers() throws {
        let frame1 = try DiscordRPCClient.encodeFrame(
            opcode: .frame,
            jsonObject: ["cmd": "PING_ONE", "index": 1]
        )
        let frame2 = try DiscordRPCClient.encodeFrame(
            opcode: .pong,
            jsonObject: ["cmd": "PONG_TWO", "index": 2]
        )

        // Split frame1 across two chunks.
        let splitPoint = 5
        var partialBuffer = Data(frame1.prefix(splitPoint))
        XCTAssertNil(DiscordRPCClient.decodeFrame(from: &partialBuffer))
        XCTAssertEqual(partialBuffer.count, splitPoint)

        // Finish frame1 and append full frame2.
        partialBuffer.append(frame1.dropFirst(splitPoint))
        partialBuffer.append(frame2)

        let decoded1 = try XCTUnwrap(DiscordRPCClient.decodeFrame(from: &partialBuffer))
        XCTAssertEqual(decoded1.opcode, .frame)
        let json1 = try XCTUnwrap(JSONSerialization.jsonObject(with: decoded1.payload) as? [String: Any])
        XCTAssertEqual(json1["cmd"] as? String, "PING_ONE")
        XCTAssertEqual(json1["index"] as? Int, 1)

        let decoded2 = try XCTUnwrap(DiscordRPCClient.decodeFrame(from: &partialBuffer))
        XCTAssertEqual(decoded2.opcode, .pong)
        let json2 = try XCTUnwrap(JSONSerialization.jsonObject(with: decoded2.payload) as? [String: Any])
        XCTAssertEqual(json2["cmd"] as? String, "PONG_TWO")
        XCTAssertEqual(json2["index"] as? Int, 2)

        XCTAssertTrue(partialBuffer.isEmpty)
        XCTAssertNil(DiscordRPCClient.decodeFrame(from: &partialBuffer))
    }

    func testParseReadyUserAndVoiceSettingsAndSelectedChannel() throws {
        // READY user parsing (full frame envelope).
        let readyEnvelope: [String: Any] = [
            "cmd": "DISPATCH",
            "evt": "READY",
            "data": [
                "user": [
                    "id": "424242",
                    "username": "naufal",
                    "global_name": "Naufal Akbar",
                    "avatar": "hash_abc"
                ]
            ]
        ]
        let readyUser = try XCTUnwrap(DiscordRPCClient.parseReadyUser(from: readyEnvelope))
        XCTAssertEqual(
            readyUser,
            DiscordUserProfile(
                id: "424242",
                username: "naufal",
                displayName: "Naufal Akbar",
                avatarHash: "hash_abc"
            )
        )

        // Fallback to username when global_name is absent.
        let minimalUser = try XCTUnwrap(
            DiscordRPCClient.parseReadyUser(from: ["id": "99", "username": "botuser"])
        )
        XCTAssertEqual(minimalUser.displayName, "botuser")
        XCTAssertNil(minimalUser.avatarHash)

        // Voice settings parsing.
        let voiceSettingsJSON: [String: Any] = [
            "mute": true,
            "deaf": false,
            "input": ["volume": 85.5],
            "output": ["volume": 120]
        ]
        let parsedSettings = try XCTUnwrap(DiscordRPCClient.parseVoiceSettings(from: voiceSettingsJSON))
        XCTAssertTrue(parsedSettings.isMuted)
        XCTAssertFalse(parsedSettings.isDeafened)
        XCTAssertEqual(parsedSettings.inputVolume, 85.5, accuracy: 0.001)
        XCTAssertEqual(parsedSettings.outputVolume, 120.0, accuracy: 0.001)

        XCTAssertNil(DiscordRPCClient.parseVoiceSettings(from: [:]))

        // Selected voice channel parsing.
        let channelJSON: [String: Any] = [
            "id": "chan-1",
            "name": "Engineering Lounge",
            "guild_id": "guild-9",
            "guild_name": "TTN HQ",
            "voice_states": [
                [
                    "nick": "Alice (Dev)",
                    "mute": false,
                    "voice_state": [
                        "mute": false,
                        "deaf": false,
                        "self_mute": true,
                        "self_deaf": false
                    ],
                    "user": [
                        "id": "u1",
                        "username": "alice",
                        "global_name": "Alice"
                    ]
                ],
                [
                    "voice_state": [
                        "mute": true,
                        "deaf": true,
                        "self_mute": false,
                        "self_deaf": true
                    ],
                    "user": [
                        "id": "u2",
                        "username": "bob"
                    ]
                ]
            ]
        ]

        let voiceState = DiscordRPCClient.parseSelectedVoiceChannel(from: channelJSON)
        XCTAssertTrue(voiceState.isConnected)
        XCTAssertEqual(voiceState.channelId, "chan-1")
        XCTAssertEqual(voiceState.channelName, "Engineering Lounge")
        XCTAssertEqual(voiceState.guildId, "guild-9")
        XCTAssertEqual(voiceState.guildName, "TTN HQ")
        XCTAssertEqual(voiceState.participants.count, 2)
        XCTAssertEqual(
            voiceState.participants[0],
            DiscordVoiceParticipant(
                id: "u1",
                username: "alice",
                displayName: "Alice (Dev)",
                isMuted: false,
                isDeafened: false,
                isSelfMuted: true,
                isSelfDeafened: false
            )
        )
        XCTAssertEqual(
            voiceState.participants[1],
            DiscordVoiceParticipant(
                id: "u2",
                username: "bob",
                displayName: "bob",
                isMuted: true,
                isDeafened: true,
                isSelfMuted: false,
                isSelfDeafened: true
            )
        )

        // Empty channel dict maps to disconnected.
        XCTAssertEqual(DiscordRPCClient.parseSelectedVoiceChannel(from: [:]), .disconnected)
    }

    func testAuthorizeArgumentsOmitsRedirectURI() {
        let args = DiscordRPCManager.authorizeArguments(
            clientId: "123",
            scopes: DiscordRPCManager.oauthScopes
        )
        XCTAssertEqual(args["client_id"] as? String, "123")
        XCTAssertEqual(
            args["scopes"] as? [String],
            ["rpc", "rpc.voice.read", "rpc.voice.write"]
        )
        XCTAssertNil(args["redirect_uri"])
        XCTAssertFalse(args.keys.contains("redirect_uri"))
    }

    func testSelectVoiceChannelArgumentsIncludesForceForJoinAndNullForLeave() {
        let joinArgs = DiscordRPCManager.selectVoiceChannelArguments(channelId: "vc-123")
        XCTAssertEqual(joinArgs["channel_id"] as? String, "vc-123")
        XCTAssertEqual(joinArgs["force"] as? Bool, true)

        let joinNoForce = DiscordRPCManager.selectVoiceChannelArguments(channelId: "vc-123", force: false)
        XCTAssertEqual(joinNoForce["channel_id"] as? String, "vc-123")
        XCTAssertEqual(joinNoForce["force"] as? Bool, false)

        let leaveArgs = DiscordRPCManager.selectVoiceChannelArguments(channelId: nil)
        XCTAssertTrue(leaveArgs["channel_id"] is NSNull)
        XCTAssertNil(leaveArgs["force"])
    }

    func testParseAuthenticatedScopes() {
        let envelopeWithMessages: [String: Any] = [
            "cmd": "AUTHENTICATE",
            "data": [
                "scopes": ["rpc", " rpc.voice.read ", "", "   ", "messages.read"]
            ]
        ]
        XCTAssertEqual(
            DiscordRPCClient.parseAuthenticatedScopes(from: envelopeWithMessages),
            ["rpc", "rpc.voice.read", "messages.read"]
        )

        let voiceOnlyEnvelope: [String: Any] = [
            "scopes": ["rpc", "rpc.voice.read", "rpc.voice.write"]
        ]
        XCTAssertEqual(
            DiscordRPCClient.parseAuthenticatedScopes(from: voiceOnlyEnvelope),
            ["rpc", "rpc.voice.read", "rpc.voice.write"]
        )

        XCTAssertEqual(DiscordRPCClient.parseAuthenticatedScopes(from: [:]), [])
        XCTAssertEqual(DiscordRPCClient.parseAuthenticatedScopes(from: ["data": [:]]), [])
    }

    func testParseVoiceChannelIdsFiltersTypesAndDeduplicates() {
        let payload: [String: Any] = [
            "channels": [
                ["id": "txt-1", "type": 0],
                ["id": "vc-1", "type": 2],
                ["id": "cat-1", "type": 4],
                ["id": "stage-1", "type": 13],
                ["id": "thread-1", "type": 11],
                ["id": "vc-1", "type": 2],
                ["id": "  vc-2  ", "type": 2],
                ["id": "   ", "type": 2],
                ["id": "missing-type"],
                ["id": "ann-1", "type": 5]
            ]
        ]
        XCTAssertEqual(
            DiscordRPCClient.parseVoiceChannelIds(from: payload),
            ["vc-1", "stage-1", "vc-2"]
        )
        XCTAssertEqual(DiscordRPCClient.parseVoiceChannelIds(from: [:]), [])
    }

    @MainActor
    func testDiscordRPCManagerDisconnectPreservesWebUnreadAndMentionCounts() {
        let suiteName = "DiscordRPCTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settingsStore = SettingsStore(userDefaults: defaults)
        let appState = AppState()
        appState.discordUnreadCount = 7
        appState.discordMentionCount = 3

        let manager = DiscordRPCManager(appState: appState, settingsStore: settingsStore)
        manager.disconnect()

        XCTAssertEqual(appState.discordUnreadCount, 7)
        XCTAssertEqual(appState.discordMentionCount, 3)

        manager.clearCredentialsAndDisconnect()

        XCTAssertEqual(appState.discordUnreadCount, 7)
        XCTAssertEqual(appState.discordMentionCount, 3)

        manager.teardown()

        XCTAssertEqual(appState.discordUnreadCount, 7)
        XCTAssertEqual(appState.discordMentionCount, 3)
    }

    func testDiscordLogoVectorAssetLoadsFromAppBundle() throws {
        let image = try XCTUnwrap(NSImage(named: "DiscordLogo"))
        XCTAssertGreaterThan(image.size.width, 0)
        XCTAssertGreaterThan(image.size.height, 0)
    }

    func testDiscordOLEDStyleUnreadParsing() {
        let three = DiscordOLEDStyle.parseUnreadFromTitle("(3) Discord | #general")
        XCTAssertEqual(three.mentionCount, 3)
        XCTAssertTrue(three.hasUnread)

        let ninetyNinePlus = DiscordOLEDStyle.parseUnreadFromTitle("(99+) Discord")
        XCTAssertEqual(ninetyNinePlus.mentionCount, 99)
        XCTAssertTrue(ninetyNinePlus.hasUnread)

        let bullet = DiscordOLEDStyle.parseUnreadFromTitle("• Discord | #general")
        XCTAssertEqual(bullet.mentionCount, 0)
        XCTAssertTrue(bullet.hasUnread)

        let solidDot = DiscordOLEDStyle.parseUnreadFromTitle("● Discord")
        XCTAssertEqual(solidDot.mentionCount, 0)
        XCTAssertTrue(solidDot.hasUnread)

        let clean = DiscordOLEDStyle.parseUnreadFromTitle("Discord | #general")
        XCTAssertEqual(clean.mentionCount, 0)
        XCTAssertFalse(clean.hasUnread)

        let empty = DiscordOLEDStyle.parseUnreadFromTitle("")
        XCTAssertEqual(empty.mentionCount, 0)
        XCTAssertFalse(empty.hasUnread)
    }

    func testDiscordOLEDStyleExternalURLRouting() throws {
        let cases: [(String, Bool)] = [
            ("https://github.com/foo", true),
            ("https://cdn.discordapp.com/attachments/1/2/photo.png", true),
            ("https://media.discordapp.net/attachments/1/2/video.mp4", true),
            ("https://discord.com/channels/1/2", false),
            ("https://ptb.discord.com/login", false),
            ("https://hcaptcha.com/challenge", false),
            ("https://challenges.cloudflare.com/turnstile", false),
            ("https://accounts.google.com/o/oauth2/auth", false),
            ("about:blank", false),
            ("blob:https://discord.com/abc", false)
        ]

        for (raw, expectedExternal) in cases {
            let url = try XCTUnwrap(URL(string: raw), "Invalid URL: \(raw)")
            XCTAssertEqual(
                DiscordOLEDStyle.shouldOpenExternally(url),
                expectedExternal,
                "Unexpected shouldOpenExternally for \(raw)"
            )
        }
    }

    func testDiscordOLEDStyleZoomClampingAndScriptInvariants() {
        XCTAssertEqual(DiscordOLEDStyle.defaultZoom, 0.75, accuracy: 0.0001)
        XCTAssertEqual(DiscordOLEDStyle.clampedZoom(0.2), 0.65, accuracy: 0.0001)
        XCTAssertEqual(DiscordOLEDStyle.clampedZoom(1.0), 1.0, accuracy: 0.0001)
        XCTAssertEqual(DiscordOLEDStyle.clampedZoom(.nan), 0.75, accuracy: 0.0001)
        XCTAssertEqual(DiscordOLEDStyle.clampedZoom(2.0), 1.05, accuracy: 0.0001)

        XCTAssertTrue(DiscordOLEDStyle.oledCSS.contains("#000000"))
        XCTAssertTrue(DiscordOLEDStyle.oledCSS.contains(":root:not(.theme-light)"))
        XCTAssertTrue(DiscordOLEDStyle.oledCSS.contains("[class*=\"folderButtonInner_\"]"))
        XCTAssertTrue(DiscordOLEDStyle.oledCSS.contains("position: static !important;"))
        XCTAssertTrue(DiscordOLEDStyle.oledCSS.contains("[class*=\"folderPreviewGuildIcon_\"]"))
        XCTAssertTrue(DiscordOLEDStyle.oledCSS.contains("[class*=\"folderButtonContent_\"]"))
        XCTAssertTrue(DiscordOLEDStyle.oledCSS.contains("transform: none !important;"))
        XCTAssertTrue(
            DiscordOLEDStyle.oledCSS.contains(
                "[class*=\"folderGroup_\"]:not([class*=\"isExpanded_\"]) [class*=\"folderIconWrapper_\"]"
            )
        )
        XCTAssertTrue(
            DiscordOLEDStyle.oledCSS.contains(
                "[class*=\"folderGroup_\"][class*=\"isExpanded_\"] [class*=\"folderPreviewWrapper_\"]"
            )
        )
        XCTAssertTrue(DiscordOLEDStyle.oledCSS.contains("[class*=\"acronym_\"]"))
        XCTAssertFalse(
            DiscordOLEDStyle.oledCSS.contains("foreignObject"),
            "OLED CSS must not scale svg foreignObject children"
        )
        XCTAssertFalse(
            DiscordOLEDStyle.oledCSS.contains("--guildbar-avatar-size"),
            "OLED CSS must not override Visual Refresh --guildbar-avatar-size"
        )
        XCTAssertTrue(DiscordOLEDStyle.bridgeScript.contains("ttn-discord-oled"))
        XCTAssertTrue(DiscordOLEDStyle.bridgeScript.contains("window.__ttnDiscordBridgeInstalled"))
        XCTAssertTrue(DiscordOLEDStyle.bridgeScript.contains("ttnDiscord"))
        XCTAssertTrue(DiscordOLEDStyle.bridgeScript.contains("pushState"))
        XCTAssertTrue(DiscordOLEDStyle.bridgeScript.contains("popstate"))
        XCTAssertFalse(
            DiscordOLEDStyle.oledCSS.contains("#app-mount { display: none"),
            "OLED CSS must never hide #app-mount"
        )
        XCTAssertFalse(
            DiscordOLEDStyle.oledCSS.contains("#app-mount{display:none"),
            "OLED CSS must never hide #app-mount"
        )
    }

    func testDiscordOLEDStyleDesktopDeepLinkURL() throws {
        let validCases: [(String, String)] = [
            (
                "https://discord.com/channels/123456/789012",
                "discord://discord.com/channels/123456/789012"
            ),
            (
                "https://discord.com/channels/123456/789012/345678",
                "discord://discord.com/channels/123456/789012/345678"
            ),
            (
                "https://discord.com/channels/123456",
                "discord://discord.com/channels/123456"
            ),
            (
                "https://discord.com/channels/@me/987654",
                "discord://discord.com/channels/@me/987654"
            ),
            (
                "https://discord.com/channels/@me/987654/111222",
                "discord://discord.com/channels/@me/987654/111222"
            ),
            (
                "https://discord.com/channels/@me",
                "discord://discord.com/channels/@me"
            ),
            (
                "https://ptb.discord.com/channels/111/222",
                "discord://discord.com/channels/111/222"
            ),
            (
                "https://canary.discord.com/channels/@me/333",
                "discord://discord.com/channels/@me/333"
            ),
            (
                "https://discordapp.com/channels/444/555",
                "discord://discord.com/channels/444/555"
            )
        ]

        for (raw, expected) in validCases {
            let webURL = try XCTUnwrap(URL(string: raw), "Invalid URL: \(raw)")
            XCTAssertEqual(
                DiscordOLEDStyle.desktopDeepLinkURL(from: webURL)?.absoluteString,
                expected,
                "Unexpected desktopDeepLinkURL for \(raw)"
            )
        }

        let invalidCases: [String] = [
            "https://discord.com/login",
            "https://discord.com/register",
            "https://github.com/foo/bar",
            "https://cdn.discordapp.com/channels/123/456",
            "https://discord.com/channels/notdigits/456",
            "https://discord.com/channels/@me/notdigits",
            "https://discord.com/channels/@me/987654/notdigits",
            "ftp://discord.com/channels/123/456"
        ]

        for raw in invalidCases {
            let webURL = try XCTUnwrap(URL(string: raw), "Invalid URL: \(raw)")
            XCTAssertNil(
                DiscordOLEDStyle.desktopDeepLinkURL(from: webURL),
                "Expected nil desktopDeepLinkURL for \(raw)"
            )
        }

        XCTAssertNil(DiscordOLEDStyle.desktopDeepLinkURL(from: nil))
    }

    func testDiscordOLEDStyleParseActiveLocation() throws {
        // Server + channel
        let serverChannelURL = try XCTUnwrap(URL(string: "https://discord.com/channels/111/222"))
        let serverChannel = DiscordOLEDStyle.parseActiveLocation(
            title: "Discord | #general | VENTURO",
            url: serverChannelURL
        )
        XCTAssertEqual(serverChannel.guildId, "111")
        XCTAssertEqual(serverChannel.channelId, "222")
        XCTAssertEqual(serverChannel.serverName, "VENTURO")
        XCTAssertEqual(serverChannel.channelName, "#general")
        XCTAssertEqual(
            serverChannel.deepLinkURL?.absoluteString,
            "discord://discord.com/channels/111/222"
        )
        XCTAssertTrue(serverChannel.hasDisplayLabel)
        XCTAssertEqual(serverChannel.tooltipText, "Open VENTURO (#general) in Discord Desktop")

        // Unread prefix (3)
        let unreadCount = DiscordOLEDStyle.parseActiveLocation(
            title: "(3) Discord | #general | VENTURO",
            url: serverChannelURL
        )
        XCTAssertEqual(unreadCount.serverName, "VENTURO")
        XCTAssertEqual(unreadCount.channelName, "#general")

        // Unread prefix •
        let unreadBullet = DiscordOLEDStyle.parseActiveLocation(
            title: "• Discord | #general | VENTURO",
            url: serverChannelURL
        )
        XCTAssertEqual(unreadBullet.serverName, "VENTURO")
        XCTAssertEqual(unreadBullet.channelName, "#general")

        // Unread prefix ● and (99+)
        let unreadDot = DiscordOLEDStyle.parseActiveLocation(
            title: "● Discord | #general | VENTURO",
            url: serverChannelURL
        )
        XCTAssertEqual(unreadDot.serverName, "VENTURO")
        XCTAssertEqual(unreadDot.channelName, "#general")

        let unreadPlus = DiscordOLEDStyle.parseActiveLocation(
            title: "(99+) Discord | #general | VENTURO",
            url: serverChannelURL
        )
        XCTAssertEqual(unreadPlus.serverName, "VENTURO")
        XCTAssertEqual(unreadPlus.channelName, "#general")

        // Channel name containing raw pipe without surrounding spaces
        let pipedChannel = DiscordOLEDStyle.parseActiveLocation(
            title: "Discord | #💬|ngobrol | Mabar",
            url: try XCTUnwrap(URL(string: "https://discord.com/channels/333/444"))
        )
        XCTAssertEqual(pipedChannel.serverName, "Mabar")
        XCTAssertEqual(pipedChannel.channelName, "#💬|ngobrol")
        XCTAssertEqual(pipedChannel.tooltipText, "Open Mabar (#💬|ngobrol) in Discord Desktop")

        // Thread title
        let thread = DiscordOLEDStyle.parseActiveLocation(
            title: "Discord | Review Code Webhook🚣 | VENTURO",
            url: try XCTUnwrap(URL(string: "https://discord.com/channels/111/555"))
        )
        XCTAssertEqual(thread.serverName, "VENTURO")
        XCTAssertEqual(thread.channelName, "Review Code Webhook🚣")

        // Single-segment server root
        let serverOnly = DiscordOLEDStyle.parseActiveLocation(
            title: "Discord | VENTURO",
            url: try XCTUnwrap(URL(string: "https://discord.com/channels/111"))
        )
        XCTAssertEqual(serverOnly.guildId, "111")
        XCTAssertNil(serverOnly.channelId)
        XCTAssertEqual(serverOnly.serverName, "VENTURO")
        XCTAssertNil(serverOnly.channelName)
        XCTAssertEqual(serverOnly.tooltipText, "Open VENTURO in Discord Desktop")

        // DM
        let dm = DiscordOLEDStyle.parseActiveLocation(
            title: "Discord | @Naufal",
            url: try XCTUnwrap(URL(string: "https://discord.com/channels/@me/666"))
        )
        XCTAssertEqual(dm.guildId, "@me")
        XCTAssertEqual(dm.channelId, "666")
        XCTAssertNil(dm.serverName)
        XCTAssertEqual(dm.channelName, "@Naufal")
        XCTAssertEqual(
            dm.deepLinkURL?.absoluteString,
            "discord://discord.com/channels/@me/666"
        )
        XCTAssertEqual(dm.tooltipText, "Open @Naufal in Discord Desktop")

        // Friends (@me home)
        let friends = DiscordOLEDStyle.parseActiveLocation(
            title: "Discord | Friends",
            url: try XCTUnwrap(URL(string: "https://discord.com/channels/@me"))
        )
        XCTAssertEqual(friends.guildId, "@me")
        XCTAssertNil(friends.channelId)
        XCTAssertNil(friends.serverName)
        XCTAssertEqual(friends.channelName, "Friends")
        XCTAssertEqual(friends.deepLinkURL?.absoluteString, "discord://discord.com/channels/@me")

        // Login page
        let login = DiscordOLEDStyle.parseActiveLocation(
            title: "Discord",
            url: try XCTUnwrap(URL(string: "https://discord.com/login"))
        )
        XCTAssertNil(login.guildId)
        XCTAssertNil(login.channelId)
        XCTAssertNil(login.serverName)
        XCTAssertNil(login.channelName)
        XCTAssertNil(login.deepLinkURL)
        XCTAssertFalse(login.hasDisplayLabel)
        XCTAssertEqual(login.tooltipText, "Open Discord Desktop")
    }

    func testDiscordOLEDStyleShouldGrantMediaCapture() {
        XCTAssertTrue(DiscordOLEDStyle.shouldGrantMediaCapture(forHost: "discord.com"))
        XCTAssertTrue(DiscordOLEDStyle.shouldGrantMediaCapture(forHost: "ptb.discord.com"))
        XCTAssertTrue(DiscordOLEDStyle.shouldGrantMediaCapture(forHost: "discordapp.com"))
        XCTAssertTrue(DiscordOLEDStyle.shouldGrantMediaCapture(forHost: "  Canary.Discord.com  "))

        XCTAssertFalse(DiscordOLEDStyle.shouldGrantMediaCapture(forHost: "cdn.discordapp.com"))
        XCTAssertFalse(DiscordOLEDStyle.shouldGrantMediaCapture(forHost: "media.discordapp.net"))
        XCTAssertFalse(DiscordOLEDStyle.shouldGrantMediaCapture(forHost: "evil-discord.com"))
        XCTAssertFalse(DiscordOLEDStyle.shouldGrantMediaCapture(forHost: "github.com"))
        XCTAssertFalse(DiscordOLEDStyle.shouldGrantMediaCapture(forHost: ""))
        XCTAssertFalse(DiscordOLEDStyle.shouldGrantMediaCapture(forHost: "   "))
    }

    func testDiscordOLEDStyleBridgeScriptIncludesInVoiceDetection() {
        let script = DiscordOLEDStyle.bridgeScript
        XCTAssertTrue(script.contains("button[aria-label=\"Disconnect\"]"))
        XCTAssertTrue(script.contains("button[aria-label=\"Putuskan\"]"))
        XCTAssertTrue(script.contains("button[aria-label*=\"Disconnect\" i]"))
        XCTAssertTrue(script.contains("[class*=\"rtcConnectionStatus_\"]"))
        XCTAssertTrue(script.contains("inVoice: inVoice"))
        XCTAssertTrue(script.contains("lastInVoice"))
    }

    func testDiscordOLEDStyleBridgeScriptIncludesWave1Fixes() {
        let script = DiscordOLEDStyle.bridgeScript
        XCTAssertTrue(script.contains("emitFocus(isEditableElement(event.target));"))
        XCTAssertTrue(script.contains("window.__ttnSetTabVisible"))
        XCTAssertTrue(script.contains("window.__ttnTabVisible"))
        XCTAssertTrue(script.contains("observedTitleEl"))
        XCTAssertTrue(script.contains("button[aria-label=\"Putuskan\"]"))
        XCTAssertTrue(script.contains("[class*=\"rtcConnectionStatus_\"]"))
        XCTAssertFalse(script.contains("headObserver.observe(document.head, { childList: true, subtree: true });"))
    }

    func testDiscordOLEDStyleDesktopVoiceConfigScriptAndBridgeGuards() {
        let enabledScript = DiscordOLEDStyle.desktopVoiceConfigScript(
            enabled: true,
            voiceChannelIds: [" 300 ", "100", "abc", "", "200", "100", "12a3", "  "]
        )
        XCTAssertEqual(
            enabledScript,
            "window.__ttnUpdateDesktopVoiceConfig && window.__ttnUpdateDesktopVoiceConfig(true, [\"100\",\"200\",\"300\"]);"
        )

        let disabledScript = DiscordOLEDStyle.desktopVoiceConfigScript(
            enabled: false,
            voiceChannelIds: []
        )
        XCTAssertEqual(
            disabledScript,
            "window.__ttnUpdateDesktopVoiceConfig && window.__ttnUpdateDesktopVoiceConfig(false, []);"
        )

        let bridge = DiscordOLEDStyle.bridgeScript
        XCTAssertTrue(bridge.contains("__ttnUpdateDesktopVoiceConfig"))
        XCTAssertTrue(bridge.contains("joinDesktopVoice"))
        XCTAssertTrue(bridge.contains("channels___"))
        XCTAssertTrue(bridge.contains("Open Chat"))
        XCTAssertTrue(bridge.contains("innerBtn !== el && el.contains(innerBtn)"))
    }

    private func readUInt32LE(_ data: Data, offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        let b0 = UInt32(data[base])
        let b1 = UInt32(data[base + 1]) << 8
        let b2 = UInt32(data[base + 2]) << 16
        let b3 = UInt32(data[base + 3]) << 24
        return b0 | b1 | b2 | b3
    }
}
