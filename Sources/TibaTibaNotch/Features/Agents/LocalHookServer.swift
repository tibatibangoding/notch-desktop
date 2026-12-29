import CryptoKit
import Foundation
import Network

public enum LocalHookServerError: Error, LocalizedError, Sendable {
    case invalidPort(UInt16)
    case listenerFailed(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .invalidPort(let port):
            return "Invalid hook server port: \(port)"
        case .listenerFailed(let message):
            return "Hook server failed to start: \(message)"
        case .cancelled:
            return "Hook server startup was cancelled"
        }
    }
}

public actor LocalHookServer {
    public typealias IncomingRequestHandler = @Sendable (AgentRequest) async -> AgentDecision
    public typealias ListPendingHandler = @Sendable () async -> [AgentRequest]
    public typealias RespondDecisionHandler = @Sendable (AgentDecision) async -> Bool
    public typealias YTMusicUpdateHandler = @Sendable (YTMusicBridgePayload) async -> [String]
    public typealias YTMusicWaitCommandHandler = @Sendable () async -> [String]
    public typealias StatusHandler = @Sendable (Bool, UInt16) -> Void

    public private(set) var boundPort: UInt16 = 0
    public private(set) var isRunning: Bool = false

    private var bearerToken: String = ""
    private var listener: NWListener?
    private var pendingStartResumeBox: StartResumeBox?
    private let listenerQueue = DispatchQueue(
        label: "com.tibatibangoding.tibatibanotch.hookserver.listener",
        qos: .userInitiated
    )

    private var activeHTTPConnections: [UUID: ConnectionBox] = [:]
    private var wsClients: [UUID: ConnectionBox] = [:]
    private var connectionTasks: [UUID: Task<Void, Never>] = [:]

    private let jsonEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private var onIncomingRequest: IncomingRequestHandler?
    private var onListPending: ListPendingHandler?
    private var onRespondDecision: RespondDecisionHandler?
    private var onYTMusicUpdate: YTMusicUpdateHandler?
    private var onYTMusicWaitCommand: YTMusicWaitCommandHandler?
    private var onStatusChange: StatusHandler?

    private static let maxHTTPHeaderBytes = 64 * 1024
    private static let maxHTTPBodyBytes = 10 * 1024 * 1024
    private static let maxActiveHTTPConnections = 64
    private static let maxWebSocketClients = 16
    private static let receiveChunkSize = 64 * 1024
    private static let httpReadTimeoutNanoseconds: UInt64 = 15_000_000_000
    private static let listenerStartTimeoutNanoseconds: UInt64 = 5_000_000_000
    private static let webSocketGUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

    public init() {}

    // MARK: - Configuration

    public func setBearerToken(_ token: String) {
        bearerToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func setHandlers(
        onIncomingRequest: IncomingRequestHandler? = nil,
        onListPending: ListPendingHandler? = nil,
        onRespondDecision: RespondDecisionHandler? = nil,
        onYTMusicUpdate: YTMusicUpdateHandler? = nil,
        onYTMusicWaitCommand: YTMusicWaitCommandHandler? = nil
    ) {
        self.onIncomingRequest = onIncomingRequest
        self.onListPending = onListPending
        self.onRespondDecision = onRespondDecision
        self.onYTMusicUpdate = onYTMusicUpdate
        self.onYTMusicWaitCommand = onYTMusicWaitCommand
    }

    public func setStatusHandler(_ handler: StatusHandler?) {
        onStatusChange = handler
    }

    // MARK: - Lifecycle

    public func start(port: UInt16, bearerToken: String = "") async throws {
        // Unconditionally cancel any existing listener/pending start (not only when isRunning).
        await stop()

        self.bearerToken = bearerToken.trimmingCharacters(in: .whitespacesAndNewlines)

        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let nwPort: NWEndpoint.Port
        if port == 0 {
            nwPort = .any
        } else if let specificPort = NWEndpoint.Port(rawValue: port) {
            nwPort = specificPort
        } else {
            throw LocalHookServerError.invalidPort(port)
        }
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)

        let newListener: NWListener
        do {
            newListener = try NWListener(using: parameters)
        } catch {
            throw LocalHookServerError.listenerFailed(error.localizedDescription)
        }

        let listenerBox = ListenerBox(newListener)
        let resumeBox = StartResumeBox()
        self.listener = newListener
        self.pendingStartResumeBox = resumeBox

        defer {
            if self.pendingStartResumeBox === resumeBox {
                self.pendingStartResumeBox = nil
            }
        }

        newListener.newConnectionHandler = { [weak self] connection in
            let box = ConnectionBox(connection)
            Task { [weak self] in
                await self?.acceptConnection(box)
            }
        }

        let timeoutTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: Self.listenerStartTimeoutNanoseconds)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            if resumeBox.tryResumeFailure(
                LocalHookServerError.listenerFailed("Timed out waiting for listener to start")
            ) {
                listenerBox.listener.cancel()
                await self?.handleUnexpectedListenerTermination(listenerBox)
            }
        }
        defer { timeoutTask.cancel() }

        let resolvedPort: UInt16
        do {
            resolvedPort = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    guard resumeBox.attachContinuation(continuation) else {
                        return
                    }

                    newListener.stateUpdateHandler = { [weak self] state in
                        switch state {
                        case .ready:
                            let actualPort = listenerBox.listener.port?.rawValue ?? 0
                            if !resumeBox.tryResumeSuccess(actualPort) {
                                Task { [weak self] in
                                    await self?.handleListenerReady(listenerBox, port: actualPort)
                                }
                            }
                        case .failed(let error):
                            let message = error.localizedDescription
                            if !resumeBox.tryResumeFailure(LocalHookServerError.listenerFailed(message)) {
                                Task { [weak self] in
                                    await self?.handleUnexpectedListenerTermination(listenerBox)
                                }
                            }
                        case .cancelled:
                            if !resumeBox.tryResumeFailure(LocalHookServerError.cancelled) {
                                Task { [weak self] in
                                    await self?.handleUnexpectedListenerTermination(listenerBox)
                                }
                            }
                        default:
                            break
                        }
                    }

                    newListener.start(queue: listenerQueue)
                }
            } onCancel: {
                resumeBox.tryResumeFailure(LocalHookServerError.cancelled)
                listenerBox.listener.cancel()
            }
        } catch {
            if self.listener === newListener {
                self.listener = nil
            }
            newListener.stateUpdateHandler = nil
            newListener.newConnectionHandler = nil
            newListener.cancel()
            throw error
        }

        // Confirm this listener is still the active one after awaiting.
        guard self.listener === newListener else {
            newListener.stateUpdateHandler = nil
            newListener.newConnectionHandler = nil
            newListener.cancel()
            throw LocalHookServerError.cancelled
        }

        updateStatus(running: true, port: resolvedPort)
    }

    public func stop() async {
        // Explicitly fail any pending start continuation BEFORE clearing stateUpdateHandler.
        let resumeBox = pendingStartResumeBox
        pendingStartResumeBox = nil
        resumeBox?.tryResumeFailure(LocalHookServerError.cancelled)

        let currentListener = listener
        listener = nil
        currentListener?.stateUpdateHandler = nil
        currentListener?.newConnectionHandler = nil
        currentListener?.cancel()

        for task in connectionTasks.values {
            task.cancel()
        }
        connectionTasks.removeAll()

        for box in activeHTTPConnections.values {
            box.connection.cancel()
        }
        activeHTTPConnections.removeAll()

        for box in wsClients.values {
            box.connection.cancel()
        }
        wsClients.removeAll()

        updateStatus(running: false, port: 0)
    }

    public func restart(port: UInt16, bearerToken: String = "") async throws {
        await stop()
        try await start(port: port, bearerToken: bearerToken)
    }

    // MARK: - WebSocket Broadcast

    public func broadcastEvent(type: String, payloadJSON: String) {
        guard !wsClients.isEmpty else { return }

        let envelope = buildEventEnvelope(type: type, payloadJSON: payloadJSON)
        let frame = WebSocketCodec.encodeTextFrame(envelope)
        let snapshot = wsClients

        for (clientID, box) in snapshot {
            box.connection.send(content: frame, completion: .contentProcessed { [weak self] error in
                if error != nil {
                    Task { [weak self] in
                        await self?.removeWebSocketClient(clientID)
                    }
                }
            })
        }
    }

    private func buildEventEnvelope(type: String, payloadJSON: String) -> String {
        let timestamp = HookDateCoder.shared.string(from: Date())
        let escapedType = jsonStringLiteral(type)
        let escapedTimestamp = jsonStringLiteral(timestamp)
        let trimmedPayload = payloadJSON.trimmingCharacters(in: .whitespacesAndNewlines)

        let payloadFragment: String
        if let data = trimmedPayload.data(using: .utf8),
           (try? JSONSerialization.jsonObject(with: data)) != nil {
            payloadFragment = trimmedPayload
        } else {
            payloadFragment = jsonStringLiteral(payloadJSON)
        }

        return "{\"type\":\(escapedType),\"payload\":\(payloadFragment),\"timestamp\":\(escapedTimestamp)}"
    }

    private func jsonStringLiteral(_ value: String) -> String {
        guard let data = try? jsonEncoder.encode(value),
              let encoded = String(data: data, encoding: .utf8) else {
            return "\"\""
        }
        return encoded
    }

    // MARK: - Status Helpers

    private func updateStatus(running: Bool, port: UInt16) {
        let changed = (isRunning != running) || (boundPort != port)
        isRunning = running
        boundPort = port
        if changed {
            onStatusChange?(running, port)
        }
    }

    private func handleListenerReady(_ listenerBox: ListenerBox, port: UInt16) {
        guard self.listener === listenerBox.listener else { return }
        updateStatus(running: true, port: port)
    }

    private func handleUnexpectedListenerTermination(_ listenerBox: ListenerBox) {
        guard self.listener === listenerBox.listener else { return }
        listener = nil
        updateStatus(running: false, port: 0)
    }

    // MARK: - Connection Handling

    private func acceptConnection(_ box: ConnectionBox) {
        guard activeHTTPConnections.count < Self.maxActiveHTTPConnections else {
            let body = makeJSONData([
                "error": "service_unavailable",
                "message": "Too many active HTTP connections"
            ])
            let response = makeHTTPResponse(
                statusCode: 503,
                reasonPhrase: "Service Unavailable",
                body: body,
                contentType: "application/json; charset=utf-8",
                corsOrigin: nil
            )
            box.connection.start(queue: listenerQueue)
            box.connection.send(content: response, completion: .contentProcessed { _ in
                box.connection.cancel()
            })
            return
        }

        let connectionID = UUID()
        activeHTTPConnections[connectionID] = box

        box.connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                Task { [weak self] in
                    await self?.cleanupConnection(connectionID)
                }
            default:
                break
            }
        }

        box.connection.start(queue: listenerQueue)

        let task = Task<Void, Never> { [weak self] in
            guard let self = self else { return }
            await self.processHTTPConnection(id: connectionID, box: box)
        }
        connectionTasks[connectionID] = task
    }

    private func cleanupConnection(_ id: UUID) {
        activeHTTPConnections.removeValue(forKey: id)
        wsClients.removeValue(forKey: id)
        connectionTasks.removeValue(forKey: id)?.cancel()
    }

    private func removeWebSocketClient(_ id: UUID) {
        connectionTasks.removeValue(forKey: id)?.cancel()
        if let box = wsClients.removeValue(forKey: id) {
            box.connection.cancel()
        }
    }

    private func processHTTPConnection(id: UUID, box: ConnectionBox) async {
        defer {
            connectionTasks.removeValue(forKey: id)
        }

        let outcome = await readHTTPRequestWithTimeout(from: box)
        guard !Task.isCancelled else {
            closeConnection(id: id, box: box)
            return
        }

        let request: HTTPRequest
        let leftoverBytes: Data
        switch outcome {
        case .request(let parsedRequest, let leftover):
            request = parsedRequest
            leftoverBytes = leftover
        case .error(let statusCode, let reason, let errorCode, let message):
            let body = makeJSONData([
                "error": errorCode,
                "message": message
            ])
            await respondAndClose(
                id: id,
                box: box,
                statusCode: statusCode,
                reason: reason,
                body: body,
                corsOrigin: nil
            )
            return
        case .closed:
            closeConnection(id: id, box: box)
            return
        }

        // DNS rebinding protection: validate Host header when present.
        if let hostHeader = request.headers["host"], !Self.isAllowedHostHeader(hostHeader) {
            await respondForbidden(id: id, box: box, message: "Disallowed Host header")
            return
        }

        // CSWSH & CSRF protection: reject non-empty browser Origin header on /ws and /api/v1/hooks/*.
        let rawOrigin = request.headers["origin"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !rawOrigin.isEmpty && (request.path == "/ws" || request.path.hasPrefix("/api/v1/hooks/")) {
            await respondForbidden(id: id, box: box, message: "Origin header is not permitted on this endpoint")
            return
        }

        let ytMusicCORSOrigin = Self.allowedCORSOrigin(for: request)

        // Handle CORS preflight without auth only for the YTMusic browser bridge endpoints.
        if request.method == "OPTIONS" &&
            (request.path == "/api/v1/media/ytmusic" || request.path == "/api/v1/media/ytmusic/commands") {
            let response = makeHTTPResponse(
                statusCode: 204,
                reasonPhrase: "No Content",
                body: Data(),
                contentType: nil,
                corsOrigin: ytMusicCORSOrigin
            )
            try? await sendData(response, on: box.connection)
            closeConnection(id: id, box: box)
            return
        }

        // Route matching
        switch (request.method, request.path) {
        case ("GET", "/health"):
            let body = makeJSONData([
                "status": "ok",
                "service": "TibaTibaNotch",
                "port": Int(boundPort),
                "version": "1.0.0"
            ])
            await respondAndClose(
                id: id,
                box: box,
                statusCode: 200,
                reason: "OK",
                body: body,
                corsOrigin: nil
            )

        case ("GET", "/ws"):
            guard await requireAuth(
                id: id,
                box: box,
                request: request,
                allowQueryToken: true,
                corsOrigin: nil
            ) else {
                return
            }
            await handleWebSocketUpgrade(
                id: id,
                box: box,
                request: request,
                leftoverBytes: leftoverBytes
            )

        case ("POST", "/api/v1/hooks/request"):
            guard await requireAuth(
                id: id,
                box: box,
                request: request,
                allowQueryToken: false,
                corsOrigin: nil
            ) else {
                return
            }
            await handleHookRequest(id: id, box: box, body: request.body)

        case ("GET", "/api/v1/hooks/pending"):
            guard await requireAuth(
                id: id,
                box: box,
                request: request,
                allowQueryToken: false,
                corsOrigin: nil
            ) else {
                return
            }
            await handleListPending(id: id, box: box)

        case ("POST", "/api/v1/hooks/respond"):
            guard await requireAuth(
                id: id,
                box: box,
                request: request,
                allowQueryToken: false,
                corsOrigin: nil
            ) else {
                return
            }
            await handleRespondDecision(id: id, box: box, body: request.body)

        case ("POST", "/api/v1/media/ytmusic"):
            guard await requireAuth(
                id: id,
                box: box,
                request: request,
                allowQueryToken: false,
                corsOrigin: ytMusicCORSOrigin
            ) else {
                return
            }
            await handleYTMusicUpdate(
                id: id,
                box: box,
                body: request.body,
                corsOrigin: ytMusicCORSOrigin
            )

        case ("GET", "/api/v1/media/ytmusic/commands"):
            guard await requireAuth(
                id: id,
                box: box,
                request: request,
                allowQueryToken: false,
                corsOrigin: ytMusicCORSOrigin
            ) else {
                return
            }
            await handleYTMusicWaitCommands(
                id: id,
                box: box,
                corsOrigin: ytMusicCORSOrigin
            )

        default:
            let body = makeJSONData([
                "error": "not_found",
                "path": request.path
            ])
            await respondAndClose(
                id: id,
                box: box,
                statusCode: 404,
                reason: "Not Found",
                body: body,
                corsOrigin: nil
            )
        }
    }

    // MARK: - Auth & Origin/Host Validation

    private func requireAuth(
        id: UUID,
        box: ConnectionBox,
        request: HTTPRequest,
        allowQueryToken: Bool,
        corsOrigin: String?
    ) async -> Bool {
        if isAuthorized(request, allowQueryToken: allowQueryToken) {
            return true
        }
        await respondUnauthorized(id: id, box: box, corsOrigin: corsOrigin)
        return false
    }

    private func isAuthorized(_ request: HTTPRequest, allowQueryToken: Bool) -> Bool {
        guard !bearerToken.isEmpty else { return true }

        if let authHeader = request.headers["authorization"] {
            let parts = authHeader.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            if parts.count == 2 && parts[0].lowercased() == "bearer" {
                let candidate = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
                if constantTimeEquals(candidate, bearerToken) {
                    return true
                }
            }
        }

        if allowQueryToken,
           let queryToken = request.queryItems["token"],
           constantTimeEquals(queryToken, bearerToken) {
            return true
        }

        return false
    }

    private func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let lhsDigest = SHA256.hash(data: Data(lhs.utf8))
        let rhsDigest = SHA256.hash(data: Data(rhs.utf8))
        var diff: UInt8 = 0
        for (a, b) in zip(lhsDigest, rhsDigest) {
            diff |= a ^ b
        }
        return diff == 0
    }

    private nonisolated static func isAllowedHostHeader(_ rawHost: String) -> Bool {
        let trimmed = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty, !trimmed.contains("/"), !trimmed.contains("@") else {
            return false
        }

        let hostOnly: String
        if trimmed.hasPrefix("[") {
            guard let closeBracket = trimmed.firstIndex(of: "]") else { return false }
            let bracketed = String(trimmed[...closeBracket])
            let remainder = trimmed[trimmed.index(after: closeBracket)...]
            if !remainder.isEmpty {
                guard remainder.hasPrefix(":") else { return false }
                let portPart = remainder.dropFirst()
                guard !portPart.isEmpty, let port = Int(portPart), (1...65535).contains(port) else {
                    return false
                }
            }
            hostOnly = bracketed
        } else if let colon = trimmed.firstIndex(of: ":") {
            guard trimmed.lastIndex(of: ":") == colon else { return false }
            let portPart = trimmed[trimmed.index(after: colon)...]
            guard !portPart.isEmpty, let port = Int(portPart), (1...65535).contains(port) else {
                return false
            }
            hostOnly = String(trimmed[..<colon])
        } else {
            hostOnly = trimmed
        }

        return hostOnly == "127.0.0.1" || hostOnly == "localhost" || hostOnly == "[::1]"
    }

    // MARK: - Route Handlers

    private func handleHookRequest(id: UUID, box: ConnectionBox, body: Data) async {
        let incomingDTO: AgentHookIncomingDTO
        switch Self.decodePayload(AgentHookIncomingDTO.self, from: body) {
        case .success(let dto):
            incomingDTO = dto
        case .failure(let error):
            await respondInvalidPayload(id: id, box: box, error: error, corsOrigin: nil)
            return
        }

        let agentRequest = AgentRequest(from: incomingDTO)

        if !agentRequest.blocking {
            let handler = onIncomingRequest
            if let handler = handler {
                Task {
                    _ = await handler(agentRequest)
                }
            }

            let acceptedBody = makeJSONData([
                "accepted": true,
                "requestId": agentRequest.id
            ])
            await respondAndClose(
                id: id,
                box: box,
                statusCode: 202,
                reason: "Accepted",
                body: acceptedBody,
                corsOrigin: nil
            )
            return
        }

        let decision: AgentDecision
        if let handler = onIncomingRequest {
            let timeoutSeconds = max(1.0, agentRequest.timeoutSeconds)
            decision = await raceWithTimeout(
                request: agentRequest,
                timeoutSeconds: timeoutSeconds,
                handler: handler
            )
        } else {
            decision = AgentDecision(
                requestId: agentRequest.id,
                agent: agentRequest.agent,
                decision: .passthrough
            )
        }

        let responseData = (try? jsonEncoder.encode(decision.toResponseDTO()))
            ?? makeJSONData(["error": "encoding_failed"])

        await respondAndClose(
            id: id,
            box: box,
            statusCode: 200,
            reason: "OK",
            body: responseData,
            corsOrigin: nil
        )
    }

    private func raceWithTimeout(
        request: AgentRequest,
        timeoutSeconds: Double,
        handler: @escaping IncomingRequestHandler
    ) async -> AgentDecision {
        await withTaskGroup(of: AgentDecision.self) { group in
            group.addTask {
                await handler(request)
            }
            group.addTask {
                let clamped = min(86_400.0, max(1.0, timeoutSeconds))
                let nanos = UInt64(clamped * 1_000_000_000.0)
                try? await Task.sleep(nanoseconds: nanos)
                return AgentDecision(
                    requestId: request.id,
                    agent: request.agent,
                    decision: .timeout,
                    note: "Timed out after \(Int(clamped))s"
                )
            }

            let winner = await group.next() ?? AgentDecision(
                requestId: request.id,
                agent: request.agent,
                decision: .timeout
            )
            group.cancelAll()
            return winner
        }
    }

    private func handleListPending(id: UUID, box: ConnectionBox) async {
        let pending = await (onListPending?() ?? [])
        let body = (try? jsonEncoder.encode(pending)) ?? Data("[]".utf8)

        await respondAndClose(
            id: id,
            box: box,
            statusCode: 200,
            reason: "OK",
            body: body,
            corsOrigin: nil
        )
    }

    private func handleRespondDecision(id: UUID, box: ConnectionBox, body: Data) async {
        let dto: AgentDecisionResponseDTO
        switch Self.decodePayload(AgentDecisionResponseDTO.self, from: body) {
        case .success(let decoded):
            dto = decoded
        case .failure(let error):
            await respondInvalidPayload(id: id, box: box, error: error, corsOrigin: nil)
            return
        }

        let decision = AgentDecision(
            requestId: dto.requestId,
            agent: dto.agent,
            decision: dto.decision,
            note: dto.note,
            selectedOption: dto.selectedOption,
            answerText: dto.answerText,
            alwaysAllowSession: dto.alwaysAllowSession ?? (dto.decision == .alwaysAllow),
            timestamp: dto.timestamp
        )

        let resolved = await (onRespondDecision?(decision) ?? false)
        if resolved {
            let okBody = makeJSONData([
                "ok": true,
                "requestId": decision.requestId
            ])
            await respondAndClose(
                id: id,
                box: box,
                statusCode: 200,
                reason: "OK",
                body: okBody,
                corsOrigin: nil
            )
        } else {
            let missingBody = makeJSONData([
                "ok": false,
                "error": "request_not_found",
                "requestId": decision.requestId
            ])
            await respondAndClose(
                id: id,
                box: box,
                statusCode: 404,
                reason: "Not Found",
                body: missingBody,
                corsOrigin: nil
            )
        }
    }

    private func handleYTMusicUpdate(
        id: UUID,
        box: ConnectionBox,
        body: Data,
        corsOrigin: String?
    ) async {
        let payload: YTMusicBridgePayload
        switch Self.decodePayload(YTMusicBridgePayload.self, from: body) {
        case .success(let decoded):
            payload = decoded
        case .failure(let error):
            await respondInvalidPayload(id: id, box: box, error: error, corsOrigin: corsOrigin)
            return
        }

        let commands = await (onYTMusicUpdate?(payload) ?? [])
        let responseBody = makeJSONData([
            "ok": true,
            "commands": commands
        ])

        await respondAndClose(
            id: id,
            box: box,
            statusCode: 200,
            reason: "OK",
            body: responseBody,
            corsOrigin: corsOrigin
        )
    }

    private func handleYTMusicWaitCommands(
        id: UUID,
        box: ConnectionBox,
        corsOrigin: String?
    ) async {
        let commands = await (onYTMusicWaitCommand?() ?? [])
        let responseBody = makeJSONData([
            "ok": true,
            "commands": commands
        ])

        await respondAndClose(
            id: id,
            box: box,
            statusCode: 200,
            reason: "OK",
            body: responseBody,
            corsOrigin: corsOrigin
        )
    }

    // MARK: - WebSocket Upgrade & Loop

    private func handleWebSocketUpgrade(
        id: UUID,
        box: ConnectionBox,
        request: HTTPRequest,
        leftoverBytes: Data
    ) async {
        guard wsClients.count < Self.maxWebSocketClients else {
            let unavailable = makeJSONData([
                "error": "service_unavailable",
                "message": "Too many active WebSocket clients"
            ])
            await respondAndClose(
                id: id,
                box: box,
                statusCode: 503,
                reason: "Service Unavailable",
                body: unavailable,
                corsOrigin: nil
            )
            return
        }

        guard let upgrade = request.headers["upgrade"],
              upgrade.lowercased() == "websocket",
              let secKey = request.headers["sec-websocket-key"],
              !secKey.isEmpty else {
            let badRequest = makeJSONData([
                "error": "invalid_websocket_upgrade",
                "message": "Missing Upgrade: websocket or Sec-WebSocket-Key header"
            ])
            await respondAndClose(
                id: id,
                box: box,
                statusCode: 400,
                reason: "Bad Request",
                body: badRequest,
                corsOrigin: nil
            )
            return
        }

        let acceptValue = WebSocketCodec.computeAcceptKey(for: secKey, guid: Self.webSocketGUID)
        let handshakeResponse = [
            "HTTP/1.1 101 Switching Protocols",
            "Upgrade: websocket",
            "Connection: Upgrade",
            "Sec-WebSocket-Accept: \(acceptValue)",
            "",
            ""
        ].joined(separator: "\r\n")

        do {
            try await sendData(Data(handshakeResponse.utf8), on: box.connection)
        } catch {
            closeConnection(id: id, box: box)
            return
        }

        activeHTTPConnections.removeValue(forKey: id)
        wsClients[id] = box

        await runWebSocketReadLoop(id: id, box: box, initialBuffer: leftoverBytes)
    }

    private func runWebSocketReadLoop(id: UUID, box: ConnectionBox, initialBuffer: Data) async {
        var buffer = initialBuffer

        while wsClients[id] != nil && !Task.isCancelled {
            decodeLoop: while true {
                switch WebSocketCodec.decodeNextFrame(from: &buffer) {
                case .frame(let frame):
                    switch frame.opcode {
                    case 0x8: // Close
                        let closeFrame = WebSocketCodec.encodeControlFrame(opcode: 0x8, payload: frame.payload)
                        try? await sendData(closeFrame, on: box.connection)
                        removeWebSocketClient(id)
                        return

                    case 0x9: // Ping
                        let pongFrame = WebSocketCodec.encodeControlFrame(opcode: 0xA, payload: frame.payload)
                        try? await sendData(pongFrame, on: box.connection)

                    case 0xA: // Pong
                        continue

                    case 0x1: // Text
                        if let text = String(data: frame.payload, encoding: .utf8),
                           text.trimmingCharacters(in: .whitespacesAndNewlines) == "ping" {
                            let reply = WebSocketCodec.encodeTextFrame("{\"type\":\"pong\"}")
                            try? await sendData(reply, on: box.connection)
                        }

                    default:
                        continue
                    }

                case .protocolError(let closeCode, let reason):
                    let closeFrame = WebSocketCodec.encodeCloseFrame(code: closeCode, reason: reason)
                    try? await sendData(closeFrame, on: box.connection)
                    removeWebSocketClient(id)
                    return

                case .needMoreData:
                    break decodeLoop
                }
            }

            do {
                try Task.checkCancellation()
                let chunk = try await receiveChunk(from: box.connection)
                guard let chunk = chunk, !chunk.isEmpty else {
                    removeWebSocketClient(id)
                    return
                }
                buffer.append(chunk)
            } catch {
                removeWebSocketClient(id)
                return
            }
        }
    }

    // MARK: - Low-Level HTTP IO

    private enum HTTPReadOutcome: Sendable {
        case request(HTTPRequest, leftoverBytes: Data)
        case error(statusCode: Int, reason: String, errorCode: String, message: String)
        case closed
    }

    private enum HTTPReadRaceResult: Sendable {
        case completed(HTTPReadOutcome)
        case timedOut
    }

    private func readHTTPRequestWithTimeout(
        from box: ConnectionBox,
        timeoutNanoseconds: UInt64 = LocalHookServer.httpReadTimeoutNanoseconds
    ) async -> HTTPReadOutcome {
        await withTaskGroup(of: HTTPReadRaceResult.self) { group in
            group.addTask {
                do {
                    return .completed(try await self.readHTTPRequest(from: box.connection))
                } catch {
                    return .completed(.closed)
                }
            }
            group.addTask {
                do {
                    try await Task.sleep(nanoseconds: timeoutNanoseconds)
                    return .timedOut
                } catch {
                    return .completed(.closed)
                }
            }

            let winner = await group.next()
            group.cancelAll()

            switch winner {
            case .completed(let outcome):
                return outcome
            case .timedOut, .none:
                // Cancel the connection so any pending NWConnection.receive continuation unwinds.
                box.connection.cancel()
                return .closed
            }
        }
    }

    private func readHTTPRequest(from connection: NWConnection) async throws -> HTTPReadOutcome {
        var buffer = Data()
        let separator = Data([0x0D, 0x0A, 0x0D, 0x0A]) // \r\n\r\n

        var headerEndRange: Range<Data.Index>?
        while headerEndRange == nil {
            if let range = buffer.range(of: separator) {
                headerEndRange = range
                break
            }
            if buffer.count > Self.maxHTTPHeaderBytes {
                return .error(
                    statusCode: 431,
                    reason: "Request Header Fields Too Large",
                    errorCode: "headers_too_large",
                    message: "HTTP headers exceed \(Self.maxHTTPHeaderBytes) bytes"
                )
            }
            try Task.checkCancellation()
            guard let chunk = try await receiveChunk(from: connection), !chunk.isEmpty else {
                return .closed
            }
            buffer.append(chunk)
        }

        guard let headerRange = headerEndRange else { return .closed }
        let headerData = buffer.subdata(in: buffer.startIndex..<headerRange.lowerBound)
        guard headerData.count <= Self.maxHTTPHeaderBytes else {
            return .error(
                statusCode: 431,
                reason: "Request Header Fields Too Large",
                errorCode: "headers_too_large",
                message: "HTTP headers exceed \(Self.maxHTTPHeaderBytes) bytes"
            )
        }
        guard let headerText = String(data: headerData, encoding: .utf8) else {
            return .error(
                statusCode: 400,
                reason: "Bad Request",
                errorCode: "invalid_headers",
                message: "HTTP headers must be valid UTF-8"
            )
        }

        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return .closed }
        let requestParts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard requestParts.count >= 2 else {
            return .error(
                statusCode: 400,
                reason: "Bad Request",
                errorCode: "invalid_request_line",
                message: "Malformed HTTP request line"
            )
        }

        let method = String(requestParts[0]).uppercased()
        let rawTarget = String(requestParts[1])

        guard let (path, queryItems) = Self.parseTarget(rawTarget) else {
            return .error(
                statusCode: 400,
                reason: "Bad Request",
                errorCode: "invalid_target",
                message: "Request target must start with '/' or be a loopback HTTP URL"
            )
        }

        var headers: [String: String] = [:]
        var parsedContentLengths: [Int] = []
        for line in lines.dropFirst() {
            guard let colonIndex = line.firstIndex(of: ":") else { continue }
            let name = line[..<colonIndex].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colonIndex)...].trimmingCharacters(in: .whitespaces)

            if name == "content-length" {
                guard !value.isEmpty,
                      value.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }),
                      let parsedLength = Int(value),
                      parsedLength >= 0 else {
                    return .error(
                        statusCode: 400,
                        reason: "Bad Request",
                        errorCode: "invalid_content_length",
                        message: "Content-Length must be a valid non-negative integer"
                    )
                }
                parsedContentLengths.append(parsedLength)
            }
            headers[name] = value
        }

        if let transferEncoding = headers["transfer-encoding"]?.lowercased(),
           transferEncoding.contains("chunked") {
            return .error(
                statusCode: 501,
                reason: "Not Implemented",
                errorCode: "not_implemented",
                message: "Transfer-Encoding: chunked is not supported"
            )
        }

        let contentLength: Int
        if parsedContentLengths.isEmpty {
            contentLength = 0
        } else if let first = parsedContentLengths.first,
                  parsedContentLengths.allSatisfy({ $0 == first }) {
            contentLength = first
        } else {
            return .error(
                statusCode: 400,
                reason: "Bad Request",
                errorCode: "invalid_content_length",
                message: "Conflicting duplicate Content-Length headers"
            )
        }

        guard contentLength <= Self.maxHTTPBodyBytes else {
            return .error(
                statusCode: 413,
                reason: "Payload Too Large",
                errorCode: "payload_too_large",
                message: "Request body exceeds \(Self.maxHTTPBodyBytes) bytes"
            )
        }

        var bodyBuffer = Data(buffer[headerRange.upperBound...])

        if contentLength > 0,
           bodyBuffer.count < contentLength,
           let expectHeader = headers["expect"]?.lowercased(),
           expectHeader == "100-continue" {
            try await sendData(Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), on: connection)
        }

        while bodyBuffer.count < contentLength {
            try Task.checkCancellation()
            guard let chunk = try await receiveChunk(from: connection), !chunk.isEmpty else {
                break
            }
            bodyBuffer.append(chunk)
        }

        let body: Data
        let leftover: Data
        if contentLength == 0 {
            body = Data()
            leftover = bodyBuffer
        } else if bodyBuffer.count >= contentLength {
            body = bodyBuffer.prefix(contentLength)
            leftover = Data(bodyBuffer.dropFirst(contentLength))
        } else {
            return .closed
        }

        let request = HTTPRequest(
            method: method,
            path: path,
            queryItems: queryItems,
            headers: headers,
            body: body
        )
        return .request(request, leftoverBytes: leftover)
    }

    private nonisolated static func parseTarget(_ rawTarget: String) -> (String, [String: String])? {
        let components: URLComponents
        if rawTarget.hasPrefix("/") {
            guard let parsed = URLComponents(string: "http://127.0.0.1\(rawTarget)") else {
                return nil
            }
            components = parsed
        } else {
            let lowered = rawTarget.lowercased()
            guard (lowered.hasPrefix("http://") || lowered.hasPrefix("https://")),
                  let parsed = URLComponents(string: rawTarget),
                  let host = parsed.host?.lowercased(),
                  host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "[::1]" else {
                return nil
            }
            components = parsed
        }

        var items: [String: String] = [:]
        for item in components.queryItems ?? [] {
            items[item.name] = item.value ?? ""
        }
        let path = components.path.isEmpty ? "/" : components.path
        return (path, items)
    }

    private func receiveChunk(from connection: NWConnection) async throws -> Data? {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            connection.receive(
                minimumIncompleteLength: 1,
                maximumLength: Self.receiveChunkSize
            ) { data, _, isComplete, error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else if let data = data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else if isComplete {
                    continuation.resume(returning: nil)
                } else {
                    continuation.resume(returning: Data())
                }
            }
        }
    }

    private func sendData(_ data: Data, on connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }
    }

    private func respondUnauthorized(id: UUID, box: ConnectionBox, corsOrigin: String?) async {
        let body = makeJSONData([
            "error": "unauthorized",
            "message": "Missing or invalid bearer token"
        ])
        await respondAndClose(
            id: id,
            box: box,
            statusCode: 401,
            reason: "Unauthorized",
            body: body,
            corsOrigin: corsOrigin
        )
    }

    private func respondForbidden(id: UUID, box: ConnectionBox, message: String) async {
        let body = makeJSONData([
            "error": "forbidden",
            "message": message
        ])
        await respondAndClose(
            id: id,
            box: box,
            statusCode: 403,
            reason: "Forbidden",
            body: body,
            corsOrigin: nil
        )
    }

    private func respondInvalidPayload(
        id: UUID,
        box: ConnectionBox,
        error: Error,
        corsOrigin: String?
    ) async {
        let errorBody = makeJSONData([
            "error": "invalid_payload",
            "message": error.localizedDescription
        ])
        await respondAndClose(
            id: id,
            box: box,
            statusCode: 400,
            reason: "Bad Request",
            body: errorBody,
            corsOrigin: corsOrigin
        )
    }

    private func respondAndClose(
        id: UUID,
        box: ConnectionBox,
        statusCode: Int,
        reason: String,
        body: Data,
        corsOrigin: String?
    ) async {
        let response = makeHTTPResponse(
            statusCode: statusCode,
            reasonPhrase: reason,
            body: body,
            contentType: "application/json; charset=utf-8",
            corsOrigin: corsOrigin
        )
        try? await sendData(response, on: box.connection)
        closeConnection(id: id, box: box)
    }

    private func closeConnection(id: UUID, box: ConnectionBox) {
        activeHTTPConnections.removeValue(forKey: id)
        wsClients.removeValue(forKey: id)
        connectionTasks.removeValue(forKey: id)?.cancel()
        box.connection.cancel()
    }

    private static func allowedCORSOrigin(for request: HTTPRequest) -> String? {
        guard (request.path == "/api/v1/media/ytmusic" || request.path == "/api/v1/media/ytmusic/commands"),
              let rawOrigin = request.headers["origin"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawOrigin.isEmpty,
              !rawOrigin.contains("\r"),
              !rawOrigin.contains("\n") else {
            return nil
        }

        let lowered = rawOrigin.lowercased()
        let allowedPrefixes = [
            "chrome-extension://",
            "moz-extension://",
            "safari-web-extension://"
        ]
        if lowered == "https://music.youtube.com" ||
            allowedPrefixes.contains(where: { lowered.hasPrefix($0) && lowered.count > $0.count }) {
            return rawOrigin
        }
        return nil
    }

    private func makeHTTPResponse(
        statusCode: Int,
        reasonPhrase: String,
        body: Data,
        contentType: String?,
        corsOrigin: String?
    ) -> Data {
        var headerLines: [String] = [
            "HTTP/1.1 \(statusCode) \(reasonPhrase)",
            "Content-Length: \(body.count)",
            "Connection: close"
        ]
        if let contentType = contentType {
            headerLines.append("Content-Type: \(contentType)")
        }
        if let origin = corsOrigin {
            headerLines.append("Access-Control-Allow-Origin: \(origin)")
            headerLines.append("Vary: Origin")
            headerLines.append("Access-Control-Allow-Methods: GET, POST, OPTIONS")
            headerLines.append("Access-Control-Allow-Headers: Content-Type, Authorization")
            headerLines.append("Access-Control-Max-Age: 86400")
        }
        headerLines.append("")
        headerLines.append("")

        var result = Data(headerLines.joined(separator: "\r\n").utf8)
        result.append(body)
        return result
    }

    private func makeJSONData(_ dictionary: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: dictionary, options: [])) ?? Data("{}".utf8)
    }

    // MARK: - Nonisolated Decoding Helpers

    private nonisolated static func decodePayload<T: Decodable>(_ type: T.Type, from data: Data) -> Result<T, Error> {
        Result {
            try makeFlexibleDecoder().decode(type, from: data)
        }
    }

    private nonisolated static func makeFlexibleDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let seconds = try? container.decode(Double.self) {
                return Date(timeIntervalSince1970: seconds)
            }
            let string = try container.decode(String.self)
            if let date = HookDateCoder.shared.date(from: string) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid ISO8601 date string: \(string)"
            )
        }
        return decoder
    }
}

// MARK: - Internal Supporting Types

private struct HTTPRequest: Sendable {
    let method: String
    let path: String
    let queryItems: [String: String]
    let headers: [String: String]
    let body: Data
}

private final class HookDateCoder: @unchecked Sendable {
    static let shared = HookDateCoder()

    private let lock = NSLock()
    private let fractional: ISO8601DateFormatter
    private let standard: ISO8601DateFormatter

    private init() {
        let frac = ISO8601DateFormatter()
        frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        self.fractional = frac

        let std = ISO8601DateFormatter()
        std.formatOptions = [.withInternetDateTime]
        self.standard = std
    }

    func string(from date: Date) -> String {
        lock.lock()
        defer { lock.unlock() }
        return fractional.string(from: date)
    }

    func date(from string: String) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        return fractional.date(from: string) ?? standard.date(from: string)
    }
}

private final class ListenerBox: @unchecked Sendable {
    let listener: NWListener

    init(_ listener: NWListener) {
        self.listener = listener
    }
}

private final class ConnectionBox: @unchecked Sendable {
    let connection: NWConnection

    init(_ connection: NWConnection) {
        self.connection = connection
    }
}

private final class StartResumeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<UInt16, Error>?
    private var earlyResult: Result<UInt16, Error>?
    private var didFinish = false

    init() {}

    @discardableResult
    func attachContinuation(_ continuation: CheckedContinuation<UInt16, Error>) -> Bool {
        lock.lock()
        if let result = earlyResult {
            earlyResult = nil
            didFinish = true
            lock.unlock()
            continuation.resume(with: result)
            return false
        }
        self.continuation = continuation
        lock.unlock()
        return true
    }

    @discardableResult
    func tryResumeSuccess(_ port: UInt16) -> Bool {
        tryResume(.success(port))
    }

    @discardableResult
    func tryResumeFailure(_ error: Error) -> Bool {
        tryResume(.failure(error))
    }

    private func tryResume(_ result: Result<UInt16, Error>) -> Bool {
        lock.lock()
        if didFinish {
            lock.unlock()
            return false
        }
        if let cont = continuation {
            continuation = nil
            didFinish = true
            lock.unlock()
            cont.resume(with: result)
            return true
        }
        if earlyResult == nil {
            earlyResult = result
            didFinish = true
            lock.unlock()
            return true
        }
        lock.unlock()
        return false
    }
}

// MARK: - RFC 6455 WebSocket Codec

private enum WebSocketCodec {
    static let maxFrameSize: UInt64 = 10 * 1024 * 1024

    struct Frame: Sendable {
        let fin: Bool
        let opcode: UInt8
        let payload: Data
    }

    enum DecodeResult: Sendable {
        case frame(Frame)
        case needMoreData
        case protocolError(closeCode: UInt16, reason: String)
    }

    static func computeAcceptKey(for clientKey: String, guid: String) -> String {
        let combined = Data((clientKey.trimmingCharacters(in: .whitespacesAndNewlines) + guid).utf8)
        let digest = Insecure.SHA1.hash(data: combined)
        return Data(digest).base64EncodedString()
    }

    static func encodeTextFrame(_ text: String) -> Data {
        encodeFrame(opcode: 0x1, payload: Data(text.utf8))
    }

    static func encodeControlFrame(opcode: UInt8, payload: Data) -> Data {
        let capped = payload.prefix(125)
        return encodeFrame(opcode: opcode, payload: Data(capped))
    }

    static func encodeCloseFrame(code: UInt16, reason: String = "") -> Data {
        var payload = Data()
        var bigEndianCode = code.bigEndian
        withUnsafeBytes(of: &bigEndianCode) { payload.append(contentsOf: $0) }
        if !reason.isEmpty {
            payload.append(Data(reason.utf8).prefix(123))
        }
        return encodeControlFrame(opcode: 0x8, payload: payload)
    }

    private static func encodeFrame(opcode: UInt8, payload: Data) -> Data {
        var frame = Data()
        frame.append(0x80 | (opcode & 0x0F))

        let length = payload.count
        if length < 126 {
            frame.append(UInt8(length))
        } else if length <= Int(UInt16.max) {
            frame.append(126)
            var be = UInt16(length).bigEndian
            withUnsafeBytes(of: &be) { frame.append(contentsOf: $0) }
        } else {
            frame.append(127)
            var be = UInt64(length).bigEndian
            withUnsafeBytes(of: &be) { frame.append(contentsOf: $0) }
        }

        frame.append(payload)
        return frame
    }

    static func decodeNextFrame(from buffer: inout Data) -> DecodeResult {
        let totalCount = buffer.count
        guard totalCount >= 2 else { return .needMoreData }

        let inspection: (consumed: Int, result: DecodeResult) = buffer.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return (0, .needMoreData)
            }

            let b0 = base[0]
            let b1 = base[1]

            if (b0 & 0x70) != 0 {
                return (0, .protocolError(closeCode: 1002, reason: "Non-zero RSV bits"))
            }

            let fin = (b0 & 0x80) != 0
            let opcode = b0 & 0x0F
            let masked = (b1 & 0x80) != 0
            let isValidOpcode = (opcode == 0x0 || opcode == 0x1 || opcode == 0x2 ||
                opcode == 0x8 || opcode == 0x9 || opcode == 0xA)
            if !isValidOpcode {
                return (0, .protocolError(closeCode: 1002, reason: "Invalid WebSocket opcode"))
            }

            let isControlFrame = (opcode & 0x08) != 0
            if isControlFrame && !fin {
                return (0, .protocolError(closeCode: 1002, reason: "Fragmented control frame"))
            }

            var payloadLength = UInt64(b1 & 0x7F)
            var offset = 2

            if payloadLength == 126 {
                guard totalCount >= offset + 2 else { return (0, .needMoreData) }
                payloadLength = (UInt64(base[offset]) << 8) | UInt64(base[offset + 1])
                offset += 2
            } else if payloadLength == 127 {
                guard totalCount >= offset + 8 else { return (0, .needMoreData) }
                if (base[offset] & 0x80) != 0 {
                    return (0, .protocolError(closeCode: 1002, reason: "Invalid 64-bit payload length"))
                }
                payloadLength = 0
                for i in 0..<8 {
                    payloadLength = (payloadLength << 8) | UInt64(base[offset + i])
                }
                offset += 8
            }

            if isControlFrame && payloadLength > 125 {
                return (0, .protocolError(closeCode: 1002, reason: "Control frame payload exceeds 125 bytes"))
            }

            guard payloadLength <= maxFrameSize else {
                return (0, .protocolError(closeCode: 1009, reason: "Frame exceeds maximum allowed size"))
            }

            var mask0: UInt8 = 0
            var mask1: UInt8 = 0
            var mask2: UInt8 = 0
            var mask3: UInt8 = 0
            if masked {
                guard totalCount >= offset + 4 else { return (0, .needMoreData) }
                mask0 = base[offset]
                mask1 = base[offset + 1]
                mask2 = base[offset + 2]
                mask3 = base[offset + 3]
                offset += 4
            }

            let lengthInt = Int(payloadLength)
            guard totalCount >= offset + lengthInt else { return (0, .needMoreData) }

            var payload = Data(count: lengthInt)
            if lengthInt > 0 {
                payload.withUnsafeMutableBytes { destRaw in
                    guard let dest = destRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                    let src = base.advanced(by: offset)
                    if masked {
                        for i in 0..<lengthInt {
                            let key: UInt8
                            switch i & 3 {
                            case 0: key = mask0
                            case 1: key = mask1
                            case 2: key = mask2
                            default: key = mask3
                            }
                            dest[i] = src[i] ^ key
                        }
                    } else {
                        dest.update(from: src, count: lengthInt)
                    }
                }
            }

            return (offset + lengthInt, .frame(Frame(fin: fin, opcode: opcode, payload: payload)))
        }

        if inspection.consumed > 0 {
            buffer.removeSubrange(buffer.startIndex..<buffer.index(buffer.startIndex, offsetBy: inspection.consumed))
        }
        return inspection.result
    }
}
