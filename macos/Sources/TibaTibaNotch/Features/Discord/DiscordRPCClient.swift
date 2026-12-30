import Darwin
import Foundation

public struct DiscordRPCStatus: Sendable, Equatable {
    public let isDesktopAppAvailable: Bool
    public let socketPath: String?
    public let lastCheckedAt: Date

    public init(
        isDesktopAppAvailable: Bool,
        socketPath: String? = nil,
        lastCheckedAt: Date = Date()
    ) {
        self.isDesktopAppAvailable = isDesktopAppAvailable
        self.socketPath = socketPath
        self.lastCheckedAt = lastCheckedAt
    }
}

public enum DiscordIPCOpcode: UInt32, Sendable {
    case handshake = 0
    case frame = 1
    case close = 2
    case ping = 3
    case pong = 4
}

public struct DiscordIPCFrame: Equatable, Sendable {
    public let opcode: DiscordIPCOpcode
    public let payload: Data

    public init(opcode: DiscordIPCOpcode, payload: Data) {
        self.opcode = opcode
        self.payload = payload
    }
}

public enum DiscordIPCEvent: Sendable {
    case frame(cmd: String?, evt: String?, dataJSON: Data?)
    case disconnected(String?)
}

public enum DiscordRPCError: LocalizedError, Sendable {
    case socketNotFound
    case notConnected
    case connectionClosed
    case timeout
    case rpcError(code: Int, message: String)
    case oauthFailed(String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .socketNotFound:
            return "Discord Desktop app is not running or its local IPC socket could not be found."
        case .notConnected:
            return "Not connected to Discord Desktop local RPC."
        case .connectionClosed:
            return "The connection to Discord Desktop closed."
        case .timeout:
            return "Timed out waiting for a response from Discord Desktop."
        case .rpcError(let code, let message):
            return "Discord RPC error (\(code)): \(message)"
        case .oauthFailed(let message):
            return "Discord OAuth failed: \(message)"
        case .invalidResponse:
            return "Received an invalid response from Discord Desktop."
        }
    }
}

/// Binary Unix domain socket Local IPC client for Discord Desktop Voice RPC.
public actor DiscordRPCClient {
    private static let socketRange = 0...9
    private static let headerSize = 8
    private static let maxPayloadSize: UInt32 = 16 * 1024 * 1024
    private static let tokenEndpoint = URL(string: "https://discord.com/api/oauth2/token")!
    private static let socketQueue = DispatchQueue.global(qos: .utility)

    private var eventHandler: (@Sendable (DiscordIPCEvent) -> Void)?
    private var transport: DiscordIPCTransport?
    private var readBuffer = Data()
    private var isSessionActive = false
    private var sessionGeneration: UInt64 = 0
    private var eventConsumerTask: Task<Void, Never>?

    private var pendingRequests: [String: CheckedContinuation<Data, Error>] = [:]
    private var pendingTimeoutTasks: [String: Task<Void, Never>] = [:]
    private var readyContinuation: CheckedContinuation<DiscordUserProfile?, Error>?
    private var readyTimeoutTask: Task<Void, Never>?

    public init() {}

    // MARK: - Socket Probe

    public func probe() async -> DiscordRPCStatus {
        await withCheckedContinuation { continuation in
            Self.socketQueue.async {
                let now = Date()
                for path in Self.candidateSocketPaths() {
                    if Self.isLiveUnixSocket(atPath: path) {
                        continuation.resume(
                            returning: DiscordRPCStatus(
                                isDesktopAppAvailable: true,
                                socketPath: path,
                                lastCheckedAt: now
                            )
                        )
                        return
                    }
                }
                continuation.resume(
                    returning: DiscordRPCStatus(
                        isDesktopAppAvailable: false,
                        socketPath: nil,
                        lastCheckedAt: now
                    )
                )
            }
        }
    }

    // MARK: - Pure Framing & Parsing Helpers

    public nonisolated static func encodeFrame(
        opcode: DiscordIPCOpcode,
        jsonObject: [String: Any]
    ) throws -> Data {
        let payload = try JSONSerialization.data(withJSONObject: jsonObject, options: [])
        return encodeFrame(opcode: opcode, payload: payload)
    }

    public nonisolated static func encodeFrame(
        opcode: DiscordIPCOpcode,
        payload: Data
    ) -> Data {
        var rawOpcode = opcode.rawValue.littleEndian
        var rawLength = UInt32(payload.count).littleEndian
        var frame = Data(capacity: headerSize + payload.count)
        withUnsafeBytes(of: &rawOpcode) { frame.append(contentsOf: $0) }
        withUnsafeBytes(of: &rawLength) { frame.append(contentsOf: $0) }
        frame.append(payload)
        return frame
    }

    public nonisolated static func decodeFrame(from buffer: inout Data) -> DiscordIPCFrame? {
        guard buffer.count >= headerSize else {
            return nil
        }

        let start = buffer.startIndex
        let rawOpcode = readUInt32LE(from: buffer, at: start)
        let payloadLength = readUInt32LE(from: buffer, at: start + 4)

        guard payloadLength <= maxPayloadSize else {
            return nil
        }

        let totalLength = headerSize + Int(payloadLength)
        guard buffer.count >= totalLength else {
            return nil
        }

        guard let opcode = DiscordIPCOpcode(rawValue: rawOpcode) else {
            return nil
        }

        let payloadStart = start + headerSize
        let payloadEnd = payloadStart + Int(payloadLength)
        let payload = Data(buffer[payloadStart..<payloadEnd])

        buffer.removeSubrange(start..<payloadEnd)
        return DiscordIPCFrame(opcode: opcode, payload: payload)
    }

    public nonisolated static func parseReadyUser(from json: [String: Any]) -> DiscordUserProfile? {
        let userDict: [String: Any]?
        if let data = json["data"] as? [String: Any],
           let nestedUser = data["user"] as? [String: Any] {
            userDict = nestedUser
        } else if let directUser = json["user"] as? [String: Any] {
            userDict = directUser
        } else if json["id"] != nil && json["username"] != nil {
            userDict = json
        } else {
            userDict = nil
        }

        guard let user = userDict,
              let id = nonEmptyString(user["id"]),
              let username = nonEmptyString(user["username"]) else {
            return nil
        }

        let displayName = nonEmptyString(user["global_name"])
            ?? nonEmptyString(user["display_name"])
            ?? username
        let avatarHash = nonEmptyString(user["avatar"])

        return DiscordUserProfile(
            id: id,
            username: username,
            displayName: displayName,
            avatarHash: avatarHash
        )
    }

    public nonisolated static func parseAuthenticatedScopes(from json: [String: Any]) -> [String] {
        let rawScopes: [String]?
        if let data = json["data"] as? [String: Any],
           let nested = data["scopes"] as? [String] {
            rawScopes = nested
        } else if let direct = json["scopes"] as? [String] {
            rawScopes = direct
        } else {
            rawScopes = nil
        }

        guard let scopes = rawScopes else {
            return []
        }

        return scopes
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    public nonisolated static func parseVoiceSettings(
        from data: [String: Any]
    ) -> (isMuted: Bool, isDeafened: Bool, inputVolume: Double, outputVolume: Double)? {
        let hasMute = data["mute"] is Bool
        let hasDeaf = data["deaf"] is Bool
        let inputDict = data["input"] as? [String: Any]
        let outputDict = data["output"] as? [String: Any]

        guard hasMute || hasDeaf || inputDict != nil || outputDict != nil else {
            return nil
        }

        let isMuted = (data["mute"] as? Bool) ?? false
        let isDeafened = (data["deaf"] as? Bool) ?? false
        let inputVolume = numericValue(inputDict?["volume"]) ?? 100.0
        let outputVolume = numericValue(outputDict?["volume"]) ?? 100.0

        return (
            isMuted: isMuted,
            isDeafened: isDeafened,
            inputVolume: inputVolume,
            outputVolume: outputVolume
        )
    }

    public nonisolated static func parseSelectedVoiceChannel(
        from data: [String: Any]
    ) -> DiscordVoiceState {
        let channelId = nonEmptyString(data["id"])
        let channelName = nonEmptyString(data["name"])
        guard channelId != nil || channelName != nil else {
            return .disconnected
        }

        let guildId = nonEmptyString(data["guild_id"])
        let guildName = nonEmptyString(data["guild_name"])

        var participants: [DiscordVoiceParticipant] = []
        if let rawVoiceStates = data["voice_states"] as? [[String: Any]] {
            participants.reserveCapacity(rawVoiceStates.count)
            for entry in rawVoiceStates {
                guard let user = entry["user"] as? [String: Any],
                      let userId = nonEmptyString(user["id"]) else {
                    continue
                }
                let username = nonEmptyString(user["username"]) ?? userId
                let displayName = nonEmptyString(entry["nick"])
                    ?? nonEmptyString(user["global_name"])
                    ?? nonEmptyString(user["display_name"])
                    ?? username

                let nestedState = entry["voice_state"] as? [String: Any]
                let isMuted = (nestedState?["mute"] as? Bool) ?? (entry["mute"] as? Bool) ?? false
                let isDeafened = (nestedState?["deaf"] as? Bool) ?? (entry["deaf"] as? Bool) ?? false
                let isSelfMuted = (nestedState?["self_mute"] as? Bool) ?? false
                let isSelfDeafened = (nestedState?["self_deaf"] as? Bool) ?? false

                participants.append(
                    DiscordVoiceParticipant(
                        id: userId,
                        username: username,
                        displayName: displayName,
                        isMuted: isMuted,
                        isDeafened: isDeafened,
                        isSelfMuted: isSelfMuted,
                        isSelfDeafened: isSelfDeafened
                    )
                )
            }
        }

        return DiscordVoiceState(
            isConnected: true,
            channelName: channelName,
            guildName: guildName,
            isMuted: false,
            isDeafened: false,
            channelId: channelId,
            guildId: guildId,
            participants: participants
        )
    }

    public nonisolated static func parseVoiceChannelIds(from data: [String: Any]) -> [String] {
        guard let rawChannels = data["channels"] as? [[String: Any]] else {
            return []
        }

        var result: [String] = []
        var seen: Set<String> = []
        result.reserveCapacity(rawChannels.count)

        for entry in rawChannels {
            guard let type = intValue(entry["type"]),
                  type == 2 || type == 13,
                  let id = nonEmptyString(entry["id"]),
                  seen.insert(id).inserted else {
                continue
            }
            result.append(id)
        }

        return result
    }

    // MARK: - Event Handler

    public func setEventHandler(_ handler: (@Sendable (DiscordIPCEvent) -> Void)?) {
        self.eventHandler = handler
    }

    // MARK: - Connection Lifecycle

    public func connect(clientId: String) async throws -> DiscordUserProfile? {
        let trimmedClientId = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedClientId.isEmpty else {
            throw DiscordRPCError.oauthFailed("Client ID is empty.")
        }

        teardownSession(reason: nil, emitEvent: false)
        try Task.checkCancellation()

        let openedFD = await Self.openFirstAvailableSocketAsync()
        if Task.isCancelled {
            if let fd = openedFD {
                close(fd)
            }
            throw CancellationError()
        }
        guard let fd = openedFD else {
            throw DiscordRPCError.socketNotFound
        }

        sessionGeneration &+= 1
        let generation = sessionGeneration
        readBuffer.removeAll(keepingCapacity: true)
        isSessionActive = true

        let newTransport = DiscordIPCTransport(fd: fd)
        self.transport = newTransport

        var streamContinuation: AsyncStream<TransportEvent>.Continuation?
        let stream = AsyncStream<TransportEvent> { continuation in
            streamContinuation = continuation
        }
        let continuation = streamContinuation
        eventConsumerTask = Task { [weak self] in
            for await event in stream {
                guard let self = self else { break }
                switch event {
                case .data(let chunk):
                    await self.handleIncomingData(chunk, generation: generation)
                case .closed(let errorMessage):
                    await self.handleTransportClosed(message: errorMessage, generation: generation)
                }
            }
        }

        newTransport.startReading(
            onData: { chunk in
                continuation?.yield(.data(chunk))
            },
            onClose: { errorMessage in
                continuation?.yield(.closed(errorMessage))
                continuation?.finish()
            }
        )

        let handshakePayload: [String: Any] = [
            "v": 1,
            "client_id": trimmedClientId
        ]

        do {
            try Task.checkCancellation()
            let handshakeFrame = try Self.encodeFrame(opcode: .handshake, jsonObject: handshakePayload)
            guard newTransport.send(handshakeFrame) else {
                throw DiscordRPCError.connectionClosed
            }
        } catch {
            teardownSession(reason: nil, emitEvent: false, expectedGeneration: generation)
            throw error
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    self.teardownSession(reason: nil, emitEvent: false, expectedGeneration: generation)
                    continuation.resume(throwing: CancellationError())
                    return
                }
                self.readyContinuation = continuation
                self.readyTimeoutTask?.cancel()
                self.readyTimeoutTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 15_000_000_000)
                    guard !Task.isCancelled else { return }
                    await self?.failReadyIfPending(with: DiscordRPCError.timeout, generation: generation)
                }
            }
        } onCancel: {
            Task { await self.closeConnection() }
        }
    }

    public func closeConnection() async {
        teardownSession(reason: nil, emitEvent: false)
    }

    public func sendRequestData(
        cmd: String,
        argsJSON: Data? = nil,
        evt: String? = nil,
        timeoutSeconds: TimeInterval = 30.0
    ) async throws -> Data {
        try Task.checkCancellation()

        guard isSessionActive, let activeTransport = transport else {
            throw DiscordRPCError.notConnected
        }

        let argsObject: Any
        if let argsJSON = argsJSON {
            argsObject = try JSONSerialization.jsonObject(with: argsJSON)
        } else {
            argsObject = [String: Any]()
        }

        let nonce = UUID().uuidString
        var payload: [String: Any] = [
            "cmd": cmd,
            "args": argsObject,
            "nonce": nonce
        ]
        if let evt = evt {
            payload["evt"] = evt
        }

        let frameData = try Self.encodeFrame(opcode: .frame, jsonObject: payload)
        let generation = sessionGeneration

        try Task.checkCancellation()

        let responseData = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                guard self.isSessionActive, self.sessionGeneration == generation else {
                    continuation.resume(throwing: DiscordRPCError.connectionClosed)
                    return
                }

                self.pendingRequests[nonce] = continuation
                self.pendingTimeoutTasks[nonce] = Task { [weak self] in
                    let clampedSeconds = max(1.0, timeoutSeconds)
                    let nanos = UInt64(clampedSeconds * 1_000_000_000)
                    try? await Task.sleep(nanoseconds: nanos)
                    guard !Task.isCancelled else { return }
                    await self?.failPendingRequest(
                        nonce: nonce,
                        error: DiscordRPCError.timeout,
                        generation: generation
                    )
                }

                if !activeTransport.send(frameData) {
                    self.pendingTimeoutTasks.removeValue(forKey: nonce)?.cancel()
                    self.pendingRequests.removeValue(forKey: nonce)
                    continuation.resume(throwing: DiscordRPCError.connectionClosed)
                }
            }
        } onCancel: {
            Task { await self.cancelPendingRequest(nonce: nonce) }
        }

        guard let parsed = try? JSONSerialization.jsonObject(with: responseData) as? [String: Any] else {
            throw DiscordRPCError.invalidResponse
        }

        if let responseEvt = parsed["evt"] as? String, responseEvt == "ERROR" {
            let errorData = parsed["data"] as? [String: Any]
            let code = (errorData?["code"] as? Int) ?? -1
            let message = (errorData?["message"] as? String) ?? "Unknown Discord RPC error"
            throw DiscordRPCError.rpcError(code: code, message: message)
        }

        return responseData
    }

    // MARK: - OAuth2 Token Helpers

    public nonisolated static func exchangeAuthorizationCode(
        code: String,
        clientId: String,
        clientSecret: String,
        redirectURI: String
    ) async throws -> (accessToken: String, refreshToken: String?) {
        var params: [(String, String)] = [
            ("client_id", clientId.trimmingCharacters(in: .whitespacesAndNewlines)),
            ("client_secret", clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)),
            ("grant_type", "authorization_code"),
            ("code", code)
        ]
        let trimmedRedirectURI = redirectURI.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedRedirectURI.isEmpty {
            params.append(("redirect_uri", trimmedRedirectURI))
        }
        return try await performTokenRequest(parameters: params)
    }

    public nonisolated static func refreshAccessToken(
        refreshToken: String,
        clientId: String,
        clientSecret: String
    ) async throws -> (accessToken: String, refreshToken: String?) {
        let params: [(String, String)] = [
            ("client_id", clientId.trimmingCharacters(in: .whitespacesAndNewlines)),
            ("client_secret", clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)),
            ("grant_type", "refresh_token"),
            ("refresh_token", refreshToken)
        ]
        return try await performTokenRequest(parameters: params)
    }

    private nonisolated static func performTokenRequest(
        parameters: [(String, String)]
    ) async throws -> (accessToken: String, refreshToken: String?) {
        var request = URLRequest(url: tokenEndpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 20.0
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = formURLEncode(parameters).data(using: .utf8)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw DiscordRPCError.oauthFailed(error.localizedDescription)
        }

        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]

        guard (200..<300).contains(statusCode) else {
            let description = nonEmptyString(json["error_description"])
                ?? nonEmptyString(json["error"])
                ?? "HTTP \(statusCode)"
            throw DiscordRPCError.oauthFailed(description)
        }

        guard let accessToken = nonEmptyString(json["access_token"]) else {
            throw DiscordRPCError.oauthFailed("Missing access_token in response.")
        }
        let refreshToken = nonEmptyString(json["refresh_token"])
        return (accessToken: accessToken, refreshToken: refreshToken)
    }

    private nonisolated static func formURLEncode(_ pairs: [(String, String)]) -> String {
        pairs.map { key, value in
            "\(percentEncodeFormComponent(key))=\(percentEncodeFormComponent(value))"
        }.joined(separator: "&")
    }

    private nonisolated static func percentEncodeFormComponent(_ string: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return string.addingPercentEncoding(withAllowedCharacters: allowed) ?? string
    }

    // MARK: - Internal Frame Handling

    private func handleIncomingData(_ chunk: Data, generation: UInt64) {
        guard generation == sessionGeneration, isSessionActive else {
            return
        }

        readBuffer.append(chunk)

        while generation == sessionGeneration, isSessionActive {
            if readBuffer.count >= Self.headerSize {
                let start = readBuffer.startIndex
                let rawOpcode = Self.readUInt32LE(from: readBuffer, at: start)
                let length = Self.readUInt32LE(from: readBuffer, at: start + 4)
                if length > Self.maxPayloadSize || DiscordIPCOpcode(rawValue: rawOpcode) == nil {
                    teardownSession(
                        reason: "Protocol framing error",
                        emitEvent: true,
                        expectedGeneration: generation
                    )
                    return
                }
            }

            guard let frame = Self.decodeFrame(from: &readBuffer) else {
                break
            }
            if !processFrame(frame, generation: generation) {
                return
            }
        }
    }

    private func processFrame(_ frame: DiscordIPCFrame, generation: UInt64) -> Bool {
        switch frame.opcode {
        case .ping:
            let pong = Self.encodeFrame(opcode: .pong, payload: frame.payload)
            _ = transport?.send(pong)
            return true

        case .pong:
            return true

        case .close:
            let reason = parseCloseReason(from: frame.payload)
            teardownSession(reason: reason, emitEvent: true, expectedGeneration: generation)
            return false

        case .handshake, .frame:
            guard let object = try? JSONSerialization.jsonObject(with: frame.payload) as? [String: Any] else {
                return true
            }

            let cmd = object["cmd"] as? String
            let evt = object["evt"] as? String
            let nonce = object["nonce"] as? String

            if evt == "READY" {
                let user = Self.parseReadyUser(from: object)
                resolveReadyIfPending(user: user)
            } else if evt == "ERROR", let pendingReady = readyContinuation, nonce == nil {
                readyTimeoutTask?.cancel()
                readyTimeoutTask = nil
                readyContinuation = nil
                let errorData = object["data"] as? [String: Any]
                let code = (errorData?["code"] as? Int) ?? -1
                let message = (errorData?["message"] as? String) ?? "Handshake rejected"
                pendingReady.resume(throwing: DiscordRPCError.rpcError(code: code, message: message))
            }

            if let nonce = nonce, let continuation = pendingRequests.removeValue(forKey: nonce) {
                pendingTimeoutTasks.removeValue(forKey: nonce)?.cancel()
                continuation.resume(returning: frame.payload)
                return true
            }

            guard generation == sessionGeneration else { return false }
            var dataJSON: Data? = nil
            if let dataObject = object["data"] {
                if dataObject is NSNull {
                    dataJSON = nil
                } else {
                    dataJSON = try? JSONSerialization.data(withJSONObject: dataObject, options: [])
                }
            }
            eventHandler?(.frame(cmd: cmd, evt: evt, dataJSON: dataJSON))
            return true
        }
    }

    private func handleTransportClosed(message: String?, generation: UInt64) {
        teardownSession(reason: message, emitEvent: true, expectedGeneration: generation)
    }

    private func teardownSession(
        reason: String?,
        emitEvent: Bool,
        expectedGeneration: UInt64? = nil
    ) {
        if let expected = expectedGeneration, expected != sessionGeneration {
            return
        }
        guard isSessionActive || transport != nil || readyContinuation != nil || !pendingRequests.isEmpty else {
            return
        }

        isSessionActive = false
        sessionGeneration &+= 1

        eventConsumerTask?.cancel()
        eventConsumerTask = nil

        let activeTransport = transport
        transport = nil
        activeTransport?.stop()

        readBuffer.removeAll(keepingCapacity: false)

        let closeError = DiscordRPCError.connectionClosed

        readyTimeoutTask?.cancel()
        readyTimeoutTask = nil
        if let continuation = readyContinuation {
            readyContinuation = nil
            continuation.resume(throwing: closeError)
        }

        for (_, task) in pendingTimeoutTasks {
            task.cancel()
        }
        pendingTimeoutTasks.removeAll()

        let requests = pendingRequests
        pendingRequests.removeAll()
        for (_, continuation) in requests {
            continuation.resume(throwing: closeError)
        }

        if emitEvent {
            eventHandler?(.disconnected(reason))
        }
    }

    private func resolveReadyIfPending(user: DiscordUserProfile?) {
        readyTimeoutTask?.cancel()
        readyTimeoutTask = nil
        if let continuation = readyContinuation {
            readyContinuation = nil
            continuation.resume(returning: user)
        }
    }

    private func failReadyIfPending(with error: Error, generation: UInt64) {
        guard generation == sessionGeneration else { return }
        readyTimeoutTask?.cancel()
        readyTimeoutTask = nil
        if let continuation = readyContinuation {
            readyContinuation = nil
            continuation.resume(throwing: error)
        }
    }

    private func failPendingRequest(nonce: String, error: Error, generation: UInt64) {
        guard generation == sessionGeneration else { return }
        pendingTimeoutTasks.removeValue(forKey: nonce)?.cancel()
        if let continuation = pendingRequests.removeValue(forKey: nonce) {
            continuation.resume(throwing: error)
        }
    }

    private func cancelPendingRequest(nonce: String) {
        pendingTimeoutTasks.removeValue(forKey: nonce)?.cancel()
        if let continuation = pendingRequests.removeValue(forKey: nonce) {
            continuation.resume(throwing: CancellationError())
        }
    }

    private func parseCloseReason(from payload: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any] else {
            return nil
        }
        return Self.nonEmptyString(object["message"])
    }

    // MARK: - Socket Discovery & POSIX Helpers

    private nonisolated static func openFirstAvailableSocketAsync() async -> Int32? {
        await withCheckedContinuation { continuation in
            socketQueue.async {
                continuation.resume(returning: openFirstAvailableSocket())
            }
        }
    }

    private nonisolated static func candidateSocketPaths() -> [String] {
        var paths: [String] = []
        for directory in candidateDirectories() {
            for index in socketRange {
                paths.append("\(directory)/discord-ipc-\(index)")
            }
        }
        return paths
    }

    private nonisolated static func candidateDirectories() -> [String] {
        var candidates: [String] = []
        if let envTmp = ProcessInfo.processInfo.environment["TMPDIR"], !envTmp.isEmpty {
            candidates.append(normalizeDirectory(envTmp))
        }
        let nsTmp = NSTemporaryDirectory()
        if !nsTmp.isEmpty {
            candidates.append(normalizeDirectory(nsTmp))
        }
        candidates.append("/tmp")

        var unique: [String] = []
        var seen: Set<String> = []
        for dir in candidates where !dir.isEmpty && seen.insert(dir).inserted {
            unique.append(dir)
        }
        return unique
    }

    private nonisolated static func normalizeDirectory(_ path: String) -> String {
        var trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.count > 1 && trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }

    private nonisolated static func openFirstAvailableSocket() -> Int32? {
        for path in candidateSocketPaths() {
            if let fd = connectUnixSocket(atPath: path, timeoutMs: 1500) {
                return fd
            }
        }
        return nil
    }

    private nonisolated static func isLiveUnixSocket(atPath path: String) -> Bool {
        guard let fd = connectUnixSocket(atPath: path, timeoutMs: 300) else {
            return false
        }
        close(fd)
        return true
    }

    private nonisolated static func connectUnixSocket(atPath path: String, timeoutMs: Int32) -> Int32? {
        var fileStat = stat()
        guard stat(path, &fileStat) == 0 else {
            return nil
        }
        guard (fileStat.st_mode & S_IFMT) == S_IFSOCK else {
            return nil
        }

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)

        let pathBytes = path.utf8CString
        let maxLength = MemoryLayout.size(ofValue: address.sun_path)
        guard pathBytes.count <= maxLength else {
            return nil
        }

        withUnsafeMutableBytes(of: &address.sun_path) { rawBuffer in
            pathBytes.withUnsafeBytes { sourceBytes in
                rawBuffer.copyMemory(from: sourceBytes)
            }
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            return nil
        }

        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        let existingFlags = fcntl(fd, F_GETFL, 0)
        guard existingFlags >= 0, fcntl(fd, F_SETFL, existingFlags | O_NONBLOCK) == 0 else {
            close(fd)
            return nil
        }

        let addrLength = socklen_t(MemoryLayout.size(ofValue: address))
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockAddrPointer in
                Darwin.connect(fd, sockAddrPointer, addrLength)
            }
        }

        if result == 0 {
            return fd
        }

        let code = errno
        if code == EISCONN {
            return fd
        }
        guard code == EINPROGRESS else {
            close(fd)
            return nil
        }

        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let pollResult = Darwin.poll(&pfd, 1, timeoutMs)
        guard pollResult > 0 else {
            close(fd)
            return nil
        }

        var socketError: Int32 = 0
        var errorLen = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &errorLen) == 0, socketError == 0 else {
            close(fd)
            return nil
        }

        return fd
    }

    // MARK: - Utilities

    private nonisolated static func readUInt32LE(from data: Data, at index: Data.Index) -> UInt32 {
        let b0 = UInt32(data[index])
        let b1 = UInt32(data[index + 1]) << 8
        let b2 = UInt32(data[index + 2]) << 16
        let b3 = UInt32(data[index + 3]) << 24
        return b0 | b1 | b2 | b3
    }

    private nonisolated static func nonEmptyString(_ raw: Any?) -> String? {
        guard let string = raw as? String else { return nil }
        return nonEmptyTrimmed(string)
    }

    private nonisolated static func nonEmptyTrimmed(_ string: String) -> String? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private nonisolated static func intValue(_ raw: Any?) -> Int? {
        if let value = raw as? Int {
            return value
        }
        if let value = raw as? NSNumber {
            return value.intValue
        }
        return nil
    }

    private nonisolated static func numericValue(_ raw: Any?) -> Double? {
        if let value = raw as? Double {
            return value
        }
        if let value = raw as? Float {
            return Double(value)
        }
        if let value = raw as? Int {
            return Double(value)
        }
        if let value = raw as? NSNumber {
            return value.doubleValue
        }
        return nil
    }
}

// MARK: - Dedicated Poll-Based Unix Socket Transport

private enum TransportEvent: Sendable {
    case data(Data)
    case closed(String?)
}

/// Owns a connected Unix domain socket fd and performs poll()-based reads on a dedicated serial queue
/// (never blocking Swift's cooperative thread pool).
private final class DiscordIPCTransport: @unchecked Sendable {
    private static let writeTimeoutNanoseconds: UInt64 = 5_000_000_000

    private let lock = NSLock()
    private let readQueue = DispatchQueue(
        label: "com.tibatibangoding.tibatibanotch.discord-ipc",
        qos: .userInitiated
    )

    private var socketFD: Int32
    private var wakeReadFD: Int32 = -1
    private var wakeWriteFD: Int32 = -1
    private var stopped = false
    private var started = false

    init(fd: Int32) {
        self.socketFD = fd

        var wakeFDs: [Int32] = [-1, -1]
        if pipe(&wakeFDs) == 0 {
            self.wakeReadFD = wakeFDs[0]
            self.wakeWriteFD = wakeFDs[1]
            let readFlags = fcntl(self.wakeReadFD, F_GETFL, 0)
            if readFlags >= 0 {
                _ = fcntl(self.wakeReadFD, F_SETFL, readFlags | O_NONBLOCK)
            }
            let writeFlags = fcntl(self.wakeWriteFD, F_GETFL, 0)
            if writeFlags >= 0 {
                _ = fcntl(self.wakeWriteFD, F_SETFL, writeFlags | O_NONBLOCK)
            }
        }
    }

    deinit {
        stop()
    }

    func startReading(
        onData: @escaping @Sendable (Data) -> Void,
        onClose: @escaping @Sendable (String?) -> Void
    ) {
        lock.lock()
        guard !started, !stopped, socketFD >= 0 else {
            lock.unlock()
            return
        }
        started = true
        let fd = socketFD
        let wakeFD = wakeReadFD
        lock.unlock()

        // Strong capture ensures descriptors are always closed even if stop() runs before this executes.
        readQueue.async {
            self.runReadLoop(fd: fd, wakeFD: wakeFD, onData: onData, onClose: onClose)
        }
    }

    func send(_ data: Data) -> Bool {
        guard !data.isEmpty else { return true }

        let deadline = DispatchTime.now().uptimeNanoseconds &+ Self.writeTimeoutNanoseconds
        var totalWritten = 0
        let totalBytes = data.count

        while totalWritten < totalBytes {
            if DispatchTime.now().uptimeNanoseconds >= deadline {
                return false
            }

            lock.lock()
            let fd = socketFD
            let isStopped = stopped
            guard !isStopped, fd >= 0 else {
                lock.unlock()
                return false
            }

            let written: Int = data.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else { return -1 }
                let ptr = base.advanced(by: totalWritten)
                return Darwin.write(fd, ptr, totalBytes - totalWritten)
            }
            let err = errno
            lock.unlock()

            if written > 0 {
                totalWritten += written
            } else if written == -1 && err == EINTR {
                continue
            } else if written == -1 && (err == EAGAIN || err == EWOULDBLOCK) {
                let now = DispatchTime.now().uptimeNanoseconds
                if now >= deadline {
                    return false
                }
                let remainingMs = Int32(min(Int64(250), max(Int64(1), Int64((deadline - now) / 1_000_000))))
                var pfd = pollfd(fd: fd, events: Int16(POLLOUT | POLLERR | POLLHUP), revents: 0)
                let res = Darwin.poll(&pfd, 1, remainingMs)
                if res < 0 {
                    if errno == EINTR {
                        continue
                    }
                    return false
                }
                if (pfd.revents & Int16(POLLERR | POLLHUP | POLLNVAL)) != 0 {
                    return false
                }
            } else {
                return false
            }
        }

        return true
    }

    func stop() {
        lock.lock()
        if stopped {
            lock.unlock()
            return
        }
        stopped = true
        let fd = socketFD
        let wakeRead = wakeReadFD
        let wakeWrite = wakeWriteFD
        let shouldCloseImmediately = !started
        if shouldCloseImmediately {
            socketFD = -1
            wakeReadFD = -1
            wakeWriteFD = -1
        }
        lock.unlock()

        if wakeWrite >= 0 {
            var byte: UInt8 = 1
            _ = Darwin.write(wakeWrite, &byte, 1)
        }
        if fd >= 0 {
            _ = Darwin.shutdown(fd, SHUT_RDWR)
        }

        if shouldCloseImmediately {
            if fd >= 0 { close(fd) }
            if wakeRead >= 0 { close(wakeRead) }
            if wakeWrite >= 0 { close(wakeWrite) }
        }
    }

    private func runReadLoop(
        fd: Int32,
        wakeFD: Int32,
        onData: @escaping @Sendable (Data) -> Void,
        onClose: @escaping @Sendable (String?) -> Void
    ) {
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        var closeReason: String? = nil

        defer {
            let wasStopped = isStopped()
            closeAllDescriptors()
            if !wasStopped {
                onClose(closeReason)
            }
        }

        while !isStopped() {
            var descriptors: [pollfd] = [
                pollfd(fd: fd, events: Int16(POLLIN | POLLERR | POLLHUP), revents: 0)
            ]
            if wakeFD >= 0 {
                descriptors.append(pollfd(fd: wakeFD, events: Int16(POLLIN), revents: 0))
            }

            let count = nfds_t(descriptors.count)
            let timeoutMs: Int32 = wakeFD >= 0 ? -1 : 250
            let pollResult = descriptors.withUnsafeMutableBufferPointer { buf in
                Darwin.poll(buf.baseAddress, count, timeoutMs)
            }

            if pollResult < 0 {
                if errno == EINTR {
                    continue
                }
                closeReason = "IPC socket poll failed."
                break
            }

            if pollResult == 0 {
                continue
            }

            if descriptors.count > 1 && (descriptors[1].revents & Int16(POLLIN)) != 0 {
                break
            }

            let socketEvents = descriptors[0].revents
            if (socketEvents & Int16(POLLIN)) != 0 {
                let bytesRead = buffer.withUnsafeMutableBytes { rawBuffer -> Int in
                    guard let base = rawBuffer.baseAddress else { return -1 }
                    return Darwin.read(fd, base, rawBuffer.count)
                }

                if bytesRead > 0 {
                    onData(Data(buffer[0..<bytesRead]))
                } else if bytesRead == 0 {
                    closeReason = nil
                    break
                } else {
                    let err = errno
                    if err == EAGAIN || err == EWOULDBLOCK || err == EINTR {
                        continue
                    }
                    closeReason = "IPC socket read error."
                    break
                }
            } else if (socketEvents & Int16(POLLERR | POLLHUP | POLLNVAL)) != 0 {
                closeReason = nil
                break
            }
        }
    }

    private func isStopped() -> Bool {
        lock.lock()
        let value = stopped
        lock.unlock()
        return value
    }

    private func closeAllDescriptors() {
        lock.lock()
        stopped = true
        let fd = socketFD
        let wakeRead = wakeReadFD
        let wakeWrite = wakeWriteFD
        socketFD = -1
        wakeReadFD = -1
        wakeWriteFD = -1
        lock.unlock()

        if fd >= 0 { close(fd) }
        if wakeRead >= 0 { close(wakeRead) }
        if wakeWrite >= 0 { close(wakeWrite) }
    }
}
