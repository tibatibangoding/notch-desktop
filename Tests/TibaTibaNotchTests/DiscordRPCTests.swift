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
        let scopes = args["scopes"] as? [String]
        XCTAssertNotNil(scopes)
        XCTAssertTrue(scopes?.contains("messages.read") == true)
        XCTAssertTrue(scopes?.contains("rpc.notifications.read") == true)
        XCTAssertNil(args["redirect_uri"])
        XCTAssertFalse(args.keys.contains("redirect_uri"))
    }

    func testParseGuildsChannelsAndMessages() throws {
        // Guild parsing (multi-word initials, single-word initials, optional iconHash).
        let guildsPayload: [String: Any] = [
            "guilds": [
                ["id": "g1", "name": "TTN HQ", "icon": "icon_123"],
                ["id": "g2", "name": "Designers"],
                ["id": "g3"] // missing name -> skipped
            ]
        ]
        let guilds = DiscordRPCClient.parseGuilds(from: guildsPayload)
        XCTAssertEqual(guilds.count, 2)
        XCTAssertEqual(
            guilds[0],
            DiscordGuildSummary(
                id: "g1",
                name: "TTN HQ",
                iconHash: "icon_123",
                iconURL: URL(string: "https://cdn.discordapp.com/icons/g1/icon_123.png?size=128"),
                initials: "TH"
            )
        )
        XCTAssertEqual(
            guilds[1],
            DiscordGuildSummary(id: "g2", name: "Designers", iconHash: nil, initials: "D")
        )

        // Channel parsing (keeps 0, 5, 2, 13; skips category 4 and DM 1).
        let channelsPayload: [String: Any] = [
            "channels": [
                ["id": "c-cat", "name": "INFO", "type": 4],
                ["id": "c-dm", "name": "Direct", "type": 1],
                ["id": "c-txt", "name": "general", "type": 0],
                ["id": "c-ann", "name": "announcements", "type": 5, "guild_id": "g-override"],
                ["id": "c-vc", "name": "Lounge", "type": 2],
                ["id": "c-stg", "name": "Town Hall", "type": 13]
            ]
        ]
        let channels = DiscordRPCClient.parseChannels(from: channelsPayload, guildId: "g1")
        XCTAssertEqual(channels.count, 4)
        XCTAssertEqual(channels[0].id, "c-txt")
        XCTAssertTrue(channels[0].isText)
        XCTAssertFalse(channels[0].isVoice)
        XCTAssertEqual(channels[0].guildId, "g1")

        XCTAssertEqual(channels[1].id, "c-ann")
        XCTAssertTrue(channels[1].isText)
        XCTAssertEqual(channels[1].guildId, "g-override")

        XCTAssertEqual(channels[2].id, "c-vc")
        XCTAssertTrue(channels[2].isVoice)
        XCTAssertFalse(channels[2].isText)

        XCTAssertEqual(channels[3].id, "c-stg")
        XCTAssertTrue(channels[3].isVoice)

        // Channel messages parsing (out-of-order input sorted chronologically oldest -> newest,
        // fractional & non-fractional ISO8601 dates, nick/global_name/username fallbacks, attachments).
        let messagesPayload: [String: Any] = [
            "messages": [
                [
                    "id": "m2",
                    "channel_id": "c-txt",
                    "content": "Second message",
                    "timestamp": "2026-12-29T10:05:30Z",
                    "attachments": [["id": "a1"], ["id": "a2"]],
                    "author": [
                        "username": "bob",
                        "global_name": "Bob Builder"
                    ]
                ],
                [
                    "id": "m1",
                    "channel_id": "c-txt",
                    "content": "First message",
                    "timestamp": "2026-12-29T10:02:15.456Z",
                    "nick": "Alice Nick",
                    "author": [
                        "username": "alice",
                        "global_name": "Alice Global"
                    ]
                ],
                [
                    "id": "m3",
                    "content": "Third message",
                    "timestamp": "2026-12-29T10:09:00.123+00:00",
                    "author": [
                        "username": "charlie"
                    ]
                ]
            ]
        ]

        let messages = DiscordRPCClient.parseChannelMessages(from: messagesPayload, channelId: "c-txt")
        XCTAssertEqual(messages.map(\.id), ["m1", "m2", "m3"])

        XCTAssertEqual(messages[0].authorName, "Alice Nick")
        XCTAssertEqual(messages[0].authorUsername, "alice")
        XCTAssertEqual(messages[0].attachmentCount, 0)
        XCTAssertNotNil(messages[0].timestamp)

        XCTAssertEqual(messages[1].authorName, "Bob Builder")
        XCTAssertEqual(messages[1].authorUsername, "bob")
        XCTAssertEqual(messages[1].attachmentCount, 2)
        XCTAssertNotNil(messages[1].timestamp)

        XCTAssertEqual(messages[2].authorName, "charlie")
        XCTAssertEqual(messages[2].authorUsername, "charlie")
        XCTAssertEqual(messages[2].channelId, "c-txt")
        XCTAssertNotNil(messages[2].timestamp)

        if let t1 = messages[0].timestamp, let t2 = messages[1].timestamp, let t3 = messages[2].timestamp {
            XCTAssertLessThan(t1, t2)
            XCTAssertLessThan(t2, t3)
        }

        // Single message parsing (MESSAGE_CREATE data.message).
        let singleEventPayload: [String: Any] = [
            "channel_id": "c-txt",
            "message": [
                "id": "m99",
                "content": "Hello live!",
                "timestamp": "2026-12-29T10:15:00Z",
                "attachments": [["id": "att-1"]],
                "member": ["nick": "Dev Lead"],
                "author": [
                    "username": "naufal",
                    "global_name": "Naufal"
                ]
            ]
        ]
        let singleMessage = try XCTUnwrap(
            DiscordRPCClient.parseSingleMessage(from: singleEventPayload, fallbackChannelId: "c-fallback")
        )
        XCTAssertEqual(singleMessage.id, "m99")
        XCTAssertEqual(singleMessage.channelId, "c-fallback")
        XCTAssertEqual(singleMessage.authorName, "Dev Lead")
        XCTAssertEqual(singleMessage.authorUsername, "naufal")
        XCTAssertEqual(singleMessage.content, "Hello live!")
        XCTAssertEqual(singleMessage.attachmentCount, 1)
        XCTAssertNotNil(singleMessage.timestamp)

        XCTAssertNil(DiscordRPCClient.parseSingleMessage(from: [:], fallbackChannelId: "c-fallback"))
    }

    func testParseChannelSectionsOrdersByCategoryAndPositionMatchingDiscord() throws {
        // Categories cat-2 (position 2) and cat-3 (position 1) are omitted from GET_CHANNELS
        // and must be reported in missingParentIds, then hydrated via extraCategories.
        let payload: [String: Any] = [
            "channels": [
                // Out-of-order leaf channels inside hydrated category cat-2 (position 2)
                ["id": "205", "name": "vc-late", "type": 2, "position": 1, "parent_id": "9002"],
                ["id": "201", "name": "chat-tie-b", "type": 0, "position": 1, "parent_id": "9002"],
                ["id": "200", "name": "chat-tie-a", "type": 0, "position": 1, "parent_id": "9002"],
                ["id": "204", "name": "stage-early", "type": 13, "position": 0, "parent_id": "9002"],
                // Leaf channel in inline category cat-1 (position 0)
                ["id": "102", "name": "ann-top", "type": 5, "position": 0, "parent_id": "9001"],
                ["id": "103", "name": "vc-inline", "type": 2, "position": 0, "parent_id": "9001"],
                // Uncategorized channels (should appear first in untitled section)
                ["id": "52", "name": "top-voice", "type": 2, "position": 0],
                ["id": "51", "name": "top-rules", "type": 0, "position": 2],
                ["id": "50", "name": "top-welcome", "type": 0, "position": 1],
                // Inline category (position 0)
                ["id": "9001", "name": "INFO", "type": 4, "position": 0],
                // Another leaf referencing missing category 9003 (first-seen after 9002)
                ["id": "301", "name": "lounge-chat", "type": 0, "position": 0, "parent_id": "9003"],
                // Duplicate missing parent_id reference should not duplicate missingParentIds
                ["id": "206", "name": "chat-first", "type": 0, "position": 0, "parent_id": "9002"]
            ]
        ]

        let initial = DiscordRPCClient.parseChannelSections(from: payload, guildId: "g-order")
        XCTAssertEqual(initial.missingParentIds, ["9002", "9003"])
        // Channels whose parents are not yet hydrated stay in the uncategorized top section
        XCTAssertEqual(initial.sections.map(\.id), ["uncategorized", "9001"])
        XCTAssertNil(initial.sections[0].title)

        let cat2 = try XCTUnwrap(
            DiscordRPCClient.parseSingleChannelSummary(
                from: [
                    "id": "9002",
                    "name": "MAIN",
                    "type": 4,
                    "position": 2,
                    "guild_id": "g-order"
                ],
                fallbackGuildId: "g-fallback"
            )
        )
        let cat3 = try XCTUnwrap(
            DiscordRPCClient.parseSingleChannelSummary(
                from: [
                    "id": "9003",
                    "name": "COMMUNITY",
                    "type": 4,
                    "position": 1
                ],
                fallbackGuildId: "g-order"
            )
        )
        XCTAssertTrue(cat2.isCategory)
        XCTAssertEqual(cat2.position, 2)
        XCTAssertEqual(cat3.guildId, "g-order")

        let hydrated = DiscordRPCClient.parseChannelSections(
            from: payload,
            guildId: "g-order",
            extraCategories: [cat2, cat3]
        )
        XCTAssertTrue(hydrated.missingParentIds.isEmpty)
        XCTAssertEqual(hydrated.sections.map(\.id), ["uncategorized", "9001", "9003", "9002"])
        XCTAssertEqual(hydrated.sections.map(\.title), [nil, "INFO", "COMMUNITY", "MAIN"])

        // Uncategorized: text sorted by position (50, 51) before voice (52)
        XCTAssertEqual(hydrated.sections[0].channels.map(\.id), ["50", "51", "52"])
        // INFO (pos 0): text (102) before voice (103)
        XCTAssertEqual(hydrated.sections[1].channels.map(\.id), ["102", "103"])
        // COMMUNITY (pos 1): 301
        XCTAssertEqual(hydrated.sections[2].channels.map(\.id), ["301"])
        // MAIN (pos 2): text pos 0 (206), text pos 1 tie-break by numeric snowflake (200 < 201),
        // then voice pos 0 (204), voice pos 1 (205)
        XCTAssertEqual(hydrated.sections[3].channels.map(\.id), ["206", "200", "201", "204", "205"])
        XCTAssertEqual(
            hydrated.channels.map(\.id),
            ["50", "51", "52", "102", "103", "301", "206", "200", "201", "204", "205"]
        )
    }

    func testParseChannelSectionsFlatFallbackSortsByPosition() {
        let payload: [String: Any] = [
            "channels": [
                ["id": "10", "name": "voice-late", "type": 2, "position": 4],
                ["id": "11", "name": "chat-late", "type": 0, "position": 3],
                ["id": "12", "name": "voice-first", "type": 2, "position": 0],
                ["id": "13", "name": "chat-nil-pos", "type": 0],
                ["id": "14", "name": "chat-first", "type": 5, "position": 1],
                ["id": "15", "name": "voice-mid", "type": 13, "position": 2]
            ]
        ]

        let result = DiscordRPCClient.parseChannelSections(from: payload, guildId: "g-flat")
        XCTAssertTrue(result.missingParentIds.isEmpty)
        XCTAssertEqual(result.sections.map(\.id), ["text", "voice"])
        XCTAssertEqual(result.sections.map(\.title), ["TEXT CHANNELS", "VOICE CHANNELS"])
        XCTAssertEqual(result.sections[0].channels.map(\.id), ["14", "11", "13"])
        XCTAssertEqual(result.sections[1].channels.map(\.id), ["12", "15", "10"])
        XCTAssertEqual(result.channels.map(\.id), ["14", "11", "13", "12", "15", "10"])
        XCTAssertEqual(DiscordRPCClient.parseChannels(from: payload, guildId: "g-flat"), result.channels)
    }

    func testOrganizeChannelSectionsFromHydratedPartialGetChannelsMatchesDiscordDesktop() throws {
        // Discord Desktop GET_CHANNELS returns partial {id, name, type} objects with no position,
        // no parent_id, and no type == 4 category entries, scrambled by creation snowflake.
        let partialPayload: [String: Any] = [
            "channels": [
                ["id": "500", "name": "gaming", "type": 2],
                ["id": "400", "name": "commands", "type": 0],
                ["id": "300", "name": "general", "type": 0],
                ["id": "200", "name": "announcements", "type": 5],
                ["id": "100", "name": "rules", "type": 0],
                ["id": "600", "name": "music", "type": 2],
                ["id": "350", "name": "memes", "type": 0]
            ]
        ]

        let rawChannels = try XCTUnwrap(partialPayload["channels"] as? [[String: Any]])
        let baseSummaries = rawChannels.compactMap {
            DiscordRPCClient.parseSingleChannelSummary(from: $0, fallbackGuildId: "g-desk")
        }
        XCTAssertEqual(baseSummaries.count, 7)
        XCTAssertTrue(baseSummaries.allSatisfy { $0.position == nil && $0.parentId == nil })

        // Hydrated GET_CHANNEL payloads for each leaf channel.
        let hydratedById: [String: [String: Any]] = [
            "100": ["id": "100", "name": "rules", "type": 0, "position": 0, "parent_id": "cat-imp", "guild_id": "g-desk"],
            "200": ["id": "200", "name": "announcements", "type": 5, "position": 1, "parent_id": "cat-imp"],
            "300": ["id": "300", "name": "general", "type": 0, "position": 1, "parent_id": "cat-main"],
            "350": ["id": "350", "name": "memes", "type": 0, "position": 0, "parent_id": "cat-main"],
            "400": ["id": "400", "name": "commands", "type": 0, "position": 2, "parent_id": "cat-voice"],
            "500": ["id": "500", "name": "gaming", "type": 2, "position": 1, "parent_id": "cat-voice"],
            "600": ["id": "600", "name": "music", "type": 2, "position": 0, "parent_id": "cat-voice"]
        ]

        let mergedSummaries = baseSummaries.map { base -> DiscordChannelSummary in
            guard let dict = hydratedById[base.id],
                  let hydrated = DiscordRPCClient.parseSingleChannelSummary(from: dict, fallbackGuildId: "g-desk") else {
                return base
            }
            return DiscordRPCClient.mergeHydratedChannel(base: base, hydrated: hydrated)
        }

        // Before hydrating categories, all referenced parent IDs are reported in first-seen order.
        let preCategory = DiscordRPCClient.organizeChannelSections(channels: mergedSummaries)
        XCTAssertEqual(preCategory.missingParentIds, ["cat-voice", "cat-main", "cat-imp"])

        // Hydrated categories returned out of order.
        let catVoice = try XCTUnwrap(
            DiscordRPCClient.parseSingleChannelSummary(
                from: ["id": "cat-voice", "name": "Voice", "type": 4, "position": 2],
                fallbackGuildId: "g-desk"
            )
        )
        let catImportant = try XCTUnwrap(
            DiscordRPCClient.parseSingleChannelSummary(
                from: ["id": "cat-imp", "name": "Important", "type": 4, "position": 0],
                fallbackGuildId: "g-desk"
            )
        )
        let catMain = try XCTUnwrap(
            DiscordRPCClient.parseSingleChannelSummary(
                from: ["id": "cat-main", "name": "Main", "type": 4, "position": 1],
                fallbackGuildId: "g-desk"
            )
        )

        let final = DiscordRPCClient.organizeChannelSections(
            channels: mergedSummaries,
            extraCategories: [catVoice, catImportant, catMain]
        )
        XCTAssertTrue(final.missingParentIds.isEmpty)
        XCTAssertEqual(final.sections.map(\.id), ["cat-imp", "cat-main", "cat-voice"])
        XCTAssertEqual(final.sections.map(\.title), ["Important", "Main", "Voice"])

        // Important (pos 0): rules (0), announcements (1)
        XCTAssertEqual(final.sections[0].channels.map(\.name), ["rules", "announcements"])
        // Main (pos 1): memes (0), general (1)
        XCTAssertEqual(final.sections[1].channels.map(\.name), ["memes", "general"])
        // Voice (pos 2): text #commands before voice channels music (pos 0), gaming (pos 1)
        XCTAssertEqual(final.sections[2].channels.map(\.name), ["commands", "music", "gaming"])
        XCTAssertEqual(
            final.channels.map(\.name),
            ["rules", "announcements", "memes", "general", "commands", "music", "gaming"]
        )
    }

    func testParseSingleChannelSummarySupportsCamelCaseParentId() throws {
        let snakeCase = try XCTUnwrap(
            DiscordRPCClient.parseSingleChannelSummary(
                from: ["id": "c1", "name": "general", "type": 0, "position": 2, "parent_id": "p-snake"],
                fallbackGuildId: "g1"
            )
        )
        XCTAssertEqual(snakeCase.parentId, "p-snake")
        XCTAssertEqual(snakeCase.position, 2)

        let camelCase = try XCTUnwrap(
            DiscordRPCClient.parseSingleChannelSummary(
                from: ["id": "c2", "name": "voice", "type": 2, "position": 1, "parentId": "p-camel"],
                fallbackGuildId: "g1"
            )
        )
        XCTAssertEqual(camelCase.parentId, "p-camel")
        XCTAssertEqual(camelCase.position, 1)

        // When both keys exist, snake_case parent_id takes precedence.
        let bothKeys = try XCTUnwrap(
            DiscordRPCClient.parseSingleChannelSummary(
                from: ["id": "c3", "name": "both", "type": 0, "parent_id": "p-snake-pref", "parentId": "p-camel-alt"],
                fallbackGuildId: "g1"
            )
        )
        XCTAssertEqual(bothKeys.parentId, "p-snake-pref")

        // Empty/whitespace parent_id falls back to camelCase parentId.
        let fallbackToCamel = try XCTUnwrap(
            DiscordRPCClient.parseSingleChannelSummary(
                from: ["id": "c4", "name": "fallback", "type": 0, "parent_id": "   ", "parentId": "p-camel-ok"],
                fallbackGuildId: "g1"
            )
        )
        XCTAssertEqual(fallbackToCamel.parentId, "p-camel-ok")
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

    func testResolveGuildIconURLAndParseGuildDetail() throws {
        // icon_url .webp normalized to .png?size=128
        let webpNormalized = DiscordRPCClient.resolveGuildIconURL(
            guildId: "g1",
            iconURLString: "https://cdn.discordapp.com/icons/g1/abc123.webp?size=512",
            iconHash: "abc123"
        )
        XCTAssertEqual(
            webpNormalized?.absoluteString,
            "https://cdn.discordapp.com/icons/g1/abc123.png?size=128"
        )

        // Animated .gif on media.discordapp.net normalized to .png?size=128
        let gifNormalized = DiscordRPCClient.resolveGuildIconURL(
            guildId: "g2",
            iconURLString: "https://media.discordapp.net/icons/g2/a_anim.GIF",
            iconHash: nil
        )
        XCTAssertEqual(
            gifNormalized?.absoluteString,
            "https://media.discordapp.net/icons/g2/a_anim.png?size=128"
        )

        // Non-Discord URL kept intact when valid http(s)
        let externalURL = DiscordRPCClient.resolveGuildIconURL(
            guildId: "g3",
            iconURLString: "https://example.com/icon.webp",
            iconHash: nil
        )
        XCTAssertEqual(externalURL?.absoluteString, "https://example.com/icon.webp")

        // Fallback to icon hash when icon_url is missing
        let fromHash = DiscordRPCClient.resolveGuildIconURL(
            guildId: "g4",
            iconURLString: nil,
            iconHash: "hash_xyz"
        )
        XCTAssertEqual(
            fromHash?.absoluteString,
            "https://cdn.discordapp.com/icons/g4/hash_xyz.png?size=128"
        )

        // Nil when both absent or invalid
        XCTAssertNil(DiscordRPCClient.resolveGuildIconURL(guildId: "g5", iconURLString: nil, iconHash: nil))
        XCTAssertNil(DiscordRPCClient.resolveGuildIconURL(guildId: "g5", iconURLString: "ftp://invalid/a.png", iconHash: "  "))

        // GET_GUILD detail parsing
        let detail = try XCTUnwrap(
            DiscordRPCClient.parseGuildDetail(from: [
                "id": "g10",
                "name": "Engineering",
                "icon_url": "https://cdn.discordapp.com/icons/g10/eng.webp",
                "icon": "eng"
            ])
        )
        XCTAssertEqual(detail.id, "g10")
        XCTAssertEqual(detail.name, "Engineering")
        XCTAssertEqual(detail.iconHash, "eng")
        XCTAssertEqual(
            detail.iconURL?.absoluteString,
            "https://cdn.discordapp.com/icons/g10/eng.png?size=128"
        )

        XCTAssertNil(DiscordRPCClient.parseGuildDetail(from: ["name": "Missing ID"]))
    }

    func testParseMessageEmbedsStickersAndAuthorAvatar() throws {
        let payload: [String: Any] = [
            "channel_id": "c-1",
            "message": [
                "id": "m-embed",
                "content": "",
                "content_parsed": [
                    ["type": "text", "content": "Check "],
                    ["type": "mention", "content": "@team"]
                ],
                "timestamp": "2026-12-29T11:00:00Z",
                "author": [
                    "id": "u-77",
                    "username": "naufal",
                    "global_name": "Naufal",
                    "avatar": "av_hash",
                    "avatar_url": "https://cdn.discordapp.com/avatars/u-77/a_av.gif?size=256"
                ],
                "embeds": [
                    [
                        "author": ["name": "Embed Author Fallback"],
                        "description": "Release notes summary"
                    ]
                ],
                "sticker_items": [
                    ["id": "s1", "name": "Wave"],
                    ["id": "s2", "name": "  "],
                    ["id": "s3", "name": "Rocket"]
                ]
            ]
        ]

        let message = try XCTUnwrap(
            DiscordRPCClient.parseSingleMessage(from: payload, fallbackChannelId: "c-fallback")
        )
        XCTAssertEqual(message.id, "m-embed")
        XCTAssertEqual(message.content, "Check @team")
        XCTAssertEqual(message.authorId, "u-77")
        XCTAssertEqual(
            message.authorAvatarURL?.absoluteString,
            "https://cdn.discordapp.com/avatars/u-77/a_av.png?size=64"
        )
        XCTAssertEqual(message.embedTitle, "Embed Author Fallback")
        XCTAssertEqual(message.embedDescription, "Release notes summary")
        XCTAssertEqual(message.stickerNames, ["Wave", "Rocket"])

        // Avatar fallback from userId + avatarHash
        let avatarFromHash = DiscordRPCClient.resolveUserAvatarURL(
            userId: "u-88",
            avatarHash: "hash_88"
        )
        XCTAssertEqual(
            avatarFromHash?.absoluteString,
            "https://cdn.discordapp.com/avatars/u-88/hash_88.png?size=64"
        )
        XCTAssertNil(DiscordRPCClient.resolveUserAvatarURL(userId: nil, avatarHash: "hash_88"))
    }

    func testResolveUserMentionsReplacesSnowflakesWithDisplayNames() throws {
        let mentions: [[String: Any]] = [
            [
                "id": "693068937583263865",
                "username": "isthatupal",
                "global_name": "Naufal"
            ],
            [
                "id": "111222333444555666",
                "username": "alice_dev",
                "display_name": "Alice Display"
            ],
            [
                "id": "999888777666555444",
                "username": "bob"
            ]
        ]

        let raw = "Hey <@693068937583263865>, check <@!111222333444555666>, <@999888777666555444>, and <@12345>!"
        let resolved = DiscordRPCClient.resolveUserMentions(in: raw, mentions: mentions)
        XCTAssertEqual(resolved, "Hey @Naufal, check @Alice Display, @bob, and <@12345>!")

        // Verify parseChannelMessages applies mention resolution automatically.
        let payload: [String: Any] = [
            "messages": [
                [
                    "id": "m-mention",
                    "channel_id": "c-1",
                    "content": "cc <@693068937583263865> & <@!999888777666555444> (<@000>)",
                    "timestamp": "2026-12-29T11:05:00Z",
                    "mentions": mentions,
                    "author": [
                        "id": "u-1",
                        "username": "sender"
                    ]
                ]
            ]
        ]

        let parsed = DiscordRPCClient.parseChannelMessages(from: payload, channelId: "c-1")
        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed[0].content, "cc @Naufal & @bob (<@000>)")
    }

    func testParseAttachmentsPreservesSignedQueryParamsAndClassifiesMediaTypes() throws {
        let rawImageURL = "https://cdn.discordapp.com/attachments/123/456/photo.png?ex=65d903de&is=65c68ede&hm=raw123"
        let proxyImageURL = "https://media.discordapp.net/attachments/123/456/photo.png?ex=65d903de&is=65c68ede&hm=abc123"
        let videoURL = "https://cdn.discordapp.com/attachments/123/457/clip.mp4?ex=65d903de&is=65c68ede&hm=vid456"
        let pdfURL = "https://cdn.discordapp.com/attachments/123/458/spec.pdf?ex=65d903de&is=65c68ede&hm=pdf789"
        let embedProxyURL = "https://media.discordapp.net/external/xyz/https/example.com/banner.jpg?ex=65d903de&is=65c68ede&hm=emb000"

        let payload: [String: Any] = [
            "messages": [
                [
                    "id": "m-att",
                    "channel_id": "c-1",
                    "content": "Here are the files",
                    "timestamp": "2026-12-29T11:10:00Z",
                    "author": [
                        "id": "u-1",
                        "username": "alice"
                    ],
                    "attachments": [
                        [
                            "id": "att-img",
                            "filename": "photo.png",
                            "url": rawImageURL,
                            "proxy_url": proxyImageURL,
                            "content_type": "image/png",
                            "size": 2_516_582,
                            "width": 1280,
                            "height": 720
                        ],
                        [
                            "id": "att-vid",
                            "filename": "clip.mp4",
                            "url": videoURL,
                            "proxy_url": "https://media.discordapp.net/attachments/123/457/clip.mp4?ex=65d903de&is=65c68ede&hm=vid456",
                            "content_type": "video/mp4",
                            "size": 18_432,
                            "width": 1920,
                            "height": 1080
                        ],
                        [
                            "id": "att-pdf",
                            "filename": "spec.pdf",
                            "url": pdfURL,
                            "content_type": "application/pdf",
                            "size": 420
                        ]
                    ],
                    "embeds": [
                        [
                            "title": "Preview",
                            "image": [
                                "url": "https://example.com/banner.jpg",
                                "proxy_url": embedProxyURL
                            ]
                        ]
                    ]
                ]
            ]
        ]

        let messages = DiscordRPCClient.parseChannelMessages(from: payload, channelId: "c-1")
        XCTAssertEqual(messages.count, 1)

        let message = messages[0]
        XCTAssertEqual(message.attachmentCount, 3)
        XCTAssertEqual(message.attachments.count, 3)

        // Image attachment preserves signed query params on previewURL and leaves raw url intact.
        let imageAtt = message.attachments[0]
        XCTAssertEqual(imageAtt.id, "att-img")
        XCTAssertTrue(imageAtt.isImage)
        XCTAssertFalse(imageAtt.isVideo)
        XCTAssertFalse(imageAtt.isAudio)
        XCTAssertEqual(imageAtt.url.absoluteString, rawImageURL)
        XCTAssertEqual(imageAtt.formattedSize, "2.4 MB")

        let previewURL = try XCTUnwrap(imageAtt.previewURL)
        let previewComponents = try XCTUnwrap(URLComponents(url: previewURL, resolvingAgainstBaseURL: false))
        let queryDict = Dictionary(
            uniqueKeysWithValues: (previewComponents.queryItems ?? []).map { ($0.name, $0.value ?? "") }
        )
        XCTAssertEqual(queryDict["ex"], "65d903de")
        XCTAssertEqual(queryDict["is"], "65c68ede")
        XCTAssertEqual(queryDict["hm"], "abc123")
        XCTAssertEqual(queryDict["format"], "png")
        XCTAssertEqual(queryDict["width"], "480")

        // cdn.discordapp.com fallback is never altered.
        let cdnOnly = try XCTUnwrap(
            DiscordRPCClient.resolveAttachmentPreviewURL(
                proxyURLString: nil,
                rawURLString: rawImageURL,
                isImage: true
            )
        )
        XCTAssertEqual(cdnOnly.absoluteString, rawImageURL)

        // Video attachment classified accurately.
        let videoAtt = message.attachments[1]
        XCTAssertFalse(videoAtt.isImage)
        XCTAssertTrue(videoAtt.isVideo)
        XCTAssertFalse(videoAtt.isAudio)
        XCTAssertNil(videoAtt.previewURL)
        XCTAssertEqual(videoAtt.formattedSize, "18 KB")

        // PDF attachment classified accurately.
        let pdfAtt = message.attachments[2]
        XCTAssertFalse(pdfAtt.isImage)
        XCTAssertFalse(pdfAtt.isVideo)
        XCTAssertFalse(pdfAtt.isAudio)
        XCTAssertNil(pdfAtt.previewURL)
        XCTAssertEqual(pdfAtt.formattedSize, "420 B")

        // Embed image preview URL preserves signed query params and appends format/width.
        let embedImageURL = try XCTUnwrap(message.embedImageURL)
        let embedComponents = try XCTUnwrap(URLComponents(url: embedImageURL, resolvingAgainstBaseURL: false))
        let embedQuery = Dictionary(
            uniqueKeysWithValues: (embedComponents.queryItems ?? []).map { ($0.name, $0.value ?? "") }
        )
        XCTAssertEqual(embedQuery["ex"], "65d903de")
        XCTAssertEqual(embedQuery["is"], "65c68ede")
        XCTAssertEqual(embedQuery["hm"], "emb000")
        XCTAssertEqual(embedQuery["format"], "png")
        XCTAssertEqual(embedQuery["width"], "480")
    }

    func testNormalizedOutgoingMessageTrimsAndCapsLength() {
        XCTAssertNil(DiscordRPCManager.normalizedOutgoingMessage(""))
        XCTAssertNil(DiscordRPCManager.normalizedOutgoingMessage("   \n\t  "))
        XCTAssertEqual(
            DiscordRPCManager.normalizedOutgoingMessage("  hello discord \n "),
            "hello discord"
        )

        let exact = String(repeating: "a", count: 2000)
        XCTAssertEqual(DiscordRPCManager.normalizedOutgoingMessage(exact), exact)

        let overLimit = "  " + String(repeating: "x", count: 2050) + "  "
        let normalized = DiscordRPCManager.normalizedOutgoingMessage(overLimit)
        XCTAssertEqual(normalized?.count, 2000)
        XCTAssertEqual(normalized, String(repeating: "x", count: 2000))
    }

    func testAccessibilitySettingsURLPointsToPrivacyAccessibility() {
        XCTAssertEqual(
            DiscordRPCManager.accessibilitySettingsURL.absoluteString,
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        )
    }

    func testDiscordLogoVectorAssetLoadsFromAppBundle() throws {
        let image = try XCTUnwrap(NSImage(named: "DiscordLogo"))
        XCTAssertGreaterThan(image.size.width, 0)
        XCTAssertGreaterThan(image.size.height, 0)
    }

    func testParseAndOrganizeThreadsNestedUnderParentChannel() throws {
        let payload: [String: Any] = [
            "channels": [
                ["id": "cat-work", "name": "WORK", "type": 4, "position": 0],
                ["id": "ch-kinerja", "name": "kinerja", "type": 0, "position": 0, "parent_id": "cat-work"],
                ["id": "ch-general", "name": "general", "type": 0, "position": 1, "parent_id": "cat-work"],
                ["id": "302", "name": "thread-public-late", "type": 11, "position": 2, "parent_id": "ch-kinerja", "message_count": 7],
                ["id": "301", "name": "thread-news", "type": 10, "position": 0, "parent_id": "ch-kinerja", "message_count": 3],
                ["id": "303", "name": "thread-private", "type": 12, "parent_id": "ch-kinerja", "message_count": 12],
                ["id": "302", "name": "thread-public-duplicate", "type": 11, "position": 0, "parent_id": "ch-kinerja"],
                ["id": "401", "name": "orphan-thread", "type": 11, "position": 1, "parent_id": "missing-parent-ch", "message_count": 2]
            ]
        ]

        let rawChannels = try XCTUnwrap(payload["channels"] as? [[String: Any]])
        let parsed = rawChannels.compactMap {
            DiscordRPCClient.parseSingleChannelSummary(from: $0, fallbackGuildId: "g-threads")
        }

        let newsThread = try XCTUnwrap(parsed.first { $0.id == "301" })
        XCTAssertTrue(newsThread.isThread)
        XCTAssertFalse(newsThread.isPrivateThread)
        XCTAssertTrue(newsThread.isMessageable)
        XCTAssertEqual(newsThread.messageCount, 3)

        let publicThread = try XCTUnwrap(parsed.first { $0.id == "302" })
        XCTAssertTrue(publicThread.isThread)
        XCTAssertFalse(publicThread.isPrivateThread)
        XCTAssertTrue(publicThread.isMessageable)
        XCTAssertEqual(publicThread.messageCount, 7)

        let privateThread = try XCTUnwrap(parsed.first { $0.id == "303" })
        XCTAssertTrue(privateThread.isThread)
        XCTAssertTrue(privateThread.isPrivateThread)
        XCTAssertTrue(privateThread.isMessageable)
        XCTAssertEqual(privateThread.messageCount, 12)

        // verify mergeHydratedChannel preserves messageCount
        let hydratedWithoutCount = DiscordChannelSummary(
            id: "303",
            guildId: "g-threads",
            name: "thread-private-renamed",
            type: 12,
            position: 5,
            parentId: "ch-kinerja",
            messageCount: nil
        )
        let merged = DiscordRPCClient.mergeHydratedChannel(base: privateThread, hydrated: hydratedWithoutCount)
        XCTAssertEqual(merged.name, "thread-private-renamed")
        XCTAssertEqual(merged.position, 5)
        XCTAssertEqual(merged.messageCount, 12)

        let groups = DiscordRPCClient.organizeThreadsByParent(from: parsed)
        XCTAssertEqual(groups.threadsByParentId["ch-kinerja"]?.map(\.id), ["301", "302", "303"])
        XCTAssertEqual(groups.threadsByParentId["ch-kinerja"]?.first(where: { $0.id == "302" })?.name, "thread-public-late")
        XCTAssertEqual(groups.orphanThreads.map(\.id), ["401"])

        let organized = DiscordRPCClient.organizeChannelSections(channels: parsed)
        // Nested threads must not trigger missingParentIds for their parent channel or orphan parent.
        XCTAssertTrue(organized.missingParentIds.isEmpty)
        XCTAssertEqual(organized.sections.map(\.id), ["cat-work", "threads"])
        XCTAssertEqual(organized.sections[0].channels.map(\.id), ["ch-kinerja", "ch-general"])
        XCTAssertEqual(organized.sections[1].title, "THREADS")
        XCTAssertEqual(organized.sections[1].channels.map(\.id), ["401"])
        XCTAssertEqual(organized.channels.map(\.id), ["ch-kinerja", "ch-general", "401"])
    }

    func testParseMessageExtractsEmbeddedThreadAndThreadCreatedSystemMessage() throws {
        let payload: [String: Any] = [
            "messages": [
                [
                    "id": "m-embedded",
                    "channel_id": "ch-parent",
                    "content": "Let's discuss here",
                    "timestamp": "2026-12-29T11:20:00Z",
                    "author": ["id": "u1", "username": "alice"],
                    "thread": [
                        "id": "th-900",
                        "guild_id": "g-1",
                        "name": "Q4 Planning",
                        "type": 11,
                        "position": 1,
                        "parent_id": "ch-parent",
                        "message_count": 14
                    ]
                ],
                [
                    "id": "m-system",
                    "type": 18,
                    "channel_id": "ch-parent",
                    "content": "Sprint Retro",
                    "timestamp": "2026-12-29T11:25:00Z",
                    "author": ["id": "u2", "username": "bob"],
                    "message_reference": [
                        "guild_id": "g-1",
                        "channel_id": "th-901",
                        "message_id": "m-root"
                    ]
                ]
            ]
        ]

        let messages = DiscordRPCClient.parseChannelMessages(from: payload, channelId: "ch-parent")
        XCTAssertEqual(messages.count, 2)

        let embedded = try XCTUnwrap(messages[0].thread)
        XCTAssertEqual(embedded.id, "th-900")
        XCTAssertEqual(embedded.guildId, "g-1")
        XCTAssertEqual(embedded.name, "Q4 Planning")
        XCTAssertEqual(embedded.type, 11)
        XCTAssertEqual(embedded.position, 1)
        XCTAssertEqual(embedded.parentId, "ch-parent")
        XCTAssertEqual(embedded.messageCount, 14)
        XCTAssertTrue(embedded.isThread)
        XCTAssertTrue(embedded.isMessageable)

        let systemThread = try XCTUnwrap(messages[1].thread)
        XCTAssertEqual(systemThread.id, "th-901")
        XCTAssertEqual(systemThread.guildId, "g-1")
        XCTAssertEqual(systemThread.name, "Sprint Retro")
        XCTAssertEqual(systemThread.type, 11)
        XCTAssertEqual(systemThread.parentId, "ch-parent")
        XCTAssertTrue(systemThread.isThread)
    }

    func testParseNotificationCreateExtractsChannelMessageAndMentionFlag() throws {
        // Missing channel_id returns nil.
        XCTAssertNil(DiscordRPCClient.parseNotificationCreate(from: ["title": "Discord", "body": "Hi"]))

        // 1. mention_everyone: true
        let everyonePayload: [String: Any] = [
            "channel_id": "ch-1",
            "title": "#announcements (TTN)",
            "body": "@everyone Standup now",
            "message": [
                "id": "m-everyone",
                "guild_id": "g-1",
                "content": "@everyone Standup now",
                "mention_everyone": true,
                "timestamp": "2026-12-29T12:00:00Z",
                "author": ["id": "u-lead", "username": "lead"]
            ]
        ]
        let everyone = try XCTUnwrap(
            DiscordRPCClient.parseNotificationCreate(from: everyonePayload, currentUserId: "u-me")
        )
        XCTAssertEqual(everyone.channelId, "ch-1")
        XCTAssertEqual(everyone.title, "#announcements (TTN)")
        XCTAssertEqual(everyone.body, "@everyone Standup now")
        XCTAssertEqual(everyone.message?.id, "m-everyone")
        XCTAssertEqual(everyone.message?.channelId, "ch-1")
        XCTAssertTrue(everyone.isMentionOrDirect)

        // 2. Direct user mention matching currentUserId
        let directMentionPayload: [String: Any] = [
            "channel_id": "ch-2",
            "title": "Alice (#general, TTN)",
            "body": "Hey @Me check this",
            "message": [
                "id": "m-mention",
                "guild_id": "g-1",
                "content": "Hey <@u-me> check this",
                "mention_everyone": false,
                "mentions": [
                    ["id": "u-other", "username": "other"],
                    ["id": "u-me", "username": "me", "global_name": "Me"]
                ],
                "timestamp": "2026-12-29T12:01:00Z",
                "author": ["id": "u-alice", "username": "alice"]
            ]
        ]
        let directMention = try XCTUnwrap(
            DiscordRPCClient.parseNotificationCreate(from: directMentionPayload, currentUserId: "u-me")
        )
        XCTAssertEqual(directMention.channelId, "ch-2")
        XCTAssertEqual(directMention.message?.content, "Hey @Me check this")
        XCTAssertTrue(directMention.isMentionOrDirect)

        // 3. Regular guild message (non-mention)
        let regularPayload: [String: Any] = [
            "channel_id": "ch-3",
            "title": "Bob (#random, TTN)",
            "body": "Anyone up for coffee?",
            "message": [
                "id": "m-regular",
                "guild_id": "g-1",
                "content": "Anyone up for coffee?",
                "mention_everyone": false,
                "mentions": [
                    ["id": "u-other", "username": "other"]
                ],
                "timestamp": "2026-12-29T12:02:00Z",
                "author": ["id": "u-bob", "username": "bob"]
            ]
        ]
        let regular = try XCTUnwrap(
            DiscordRPCClient.parseNotificationCreate(from: regularPayload, currentUserId: "u-me")
        )
        XCTAssertEqual(regular.channelId, "ch-3")
        XCTAssertEqual(regular.title, "Bob (#random, TTN)")
        XCTAssertEqual(regular.body, "Anyone up for coffee?")
        XCTAssertEqual(regular.message?.id, "m-regular")
        XCTAssertFalse(regular.isMentionOrDirect)
    }

    func testParseBotWebhookRawEmbedsFieldsColorsAndNestedAST() throws {
        let payload: [String: Any] = [
            "channel_id": "ch-review",
            "message": [
                "id": "m-webhook-1",
                "webhook_id": "wh-9001",
                "content": "",
                "content_parsed": [
                    ["type": "text", "content": "Review requested for "],
                    ["type": "link", "content": [["type": "text", "content": "PR #42"]], "target": "https://example.com/pr/42"],
                    ["type": "br"],
                    ["type": "mention", "content": "@engineering"],
                    ["type": "text", "content": " "],
                    ["type": "emoji", "name": "rocket"]
                ],
                "mentions": [
                    ["id": "u-dev", "username": "dev", "global_name": "Alex"]
                ],
                "timestamp": "2026-12-29T12:15:00Z",
                "author": [
                    "username": "Code Reivew",
                    "bot": true
                ],
                "embeds": [
                    [
                        "author": ["name": "GitHub Bot"],
                        "rawTitle": "feat: fix bot embeds (<@u-dev>)",
                        "title": [
                            ["type": "text", "content": "ignored AST title"]
                        ],
                        "url": "https://github.com/org/repo/pull/42",
                        "rawDescription": "First embed summary",
                        "color": 0x5865F2,
                        "fields": [
                            [
                                "rawName": "Status",
                                "rawValue": "Approved by <@u-dev>",
                                "inline": true
                            ],
                            [
                                "name": "Checks",
                                "value": "All passing",
                                "inline": false
                            ]
                        ],
                        "footer": ["text": "tibatibanotch CI"],
                        "thumbnail": [
                            "url": "https://example.com/thumb.png"
                        ]
                    ],
                    [
                        "title": [
                            ["type": "strong", "content": [["type": "text", "content": "AST Title"]]]
                        ],
                        "description": [
                            ["type": "text", "content": "Line 1"],
                            ["type": "br"],
                            ["type": "text", "content": "Line 2"]
                        ],
                        "color": "#3a7",
                        "image": [
                            "proxyURL": "https://media.discordapp.net/external/abc/https/example.com/chart.png?ex=1&hm=2",
                            "url": "https://example.com/chart.png"
                        ]
                    ],
                    [
                        "title": "CSS Color Embed",
                        "color": "rgb(16, 185, 129)"
                    ]
                ]
            ]
        ]

        let message = try XCTUnwrap(
            DiscordRPCClient.parseSingleMessage(from: payload, fallbackChannelId: "ch-fallback")
        )
        XCTAssertTrue(message.isBot)
        XCTAssertEqual(message.authorId, "wh-9001")
        XCTAssertEqual(message.content, "Review requested for PR #42\n@engineering rocket")
        XCTAssertEqual(message.embeds.count, 3)

        // Embed 1: Flux raw* fields + integer color + thumbnail + mentions
        let first = message.embeds[0]
        XCTAssertEqual(first.authorName, "GitHub Bot")
        XCTAssertEqual(first.title, "feat: fix bot embeds (@Alex)")
        XCTAssertEqual(first.url?.absoluteString, "https://github.com/org/repo/pull/42")
        XCTAssertEqual(first.description, "First embed summary")
        XCTAssertEqual(first.colorHex, "#5865F2")
        XCTAssertEqual(first.footerText, "tibatibanotch CI")
        XCTAssertEqual(first.thumbnailURL?.absoluteString, "https://example.com/thumb.png")
        XCTAssertEqual(first.fields.count, 2)
        XCTAssertEqual(first.fields[0].name, "Status")
        XCTAssertEqual(first.fields[0].value, "Approved by @Alex")
        XCTAssertTrue(first.fields[0].inline)
        XCTAssertEqual(first.fields[1].name, "Checks")
        XCTAssertEqual(first.fields[1].value, "All passing")
        XCTAssertFalse(first.fields[1].inline)

        // Legacy fields mirror first embed
        XCTAssertEqual(message.embedTitle, "feat: fix bot embeds (@Alex)")
        XCTAssertEqual(message.embedDescription, "First embed summary")
        XCTAssertEqual(message.embedImageURL?.absoluteString, "https://example.com/thumb.png")

        // Embed 2: nested AST title/description + #RGB hex + camelCase proxyURL
        let second = message.embeds[1]
        XCTAssertEqual(second.title, "AST Title")
        XCTAssertEqual(second.description, "Line 1\nLine 2")
        XCTAssertEqual(second.colorHex, "#3A7")
        XCTAssertNotNil(second.imageURL)
        XCTAssertTrue(second.imageURL?.absoluteString.contains("media.discordapp.net") == true)
        XCTAssertTrue(second.imageURL?.absoluteString.contains("format=png") == true)

        // Embed 3: CSS rgb(...) color
        let third = message.embeds[2]
        XCTAssertEqual(third.title, "CSS Color Embed")
        XCTAssertEqual(third.colorHex, "#10B981")

        // Color helper edge cases
        XCTAssertEqual(DiscordRPCClient.parseColorHex(from: "rgba(255, 10, 5, 0.5)"), "#FF0A05")
        XCTAssertEqual(DiscordRPCClient.parseColorHex(from: "#00ffaa"), "#00FFAA")
        XCTAssertNil(DiscordRPCClient.parseColorHex(from: 0))
        XCTAssertNil(DiscordRPCClient.parseColorHex(from: true))
        XCTAssertNil(DiscordRPCClient.parseColorHex(from: "#12345"))
    }

    func testParseComponentsV2BotMessageText() throws {
        let payload: [String: Any] = [
            "channel_id": "ch-v2",
            "message": [
                "id": "m-v2-1",
                "content": "",
                "embeds": [],
                "timestamp": "2026-12-29T12:20:00Z",
                "author": [
                    "id": "bot-42",
                    "username": "ReviewBot",
                    "bot": true
                ],
                "components": [
                    [
                        "type": 17,
                        "components": [
                            [
                                "type": 10,
                                "content": "Code review complete"
                            ],
                            [
                                "type": 9,
                                "components": [
                                    [
                                        "type": 10,
                                        "content": "0 blockers found"
                                    ]
                                ],
                                "accessory": [
                                    "type": 10,
                                    "content": "Score: 10/10"
                                ]
                            ]
                        ]
                    ]
                ]
            ]
        ]

        let message = try XCTUnwrap(
            DiscordRPCClient.parseSingleMessage(from: payload, fallbackChannelId: "ch-fallback")
        )
        XCTAssertTrue(message.isBot)
        XCTAssertEqual(message.authorId, "bot-42")
        XCTAssertTrue(message.embeds.isEmpty)
        XCTAssertEqual(
            message.content,
            "Code review complete\n0 blockers found\nScore: 10/10"
        )
    }

    func testActiveMentionQueryAndCandidateFiltering() throws {
        // Query detection edge cases.
        let bareAt = try XCTUnwrap(DiscordRPCClient.activeMentionQuery(in: "@"))
        XCTAssertEqual(bareAt.query, "")
        XCTAssertEqual(String("@"[bareAt.range]), "@")

        let partial = try XCTUnwrap(DiscordRPCClient.activeMentionQuery(in: "@ma"))
        XCTAssertEqual(partial.query, "ma")
        XCTAssertEqual(String("@ma"[partial.range]), "@ma")

        let afterWord = try XCTUnwrap(DiscordRPCClient.activeMentionQuery(in: "halo @nur "))
        XCTAssertEqual(afterWord.query, "nur ")
        XCTAssertEqual(String("halo @nur "[afterWord.range]), "@nur ")

        XCTAssertNil(DiscordRPCClient.activeMentionQuery(in: "user@example.com"))
        XCTAssertNil(DiscordRPCClient.activeMentionQuery(in: "@line1\nline2"))
        XCTAssertNil(DiscordRPCClient.activeMentionQuery(in: "@" + String(repeating: "a", count: 33)))

        // Parse candidates including dedupe and bot flag.
        let parsedMentions = DiscordRPCClient.parseMentionedUsers(from: [
            ["id": "101", "username": "mamasss_dev", "global_name": "MAMASSSSSSS"],
            ["id": "101", "username": "duplicate_should_skip"],
            ["id": "102", "username": "amad_user", "display_name": "Amad"],
            ["id": "103", "username": "nur_syahfei", "global_name": "Nur Syahfei"],
            ["id": "104", "username": "marvin_bot", "global_name": "Marvin", "bot": true]
        ])
        XCTAssertEqual(parsedMentions.count, 4)

        // Empty query returns non-bots before bots followed by @everyone and @here.
        let emptyResults = DiscordRPCClient.filterMentionCandidates(parsedMentions, query: "")
        XCTAssertEqual(
            emptyResults.map(\.id),
            ["101", "102", "103", "104", "everyone", "here"]
        )
        XCTAssertEqual(emptyResults.last?.subtitle, "Notify online members")
        XCTAssertEqual(emptyResults.dropLast().last?.subtitle, "Notify everyone in this channel")

        // Prefix match ranks before substring match, and non-bot before bot within prefix.
        let maResults = DiscordRPCClient.filterMentionCandidates(parsedMentions, query: "ma")
        XCTAssertEqual(maResults.map(\.id), ["101", "104", "102"])

        // Trailing whitespace stays open only for strict prefix match (e.g. "Nur Syahfei").
        let nurSpaceResults = DiscordRPCClient.filterMentionCandidates(parsedMentions, query: afterWord.query)
        XCTAssertEqual(nurSpaceResults.map(\.id), ["103"])

        // Trailing whitespace closes popup immediately once mention is complete.
        let completedQuery = try XCTUnwrap(DiscordRPCClient.activeMentionQuery(in: "@MAMASSSSSSS "))
        XCTAssertTrue(
            DiscordRPCClient.filterMentionCandidates(parsedMentions, query: completedQuery.query).isEmpty
        )
    }

    func testApplyMentionReplacementsConvertsDisplayMentionsToSnowflakes() {
        let replacements: [String: String] = [
            "@Nur": "<@100000000000000001>",
            "@Nur Syahfei": "<@100000000000000002>",
            "@MAMASSSSSSS": "<@100000000000000003>"
        ]

        let input = "cc @Nur Syahfei, @Nur, @MAMASSSSSSS, and @everyone!"
        let resolved = DiscordRPCClient.applyMentionReplacements(in: input, replacements: replacements)
        XCTAssertEqual(
            resolved,
            "cc <@100000000000000002>, <@100000000000000001>, <@100000000000000003>, and @everyone!"
        )
    }

    func testParseComponentsV2ContainerCardsAccentColorAndLinkButtons() throws {
        let payload: [String: Any] = [
            "channel_id": "ch-code-review",
            "message": [
                "id": "m-kinerja-1",
                "content": "",
                "edited_timestamp": "2026-12-29T13:12:00Z",
                "timestamp": "2026-12-29T13:10:00Z",
                "author": [
                    "id": "bot-kinerja",
                    "username": "Kinerja APP",
                    "bot": true
                ],
                "mentions": [
                    [
                        "id": "777001",
                        "username": "andre_dev",
                        "global_name": "Andre Global",
                        "nick": "Andre"
                    ]
                ],
                "components": [
                    [
                        "type": 17,
                        "id": 100,
                        "accent_color": 15774258,
                        "components": [
                            [
                                "type": 10,
                                "id": 101,
                                "content": "-# ⚠️ Review Needs Work · logika-id/hubungin-web-app"
                            ],
                            [
                                "type": 10,
                                "id": 102,
                                "content": "### [#85 perf(hub): lazy-load ImageViewer, HandoverDialog, dan ChatInfoDrawer di chat [HUB-164]](https://github.com/logika-id/hubungin-web-app/pull/85)"
                            ],
                            [
                                "type": 10,
                                "id": 103,
                                "content": "**Author** <@777001>\n**Branch** `perf/hub-164-lazy-chat-dialogs-v2 → dev`\n**Cek** code\\_review"
                            ],
                            [
                                "type": 14,
                                "id": 104,
                                "divider": true,
                                "spacing": 2
                            ],
                            [
                                "type": 1,
                                "id": 105,
                                "components": [
                                    [
                                        "type": 2,
                                        "id": 106,
                                        "style": 5,
                                        "label": "Detail review",
                                        "url": "https://kinerja.venturo.id/detail/1"
                                    ],
                                    [
                                        "type": 2,
                                        "id": 107,
                                        "style": 5,
                                        "label": "Lihat PR",
                                        "url": "https://github.com/logika-id/hubungin-web-app/pull/85"
                                    ]
                                ]
                            ]
                        ]
                    ],
                    [
                        "type": 17,
                        "id": "card-merged",
                        "accentColor": "#23a55a",
                        "components": [
                            [
                                "type": 10,
                                "content": "-# ✅ PR Merged"
                            ]
                        ]
                    ]
                ]
            ]
        ]

        let message = try XCTUnwrap(
            DiscordRPCClient.parseSingleMessage(from: payload, fallbackChannelId: "ch-fallback")
        )
        XCTAssertTrue(message.isBot)
        XCTAssertTrue(message.isComponentsFallbackContent)
        XCTAssertTrue(message.isEdited)
        XCTAssertTrue(message.actionButtons.isEmpty)
        XCTAssertEqual(message.mentionedUsers.first?.displayName, "Andre")
        XCTAssertEqual(message.componentCards.count, 2)

        // Decimal string safety net in parseColorHex
        XCTAssertEqual(DiscordRPCClient.parseColorHex(from: "15774258"), "#F0B232")

        let firstCard = message.componentCards[0]
        XCTAssertEqual(firstCard.id, "100")
        XCTAssertEqual(firstCard.accentColorHex, "#F0B232")
        XCTAssertEqual(firstCard.blocks.count, 5)

        if case .text(let id0, let content0) = firstCard.blocks[0] {
            XCTAssertEqual(id0, "101")
            XCTAssertEqual(content0, "-# ⚠️ Review Needs Work · logika-id/hubungin-web-app")
        } else {
            XCTFail("Expected text block at index 0")
        }

        if case .text(_, let content1) = firstCard.blocks[1] {
            XCTAssertTrue(content1.contains("[HUB-164]"))
        } else {
            XCTFail("Expected text block at index 1")
        }

        if case .text(_, let content2) = firstCard.blocks[2] {
            XCTAssertTrue(content2.contains("**Author** @Andre"))
        } else {
            XCTFail("Expected text block at index 2 with resolved server nickname")
        }

        if case .separator(_, let showDivider, let largeSpacing) = firstCard.blocks[3] {
            XCTAssertTrue(showDivider)
            XCTAssertTrue(largeSpacing)
        } else {
            XCTFail("Expected separator block at index 3")
        }

        if case .buttons(_, let buttons) = firstCard.blocks[4] {
            XCTAssertEqual(buttons.count, 2)
            XCTAssertEqual(buttons[0].label, "Detail review")
            XCTAssertEqual(buttons[0].url?.absoluteString, "https://kinerja.venturo.id/detail/1")
            XCTAssertEqual(buttons[0].style, 5)
            XCTAssertTrue(buttons[0].isLink)
            XCTAssertEqual(buttons[1].label, "Lihat PR")
            XCTAssertEqual(buttons[1].url?.absoluteString, "https://github.com/logika-id/hubungin-web-app/pull/85")
            XCTAssertTrue(buttons[1].isLink)
        } else {
            XCTFail("Expected buttons block at index 4")
        }

        let secondCard = message.componentCards[1]
        XCTAssertEqual(secondCard.id, "card-merged")
        XCTAssertEqual(secondCard.accentColorHex, "#23A55A")

        // Classic message with explicit content + top-level ActionRow keeps isComponentsFallbackContent false.
        let classicPayload: [String: Any] = [
            "channel_id": "ch-classic",
            "message": [
                "id": "m-classic-1",
                "content": "Deployment finished!",
                "timestamp": "2026-12-29T13:15:00Z",
                "author": [
                    "id": "bot-deploy",
                    "username": "DeployBot",
                    "bot": true
                ],
                "components": [
                    [
                        "type": 1,
                        "components": [
                            [
                                "type": 2,
                                "style": 5,
                                "label": "View logs",
                                "url": "https://example.com/logs"
                            ]
                        ]
                    ]
                ]
            ]
        ]

        let classic = try XCTUnwrap(
            DiscordRPCClient.parseSingleMessage(from: classicPayload, fallbackChannelId: "ch-fallback")
        )
        XCTAssertFalse(classic.isComponentsFallbackContent)
        XCTAssertFalse(classic.isEdited)
        XCTAssertTrue(classic.componentCards.isEmpty)
        XCTAssertEqual(classic.actionButtons.count, 1)
        XCTAssertEqual(classic.actionButtons[0].label, "View logs")
        XCTAssertEqual(classic.actionButtons[0].url?.absoluteString, "https://example.com/logs")
    }

    func testDiscordMarkdownParserBlocksLinksInlineCodeMentionsAndEscapes() throws {
        // Subtext block
        let subtextBlocks = DiscordMarkdownParser.parseBlocks("-# ⚠️ Review Needs Work · logika-id/hubungin-web-app")
        XCTAssertEqual(
            subtextBlocks,
            [.subtext(spans: [DiscordMarkdownSpan(text: "⚠️ Review Needs Work · logika-id/hubungin-web-app")])]
        )

        // Heading level 3 with nested brackets in link label
        let prURL = try XCTUnwrap(URL(string: "https://github.com/logika-id/hubungin-web-app/pull/85"))
        let headingRaw = "### [#85 perf(hub): lazy-load ImageViewer, HandoverDialog, dan ChatInfoDrawer di chat [HUB-164]](https://github.com/logika-id/hubungin-web-app/pull/85)"
        let headingBlocks = DiscordMarkdownParser.parseBlocks(headingRaw)
        XCTAssertEqual(
            headingBlocks,
            [
                .heading(
                    level: 3,
                    spans: [
                        DiscordMarkdownSpan(
                            text: "#85 perf(hub): lazy-load ImageViewer, HandoverDialog, dan ChatInfoDrawer di chat [HUB-164]",
                            style: [],
                            linkURL: prURL
                        )
                    ]
                )
            ]
        )

        // Bold + mention (and verify email is NOT matched as mention)
        let authorSpans = DiscordMarkdownParser.parseInline("**Author** @Andre", mentionNames: ["Andre", "Nur Syahfei"])
        XCTAssertEqual(
            authorSpans,
            [
                DiscordMarkdownSpan(text: "Author", style: .bold),
                DiscordMarkdownSpan(text: " "),
                DiscordMarkdownSpan(text: "@Andre", style: .mention)
            ]
        )
        let emailSpans = DiscordMarkdownParser.parseInline("Contact user@example.com")
        XCTAssertEqual(emailSpans, [DiscordMarkdownSpan(text: "Contact user@example.com")])

        // Bold + inline code
        let branchSpans = DiscordMarkdownParser.parseInline("**Branch** `perf/hub-164-lazy-chat-dialogs-v2 → dev`")
        XCTAssertEqual(
            branchSpans,
            [
                DiscordMarkdownSpan(text: "Branch", style: .bold),
                DiscordMarkdownSpan(text: " "),
                DiscordMarkdownSpan(text: "perf/hub-164-lazy-chat-dialogs-v2 → dev", style: .code)
            ]
        )

        // Backslash escape inside unitalicized identifier
        let checkSpans = DiscordMarkdownParser.parseInline("**Cek** code\\_review")
        XCTAssertEqual(
            checkSpans,
            [
                DiscordMarkdownSpan(text: "Cek", style: .bold),
                DiscordMarkdownSpan(text: " code_review")
            ]
        )

        // Bold + link
        let detailURL = try XCTUnwrap(URL(string: "https://kinerja.venturo.id/detail/1"))
        let verdictSpans = DiscordMarkdownParser.parseInline("Verdict: **Needs Work** — [Full report](https://kinerja.venturo.id/detail/1)")
        XCTAssertEqual(
            verdictSpans,
            [
                DiscordMarkdownSpan(text: "Verdict: "),
                DiscordMarkdownSpan(text: "Needs Work", style: .bold),
                DiscordMarkdownSpan(text: " — "),
                DiscordMarkdownSpan(text: "Full report", linkURL: detailURL)
            ]
        )

        // Underline, strikethrough, italic, bare URL
        let bareURL = try XCTUnwrap(URL(string: "https://example.com/a"))
        let mixedSpans = DiscordMarkdownParser.parseInline("__underline__ ~~strike~~ *italic* https://example.com/a.")
        XCTAssertEqual(
            mixedSpans,
            [
                DiscordMarkdownSpan(text: "underline", style: .underline),
                DiscordMarkdownSpan(text: " "),
                DiscordMarkdownSpan(text: "strike", style: .strikethrough),
                DiscordMarkdownSpan(text: " "),
                DiscordMarkdownSpan(text: "italic", style: .italic),
                DiscordMarkdownSpan(text: " "),
                DiscordMarkdownSpan(text: "https://example.com/a", linkURL: bareURL),
                DiscordMarkdownSpan(text: ".")
            ]
        )

        // Quote and fenced code block
        let richBlocks = DiscordMarkdownParser.parseBlocks("> quoted line\n```swift\nlet x = 1\n```")
        XCTAssertEqual(
            richBlocks,
            [
                .quote(spans: [DiscordMarkdownSpan(text: "quoted line")]),
                .codeBlock(language: "swift", code: "let x = 1")
            ]
        )

        // Intra-word underscores stay plain, custom emoji unwraps cleanly
        let intraWordSpans = DiscordMarkdownParser.parseInline("my_var_name <:wave:123456>")
        XCTAssertEqual(intraWordSpans, [DiscordMarkdownSpan(text: "my_var_name :wave:")])
    }

    func testParseGuildAndChannelMentionCandidatesIncludesMembersVoiceStatesRepliesAndRoles() throws {
        let guildPayload: [String: Any] = [
            "members": [
                [
                    "nick": "Rani (Lead)",
                    "user": [
                        "id": "u-member-1",
                        "username": "rani_dev",
                        "global_name": "Rani",
                        "avatar": "av_rani"
                    ]
                ],
                [
                    "id": "u-member-2",
                    "username": "budi_flat",
                    "global_name": "Budi",
                    "bot": true
                ]
            ],
            "voice_states": [
                [
                    "nick": "Citra VC",
                    "user": [
                        "id": "u-vc-1",
                        "username": "citra",
                        "avatar": "av_citra"
                    ]
                ],
                [
                    "user": [
                        "id": "u-member-1",
                        "username": "rani_dev"
                    ]
                ]
            ],
            "roles": [
                [
                    "id": "g-123",
                    "name": "@everyone",
                    "mentionable": true
                ],
                [
                    "id": "r-hidden",
                    "name": "Hidden Role",
                    "mentionable": false,
                    "color": 0xFF0000
                ],
                [
                    "id": "r-eng",
                    "name": "Engineer",
                    "mentionable": true,
                    "color": 0x10B981
                ]
            ]
        ]

        let guildCandidates = DiscordRPCClient.parseGuildMentionCandidates(from: guildPayload, guildId: "g-123")
        XCTAssertEqual(
            guildCandidates.map(\.id),
            ["u-member-1", "u-member-2", "u-vc-1", "role:r-eng"]
        )
        XCTAssertEqual(guildCandidates[0].displayName, "Rani (Lead)")
        XCTAssertEqual(guildCandidates[0].wireToken, "<@u-member-1>")
        XCTAssertNotNil(guildCandidates[0].avatarURL)
        XCTAssertTrue(guildCandidates[1].isBot)
        XCTAssertEqual(guildCandidates[2].displayName, "Citra VC")

        let role = guildCandidates[3]
        XCTAssertTrue(role.isRole)
        XCTAssertEqual(role.displayName, "Engineer")
        XCTAssertEqual(role.wireToken, "<@&r-eng>")
        XCTAssertEqual(role.roleColorHex, "#10B981")
        XCTAssertEqual(role.subtitle, "Role")

        let channelPayload: [String: Any] = [
            "voice_states": [
                [
                    "nick": "Dina Voice",
                    "user": [
                        "id": "u-ch-vc",
                        "username": "dina",
                        "avatar": "av_dina"
                    ]
                ]
            ],
            "messages": [
                [
                    "id": "m-old",
                    "author": [
                        "id": "u-older",
                        "username": "older_user",
                        "global_name": "Older"
                    ],
                    "referenced_message": [
                        "author": [
                            "id": "u-replied",
                            "username": "replied_user",
                            "global_name": "Replied Target"
                        ],
                        "mentions": [
                            [
                                "id": "u-ref-mention",
                                "username": "ref_mentioned",
                                "global_name": "Ref Mentioned"
                            ]
                        ]
                    ]
                ],
                [
                    "id": "m-webhook-anon",
                    "webhook_id": "wh-555",
                    "author": [
                        "username": "Anon Hook",
                        "bot": true
                    ]
                ],
                [
                    "id": "m-webhook-same-id",
                    "webhook_id": "wh-777",
                    "author": [
                        "id": "wh-777",
                        "username": "Mirror Hook",
                        "bot": true
                    ]
                ],
                [
                    "id": "m-latest",
                    "author": [
                        "id": "u-latest",
                        "username": "latest_user",
                        "global_name": "Latest",
                        "avatar": "av_latest"
                    ],
                    "mentions": [
                        [
                            "id": "u-latest-mention",
                            "username": "latest_mention",
                            "global_name": "Latest Mention"
                        ]
                    ],
                    "interaction": [
                        "user": [
                            "id": "u-interactor",
                            "username": "slash_user",
                            "global_name": "Slash User"
                        ]
                    ],
                    "interaction_metadata": [
                        "user": [
                            "id": "u-meta-interactor",
                            "username": "meta_user",
                            "global_name": "Meta User"
                        ]
                    ]
                ]
            ]
        ]

        let channelCandidates = DiscordRPCClient.parseChannelMentionCandidates(from: channelPayload)
        XCTAssertEqual(
            channelCandidates.map(\.id),
            [
                "u-ch-vc",
                "u-latest",
                "u-latest-mention",
                "u-interactor",
                "u-meta-interactor",
                "u-older",
                "u-replied",
                "u-ref-mention"
            ]
        )
        XCTAssertFalse(channelCandidates.contains(where: { $0.id == "wh-555" || $0.id == "wh-777" }))
    }

    func testFilterMentionCandidatesStrictlyScopesToGuildAndExcludesDeletedUsers() {
        let localHuman = DiscordMentionCandidate(id: "g-1", displayName: "Andre", username: "andre_local")
        let localRole = DiscordMentionCandidate(id: "role:r1", displayName: "Android Team", username: "Android Team", isRole: true, roleColorHex: "#34D399")
        let localBot = DiscordMentionCandidate(id: "b-1", displayName: "AndroBot", username: "androbot", isBot: true)
        let subHuman = DiscordMentionCandidate(id: "g-2", displayName: "Blandine", username: "blandine")

        // Empty query orders guild humans -> roles -> bots -> @everyone -> @here.
        let emptyResults = DiscordRPCClient.filterMentionCandidates(
            [localBot, localRole, localHuman, subHuman],
            query: ""
        )
        XCTAssertEqual(
            emptyResults.map(\.id),
            ["g-1", "g-2", "role:r1", "b-1", "everyone", "here"]
        )
        XCTAssertEqual(localHuman.subtitle, "@andre_local")
        XCTAssertEqual(localRole.subtitle, "Role")

        // Non-empty query ranks by (matchRank, specialRank, roleRank, botRank, offset).
        let queryResults = DiscordRPCClient.filterMentionCandidates(
            [subHuman, localBot, localRole, localHuman],
            query: "and"
        )
        XCTAssertEqual(queryResults.map(\.id), ["g-1", "b-1", "role:r1", "g-2"])

        // Helper excludes Deleted User ghost accounts and deleted_user_* handles.
        XCTAssertTrue(DiscordRPCClient.isDeletedDiscordAccount(username: "Deleted User", displayName: "Someone"))
        XCTAssertTrue(DiscordRPCClient.isDeletedDiscordAccount(username: "  deleted user  ", displayName: "Nick"))
        XCTAssertTrue(DiscordRPCClient.isDeletedDiscordAccount(username: "deleted_user_9f8a7b", displayName: "Former Member"))
        XCTAssertTrue(DiscordRPCClient.isDeletedDiscordAccount(username: "anon_handle", displayName: "Deleted User"))
        XCTAssertFalse(DiscordRPCClient.isDeletedDiscordAccount(username: "andre_local", displayName: "Andre"))

        // parseGuildMentionCandidates excludes Deleted User / deleted_user_9f8a7b while keeping valid members.
        let guildPayload: [String: Any] = [
            "members": [
                ["user": ["id": "u-del-1", "username": "Deleted User", "global_name": "Deleted User"]],
                ["user": ["id": "u-del-2", "username": "deleted_user_9f8a7b", "global_name": "Old Ghost"]],
                ["user": ["id": "u-valid-1", "username": "rani_dev", "global_name": "Rani"]]
            ],
            "voice_states": [
                ["user": ["id": "u-del-3", "username": "deleted_user_1234", "global_name": "Voice Ghost"]],
                ["user": ["id": "u-valid-2", "username": "citra", "global_name": "Citra"]]
            ],
            "roles": [
                ["id": "r-eng", "name": "Engineer", "mentionable": true, "color": 0x10B981]
            ]
        ]
        let parsedGuild = DiscordRPCClient.parseGuildMentionCandidates(from: guildPayload, guildId: "g-1")
        XCTAssertEqual(parsedGuild.map(\.id), ["u-valid-1", "u-valid-2", "role:r-eng"])

        // parseChannelMentionCandidates excludes Deleted User / deleted_user_9f8a7b and harvests recipients.
        let channelPayload: [String: Any] = [
            "recipients": [
                ["id": "u-del-rec", "username": "deleted_user_9f8a7b", "global_name": "Ghost Recipient"],
                ["id": "u-rec-ok", "username": "dm_friend", "global_name": "DM Friend"]
            ],
            "messages": [
                [
                    "id": "m-1",
                    "author": ["id": "u-del-auth", "username": "Deleted User", "global_name": "Deleted User"],
                    "mentions": [
                        ["id": "u-del-ment", "username": "deleted_user_9f8a7b", "global_name": "Former"],
                        ["id": "u-valid-ment", "username": "budi", "global_name": "Budi"]
                    ]
                ]
            ]
        ]
        let parsedChannel = DiscordRPCClient.parseChannelMentionCandidates(from: channelPayload)
        XCTAssertEqual(parsedChannel.map(\.id), ["u-rec-ok", "u-valid-ment"])

        // parseMentionedUsers excludes Deleted User / deleted_user_9f8a7b while keeping valid users.
        let parsedMentions = DiscordRPCClient.parseMentionedUsers(from: [
            ["id": "u-del-1", "username": "Deleted User", "global_name": "Deleted User"],
            ["id": "u-del-2", "username": "deleted_user_9f8a7b", "global_name": "Former"],
            ["id": "u-del-3", "username": "valid_handle", "global_name": "Deleted User"],
            ["id": "u-ok", "username": "dina", "global_name": "Dina"]
        ])
        XCTAssertEqual(parsedMentions.map(\.id), ["u-ok"])
    }

    func testResolveOutgoingMentionsHandlesExplicitAndManualTypingSafely() {
        let candidates: [DiscordMentionCandidate] = [
            DiscordMentionCandidate(id: "101", displayName: "Andre", username: "andre_dev"),
            DiscordMentionCandidate(id: "102", displayName: "Galih", username: "galihsatrio"),
            DiscordMentionCandidate(id: "201", displayName: "Alex", username: "alex_one"),
            DiscordMentionCandidate(id: "202", displayName: "Alex", username: "alex_two"),
            DiscordMentionCandidate(id: "role:555", displayName: "Engineer", username: "Engineer", isRole: true),
            .everyone,
            .here
        ]

        let input = "Hi @andre, @galihsatrio, @Engineer! Email dev@andre.com, skip <@123>, keep @Alex ambiguous, resolve @alex_two, @everyone @here, and @ExplicitPick."
        let resolved = DiscordRPCClient.resolveOutgoingMentions(
            in: input,
            explicitReplacements: ["@ExplicitPick": "<@999>"],
            knownCandidates: candidates
        )

        XCTAssertEqual(
            resolved,
            "Hi <@101>, <@102>, <@&555>! Email dev@andre.com, skip <@123>, keep @Alex ambiguous, resolve <@202>, @everyone @here, and <@999>."
        )
    }

    func testIsMessageMentioningUserDistinguishesRegularUnreadFromMentions() {
        // Regular guild message with no mentions (flat dict).
        let regularFlat: [String: Any] = [
            "id": "m-1",
            "guild_id": "g-1",
            "content": "hello world",
            "mention_everyone": false,
            "mentions": []
        ]
        XCTAssertFalse(DiscordRPCClient.isMessageMentioningUser(in: regularFlat, currentUserId: "u-me"))

        // Message mentioning another user (flat dict).
        let otherMentionFlat: [String: Any] = [
            "id": "m-2",
            "guild_id": "g-1",
            "content": "hey <@u-other>",
            "mentions": [["id": "u-other", "username": "other"]]
        ]
        XCTAssertFalse(DiscordRPCClient.isMessageMentioningUser(in: otherMentionFlat, currentUserId: "u-me"))

        // Message directly mentioning current user (flat dict).
        let directMentionFlat: [String: Any] = [
            "id": "m-3",
            "guild_id": "g-1",
            "content": "hey <@u-me>",
            "mentions": [
                ["id": "u-other", "username": "other"],
                ["id": "u-me", "username": "me"]
            ]
        ]
        XCTAssertTrue(DiscordRPCClient.isMessageMentioningUser(in: directMentionFlat, currentUserId: "u-me"))

        // Message with mention_everyone: true (flat dict).
        let everyoneFlat: [String: Any] = [
            "id": "m-4",
            "guild_id": "g-1",
            "content": "@everyone standup",
            "mention_everyone": true
        ]
        XCTAssertTrue(DiscordRPCClient.isMessageMentioningUser(in: everyoneFlat, currentUserId: "u-me"))

        // Wrapped ["message": [...]] envelope cases.
        XCTAssertFalse(
            DiscordRPCClient.isMessageMentioningUser(in: ["message": regularFlat], currentUserId: "u-me")
        )
        XCTAssertFalse(
            DiscordRPCClient.isMessageMentioningUser(in: ["message": otherMentionFlat], currentUserId: "u-me")
        )
        XCTAssertTrue(
            DiscordRPCClient.isMessageMentioningUser(in: ["message": directMentionFlat], currentUserId: "u-me")
        )
        XCTAssertTrue(
            DiscordRPCClient.isMessageMentioningUser(in: ["message": everyoneFlat], currentUserId: "u-me")
        )

        // Nil / empty currentUserId still returns true for mention_everyone and false for user mentions.
        XCTAssertFalse(DiscordRPCClient.isMessageMentioningUser(in: directMentionFlat, currentUserId: nil))
        XCTAssertFalse(DiscordRPCClient.isMessageMentioningUser(in: directMentionFlat, currentUserId: "   "))
        XCTAssertTrue(DiscordRPCClient.isMessageMentioningUser(in: everyoneFlat, currentUserId: nil))
    }

    func testDiscordMarkdownLinkClassificationAndLineSplitting() throws {
        // 1. Pure bare URL
        let bareURLText = "https://t3themes.com/themes/neon-palms/"
        let bareURLSpans = DiscordMarkdownParser.parseInline(bareURLText)
        XCTAssertTrue(DiscordMarkdownParser.containsLink(in: bareURLSpans))
        XCTAssertEqual(
            DiscordMarkdownParser.singleLinkURL(in: bareURLSpans),
            URL(string: bareURLText)
        )

        // 2. Pure heading link with nested brackets
        let headingBlocks = DiscordMarkdownParser.parseBlocks(
            "### [#85 title [HUB-164]](https://github.com/org/repo/pull/85)"
        )
        guard case .heading(let level, let headingSpans) = headingBlocks.first else {
            XCTFail("Expected heading block, got \(String(describing: headingBlocks.first))")
            return
        }
        XCTAssertEqual(level, 3)
        XCTAssertTrue(DiscordMarkdownParser.containsLink(in: headingSpans))
        XCTAssertEqual(
            DiscordMarkdownParser.singleLinkURL(in: headingSpans),
            URL(string: "https://github.com/org/repo/pull/85")
        )

        // 3. Mixed line (plain + bold + link)
        let mixedSpans = DiscordMarkdownParser.parseInline(
            "Verdict: **Needs Work** — [Full report](https://example.com/r)"
        )
        XCTAssertTrue(DiscordMarkdownParser.containsLink(in: mixedSpans))
        XCTAssertNil(DiscordMarkdownParser.singleLinkURL(in: mixedSpans))

        // 4. Multi-line paragraph mixing plain, pure-link, and mixed lines
        let multiLine = """
        Summary of latest build
        https://t3themes.com/themes/neon-palms/
        Verdict: **Needs Work** — [Full report](https://example.com/r)
        """
        let paragraphBlocks = DiscordMarkdownParser.parseBlocks(multiLine)
        guard case .paragraph(let paraSpans) = paragraphBlocks.first else {
            XCTFail("Expected paragraph block, got \(String(describing: paragraphBlocks.first))")
            return
        }
        let splitLines = DiscordMarkdownParser.splitSpansByNewline(paraSpans)
        XCTAssertEqual(splitLines.count, 3)
        XCTAssertFalse(DiscordMarkdownParser.containsLink(in: splitLines[0]))
        XCTAssertNil(DiscordMarkdownParser.singleLinkURL(in: splitLines[0]))
        XCTAssertTrue(DiscordMarkdownParser.containsLink(in: splitLines[1]))
        XCTAssertEqual(
            DiscordMarkdownParser.singleLinkURL(in: splitLines[1]),
            URL(string: "https://t3themes.com/themes/neon-palms/")
        )
        XCTAssertTrue(DiscordMarkdownParser.containsLink(in: splitLines[2]))
        XCTAssertNil(DiscordMarkdownParser.singleLinkURL(in: splitLines[2]))

        // 5. Plain non-link text
        let plainSpans = DiscordMarkdownParser.parseInline("Just plain text with **bold** styling.")
        XCTAssertFalse(DiscordMarkdownParser.containsLink(in: plainSpans))
        XCTAssertNil(DiscordMarkdownParser.singleLinkURL(in: plainSpans))
    }

    func testParseDiscoveredThreadsAndMergePromotesOrphanToNestedParent() throws {
        let getChannelPayload: [String: Any] = [
            "messages": [
                [
                    "id": "m-1",
                    "thread": [
                        "id": "th-webhook",
                        "name": "Review Code Webhook 🚣",
                        "type": 11,
                        "position": 1,
                        "message_count": 7
                    ]
                ],
                [
                    "id": "m-2",
                    "type": 18,
                    "content": "Teams Comms",
                    "message_reference": [
                        "channel_id": "th-teams",
                        "guild_id": "g-venturo"
                    ]
                ],
                // Duplicate embedded thread missing message_count / parent_id should not clobber richer entry.
                [
                    "id": "m-3",
                    "thread": [
                        "id": "th-webhook",
                        "name": "Review Code Webhook 🚣",
                        "type": 11
                    ]
                ]
            ]
        ]

        let discoveredThreads = DiscordRPCClient.parseDiscoveredThreads(
            from: getChannelPayload,
            fallbackParentId: "ch-kinerja",
            fallbackGuildId: "g-venturo"
        )
        XCTAssertEqual(discoveredThreads.count, 2)
        XCTAssertEqual(discoveredThreads[0].id, "th-webhook")
        XCTAssertEqual(discoveredThreads[0].name, "Review Code Webhook 🚣")
        XCTAssertEqual(discoveredThreads[0].parentId, "ch-kinerja")
        XCTAssertEqual(discoveredThreads[0].guildId, "g-venturo")
        XCTAssertEqual(discoveredThreads[0].messageCount, 7)

        XCTAssertEqual(discoveredThreads[1].id, "th-teams")
        XCTAssertEqual(discoveredThreads[1].name, "Teams Comms")
        XCTAssertEqual(discoveredThreads[1].parentId, "ch-kinerja")
        XCTAssertEqual(discoveredThreads[1].guildId, "g-venturo")

        // Codable round-trip verification for per-guild persistence.
        let encoded = try JSONEncoder().encode(discoveredThreads)
        let decoded = try JSONDecoder().decode([DiscordChannelSummary].self, from: encoded)
        XCTAssertEqual(decoded, discoveredThreads)

        // Merge orphan copy of Review Code Webhook 🚣 (parentId == nil) with hydrated copy + parent # kinerja.
        let orphanCopy = DiscordChannelSummary(
            id: "th-webhook",
            guildId: "",
            name: "Review Code Webhook 🚣",
            type: 11,
            position: nil,
            parentId: nil,
            messageCount: nil
        )
        let generalChannel = DiscordChannelSummary(
            id: "ch-general",
            guildId: "g-venturo",
            name: "general",
            type: 0,
            position: 0,
            parentId: nil
        )
        let kinerjaChannel = DiscordChannelSummary(
            id: "ch-kinerja",
            guildId: "g-venturo",
            name: "kinerja",
            type: 0,
            position: 1,
            parentId: nil
        )

        let merged = DiscordRPCClient.mergeChannelSummaries(
            primary: [generalChannel, orphanCopy],
            discoveredChannels: [kinerjaChannel],
            discoveredThreads: discoveredThreads
        )

        let grouped = DiscordRPCClient.organizeThreadsByParent(from: merged)
        XCTAssertTrue(grouped.orphanThreads.isEmpty)
        let nested = try XCTUnwrap(grouped.threadsByParentId["ch-kinerja"])
        XCTAssertEqual(nested.map(\.id), ["th-webhook", "th-teams"])
        XCTAssertEqual(nested[0].guildId, "g-venturo")
        XCTAssertEqual(nested[0].parentId, "ch-kinerja")
        XCTAssertEqual(nested[0].messageCount, 7)
        XCTAssertEqual(nested[1].parentId, "ch-kinerja")

        let organized = DiscordRPCClient.organizeChannelSections(channels: merged)
        XCTAssertFalse(organized.sections.contains(where: { $0.id == "threads" || $0.title == "THREADS" }))
        XCTAssertTrue(organized.channels.contains(where: { $0.id == "ch-kinerja" }))
    }

    func testThreadParentRecoveryFromStarterMessageTitleAndSectionOrdering() throws {
        // 1. Recover parentId from type 21 THREAD_STARTER_MESSAGE message_reference.channel_id when parent_id is absent.
        let threadPayload: [String: Any] = [
            "id": "th-webhook",
            "name": "Review Code Webhook",
            "type": 11,
            "guild_id": "g-venturo",
            "messages": [
                [
                    "id": "m-normal",
                    "type": 0,
                    "content": "hello",
                    "message_reference": [
                        "channel_id": "ch-should-ignore"
                    ]
                ],
                [
                    "id": "m-self-ref",
                    "type": 21,
                    "message_reference": [
                        "channel_id": "th-webhook"
                    ]
                ],
                [
                    "id": "m-starter",
                    "type": 21,
                    "message_reference": [
                        "channel_id": "ch-kinerja"
                    ]
                ]
            ]
        ]
        let recovered = try XCTUnwrap(
            DiscordRPCClient.parseSingleChannelSummary(from: threadPayload, fallbackGuildId: "g-fallback")
        )
        XCTAssertEqual(recovered.parentId, "ch-kinerja")
        XCTAssertEqual(recovered.guildId, "g-venturo")

        // Existing parent_id takes precedence over starter message reference.
        var explicitParentPayload = threadPayload
        explicitParentPayload["parent_id"] = "ch-explicit"
        let explicit = try XCTUnwrap(
            DiscordRPCClient.parseSingleChannelSummary(from: explicitParentPayload, fallbackGuildId: "g-fallback")
        )
        XCTAssertEqual(explicit.parentId, "ch-explicit")

        // 2. extractParentChannelName(fromNotificationTitle:)
        XCTAssertEqual(
            DiscordRPCClient.extractParentChannelName(fromNotificationTitle: "#kinerja › Review Code Webhook"),
            "kinerja"
        )
        XCTAssertEqual(
            DiscordRPCClient.extractParentChannelName(fromNotificationTitle: "Code Reivew (#kinerja, VENTURO)"),
            "kinerja"
        )
        XCTAssertNil(
            DiscordRPCClient.extractParentChannelName(fromNotificationTitle: "Code Reivew (Review Code Webhook, VENTURO)")
        )
        XCTAssertNil(
            DiscordRPCClient.extractParentChannelName(fromNotificationTitle: "PR #85")
        )

        // 3. Flat section ordering places orphan THREADS right after TEXT CHANNELS and above VOICE CHANNELS.
        let flatChannels: [DiscordChannelSummary] = [
            DiscordChannelSummary(id: "vc-1", guildId: "g-1", name: "Lounge", type: 2, position: 0),
            DiscordChannelSummary(id: "ch-1", guildId: "g-1", name: "general", type: 0, position: 0),
            DiscordChannelSummary(id: "th-orphan", guildId: "g-1", name: "Orphan Thread", type: 11, position: 0, parentId: nil)
        ]
        let organized = DiscordRPCClient.organizeChannelSections(channels: flatChannels)
        XCTAssertEqual(organized.sections.map(\.id), ["text", "threads", "voice"])
        XCTAssertEqual(organized.sections.map(\.title), ["TEXT CHANNELS", "THREADS", "VOICE CHANNELS"])
        XCTAssertEqual(organized.channels.map(\.id), ["ch-1", "th-orphan", "vc-1"])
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
        XCTAssertTrue(script.contains("inVoice: inVoice"))
        XCTAssertTrue(script.contains("lastInVoice"))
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
