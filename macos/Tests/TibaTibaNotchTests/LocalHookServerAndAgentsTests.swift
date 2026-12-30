import Foundation
import Network
import XCTest
@testable import TibaTibaNotch

final class LocalHookServerAndAgentsTests: XCTestCase {
    private var suiteName: String!
    private var userDefaults: UserDefaults!
    private var appState: AppState!
    private var settingsStore: SettingsStore!
    private var hookServer: LocalHookServer!
    private var queueManager: AgentQueueManager!
    private var urlSession: URLSession!
    private var boundPort: UInt16 = 0

    override func setUp() async throws {
        try await super.setUp()
        let newSuiteName = "test.tibatibanotch.agents.\(UUID().uuidString)"
        suiteName = newSuiteName
        userDefaults = UserDefaults(suiteName: newSuiteName)
        XCTAssertNotNil(userDefaults)

        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpShouldSetCookies = false
        urlSession = URLSession(configuration: config)

        let server = LocalHookServer()
        hookServer = server

        let (state, settings, queue) = await MainActor.run { () -> (AppState, SettingsStore, AgentQueueManager) in
            let state = AppState()
            let defaults = UserDefaults(suiteName: newSuiteName) ?? .standard
            let settings = SettingsStore(userDefaults: defaults)
            let queue = AgentQueueManager(
                appState: state,
                settingsStore: settings,
                hookServer: server
            )
            queue.bindServerHandlers()
            return (state, settings, queue)
        }
        self.appState = state
        self.settingsStore = settings
        self.queueManager = queue

        // Allow the unstructured Task in bindServerHandlers() to register handlers before traffic arrives.
        try await Task.sleep(nanoseconds: 50_000_000)

        try await server.start(port: 0, bearerToken: "")
        boundPort = await server.boundPort
        XCTAssertGreaterThan(boundPort, 0)
        let running = await server.isRunning
        XCTAssertTrue(running)
    }

    override func tearDown() async throws {
        if let server = hookServer {
            await server.stop()
            let running = await server.isRunning
            XCTAssertFalse(running)
        }
        urlSession?.invalidateAndCancel()
        if let suiteName = suiteName {
            userDefaults?.removePersistentDomain(forName: suiteName)
        }
        boundPort = 0
        queueManager = nil
        hookServer = nil
        settingsStore = nil
        appState = nil
        userDefaults = nil
        suiteName = nil
        urlSession = nil
        try await super.tearDown()
    }

    // MARK: - Helpers

    private func makeURL(path: String, query: String? = nil) -> URL {
        var urlString = "http://127.0.0.1:\(boundPort)\(path)"
        if let query = query, !query.isEmpty {
            urlString += "?\(query)"
        }
        guard let url = URL(string: urlString) else {
            fatalError("Failed to construct URL: \(urlString)")
        }
        return url
    }

    private static func makeISO8601Encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func makeISO8601Decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private static func sendHookRequest(
        urlSession: URLSession,
        url: URL,
        dto: AgentHookIncomingDTO,
        bearerToken: String? = nil,
        timeout: TimeInterval = 5.0
    ) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = timeout
        if let token = bearerToken {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try makeISO8601Encoder().encode(dto)

        let (data, response) = try await urlSession.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw NSError(domain: "TibaTibaNotchTests", code: -1, userInfo: [NSLocalizedDescriptionKey: "Expected HTTPURLResponse"])
        }
        return (data, http)
    }

    private func postHookRequest(
        _ dto: AgentHookIncomingDTO,
        bearerToken: String? = nil,
        timeout: TimeInterval = 5.0
    ) async throws -> (Data, HTTPURLResponse) {
        try await Self.sendHookRequest(
            urlSession: urlSession,
            url: makeURL(path: "/api/v1/hooks/request"),
            dto: dto,
            bearerToken: bearerToken,
            timeout: timeout
        )
    }

    private func waitForPendingRequest(id: String, timeoutSeconds: TimeInterval = 2.0) async -> AgentRequest? {
        guard let queue = queueManager else { return nil }
        let deadline = CFAbsoluteTimeGetCurrent() + timeoutSeconds
        while CFAbsoluteTimeGetCurrent() < deadline {
            let matched = await MainActor.run {
                queue.pendingRequests.first(where: { $0.id == id })
            }
            if let matched = matched {
                return matched
            }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return nil
    }

    private func makeDTO(
        id: String = UUID().uuidString,
        agent: AgentKind,
        sessionId: String = "test-session",
        interactionType: AgentInteractionType,
        toolName: String? = "Bash",
        commandPreview: String? = "echo hello",
        blocking: Bool = true,
        timeoutSeconds: Double = 10
    ) -> AgentHookIncomingDTO {
        switch interactionType {
        case .toolPermission:
            return AgentHookIncomingDTO(
                id: id,
                agent: agent,
                sessionId: sessionId,
                interactionType: .toolPermission,
                title: "\(agent.displayName) tool check",
                toolName: toolName,
                commandPreview: commandPreview,
                argumentsJSON: "{\"safe\":true}",
                blocking: blocking,
                timeoutSeconds: timeoutSeconds,
                workingDirectory: "/tmp"
            )
        case .planApproval:
            return AgentHookIncomingDTO(
                id: id,
                agent: agent,
                sessionId: sessionId,
                interactionType: .planApproval,
                title: "\(agent.displayName) plan review",
                planSummary: "Update module tests",
                planSteps: ["Step 1", "Step 2"],
                blocking: blocking,
                timeoutSeconds: timeoutSeconds,
                workingDirectory: "/tmp"
            )
        case .question:
            return AgentHookIncomingDTO(
                id: id,
                agent: agent,
                sessionId: sessionId,
                interactionType: .question,
                title: "\(agent.displayName) question",
                question: "Proceed with option A?",
                options: ["Option A", "Option B"],
                blocking: blocking,
                timeoutSeconds: timeoutSeconds,
                workingDirectory: "/tmp"
            )
        }
    }

    // MARK: - Health & Auth

    func testHealthEndpointReturnsOKAndBoundPort() async throws {
        await hookServer.setBearerToken("secret-token-123")

        let (data, response) = try await urlSession.data(from: makeURL(path: "/health"))
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 200)

        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["status"] as? String, "ok")
        XCTAssertEqual(json["port"] as? Int, Int(boundPort))
        XCTAssertEqual(json["service"] as? String, "TibaTibaNotch")
    }

    func testBearerTokenAuthenticationOnProtectedEndpoints() async throws {
        let token = "ttn-secret-\(UUID().uuidString)"
        await hookServer.setBearerToken(token)

        // Missing header -> 401
        let (_, missingResp) = try await urlSession.data(from: makeURL(path: "/api/v1/hooks/pending"))
        XCTAssertEqual((missingResp as? HTTPURLResponse)?.statusCode, 401)

        // Wrong token -> 401
        var wrongReq = URLRequest(url: makeURL(path: "/api/v1/hooks/pending"))
        wrongReq.setValue("Bearer wrong-token", forHTTPHeaderField: "Authorization")
        let (_, wrongResp) = try await urlSession.data(for: wrongReq)
        XCTAssertEqual((wrongResp as? HTTPURLResponse)?.statusCode, 401)

        // Valid token -> 200 with empty JSON array
        var validReq = URLRequest(url: makeURL(path: "/api/v1/hooks/pending"))
        validReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (validData, validResp) = try await urlSession.data(for: validReq)
        XCTAssertEqual((validResp as? HTTPURLResponse)?.statusCode, 200)
        let pendingArray = try XCTUnwrap(try JSONSerialization.jsonObject(with: validData) as? [[String: Any]])
        XCTAssertTrue(pendingArray.isEmpty)

        // POST /api/v1/hooks/request also enforces bearer token
        let sampleDTO = makeDTO(agent: .claudeCode, interactionType: .toolPermission, blocking: false)
        let (_, unauthPost) = try await postHookRequest(sampleDTO, bearerToken: nil)
        XCTAssertEqual(unauthPost.statusCode, 401)

        let (_, authPost) = try await postHookRequest(sampleDTO, bearerToken: token)
        XCTAssertEqual(authPost.statusCode, 202)
    }

    // MARK: - Blocking Requests Across All Agents & Interaction Types

    func testBlockingHooksAcrossAllAgentsAndInteractionTypes() async throws {
        let decoder = Self.makeISO8601Decoder()
        let session = try XCTUnwrap(urlSession)
        let requestURL = makeURL(path: "/api/v1/hooks/request")
        let queue = try XCTUnwrap(queueManager)

        for agent in AgentKind.allCases {
            for interactionType in AgentInteractionType.allCases {
                let requestID = "req-\(agent.rawValue)-\(interactionType.rawValue)-\(UUID().uuidString)"
                let dto = makeDTO(id: requestID, agent: agent, interactionType: interactionType)

                let httpTask = Task {
                    try await Self.sendHookRequest(
                        urlSession: session,
                        url: requestURL,
                        dto: dto,
                        timeout: 10.0
                    )
                }

                let queuedRequest = await waitForPendingRequest(id: requestID)
                let request = try XCTUnwrap(
                    queuedRequest,
                    "Expected \(agent.rawValue) / \(interactionType.rawValue) to appear in pendingRequests"
                )
                XCTAssertEqual(request.agent, agent)
                XCTAssertEqual(request.interactionType, interactionType)

                let expectedDecision: AgentDecisionKind
                let expectedOption: String?
                let expectedAnswerText: String?

                let startTime = CFAbsoluteTimeGetCurrent()
                await MainActor.run {
                    switch interactionType {
                    case .toolPermission:
                        queue.approve(request)
                    case .planApproval:
                        queue.approvePlan(request)
                    case .question:
                        queue.answerQuestion(
                            request,
                            option: "Option A",
                            text: "Custom note for \(agent.rawValue)"
                        )
                    }
                }

                switch interactionType {
                case .toolPermission:
                    expectedDecision = .approve
                    expectedOption = nil
                    expectedAnswerText = nil
                case .planApproval:
                    expectedDecision = .approve
                    expectedOption = nil
                    expectedAnswerText = nil
                case .question:
                    expectedDecision = .answer
                    expectedOption = "Option A"
                    expectedAnswerText = "Custom note for \(agent.rawValue)"
                }

                let (data, http) = try await httpTask.value
                let elapsedSeconds = CFAbsoluteTimeGetCurrent() - startTime
                print(String(format: "[Latency] %@/%@ resolved in %.2f ms", agent.rawValue, interactionType.rawValue, elapsedSeconds * 1000.0))

                XCTAssertEqual(http.statusCode, 200)
                XCTAssertLessThan(
                    elapsedSeconds,
                    0.25,
                    "Resolution latency exceeded 250ms for \(agent.rawValue)/\(interactionType.rawValue)"
                )

                let responseDTO = try decoder.decode(AgentDecisionResponseDTO.self, from: data)
                XCTAssertEqual(responseDTO.requestId, requestID)
                XCTAssertEqual(responseDTO.agent, agent)
                XCTAssertEqual(responseDTO.decision, expectedDecision)
                XCTAssertEqual(responseDTO.selectedOption, expectedOption)
                XCTAssertEqual(responseDTO.answerText, expectedAnswerText)
            }
        }
    }

    func testBlockingNegativeDecisionsDenyRequestChangesReject() async throws {
        let decoder = Self.makeISO8601Decoder()
        let session = try XCTUnwrap(urlSession)
        let requestURL = makeURL(path: "/api/v1/hooks/request")
        let queue = try XCTUnwrap(queueManager)

        // Deny tool permission with note
        let denyID = "deny-\(UUID().uuidString)"
        let denyDTOInput = makeDTO(id: denyID, agent: .codex, interactionType: .toolPermission)
        let denyTask = Task {
            try await Self.sendHookRequest(urlSession: session, url: requestURL, dto: denyDTOInput)
        }
        let queuedDenyReq = await waitForPendingRequest(id: denyID)
        let denyReq = try XCTUnwrap(queuedDenyReq)
        await MainActor.run {
            queue.deny(denyReq, note: "Unsafe command")
        }
        let (denyData, denyResp) = try await denyTask.value
        XCTAssertEqual(denyResp.statusCode, 200)
        let denyDTO = try decoder.decode(AgentDecisionResponseDTO.self, from: denyData)
        XCTAssertEqual(denyDTO.requestId, denyID)
        XCTAssertEqual(denyDTO.agent, .codex)
        XCTAssertEqual(denyDTO.decision, .deny)
        XCTAssertEqual(denyDTO.note, "Unsafe command")

        // Request changes on plan approval
        let changesID = "changes-\(UUID().uuidString)"
        let changesDTOInput = makeDTO(id: changesID, agent: .antigravity, interactionType: .planApproval)
        let changesTask = Task {
            try await Self.sendHookRequest(urlSession: session, url: requestURL, dto: changesDTOInput)
        }
        let queuedChangesReq = await waitForPendingRequest(id: changesID)
        let changesReq = try XCTUnwrap(queuedChangesReq)
        await MainActor.run {
            queue.requestChanges(changesReq, note: "Add rollback step")
        }
        let (changesData, changesResp) = try await changesTask.value
        XCTAssertEqual(changesResp.statusCode, 200)
        let changesDTO = try decoder.decode(AgentDecisionResponseDTO.self, from: changesData)
        XCTAssertEqual(changesDTO.requestId, changesID)
        XCTAssertEqual(changesDTO.agent, .antigravity)
        XCTAssertEqual(changesDTO.decision, .requestChanges)
        XCTAssertEqual(changesDTO.note, "Add rollback step")

        // Reject plan approval
        let rejectID = "reject-\(UUID().uuidString)"
        let rejectDTOInput = makeDTO(id: rejectID, agent: .opencode, interactionType: .planApproval)
        let rejectTask = Task {
            try await Self.sendHookRequest(urlSession: session, url: requestURL, dto: rejectDTOInput)
        }
        let queuedRejectReq = await waitForPendingRequest(id: rejectID)
        let rejectReq = try XCTUnwrap(queuedRejectReq)
        await MainActor.run {
            queue.rejectPlan(rejectReq, note: "Out of scope")
        }
        let (rejectData, rejectResp) = try await rejectTask.value
        XCTAssertEqual(rejectResp.statusCode, 200)
        let rejectDTO = try decoder.decode(AgentDecisionResponseDTO.self, from: rejectData)
        XCTAssertEqual(rejectDTO.requestId, rejectID)
        XCTAssertEqual(rejectDTO.agent, .opencode)
        XCTAssertEqual(rejectDTO.decision, .reject)
        XCTAssertEqual(rejectDTO.note, "Out of scope")
    }

    // MARK: - Always Allow Session Rules

    func testAlwaysAllowSessionRuleAndClear() async throws {
        let decoder = Self.makeISO8601Decoder()
        let session = try XCTUnwrap(urlSession)
        let requestURL = makeURL(path: "/api/v1/hooks/request")
        let queue = try XCTUnwrap(queueManager)
        let agentSession = "allow-session-\(UUID().uuidString)"

        // Request 1: user clicks Always Allow
        let firstID = "allow-1-\(UUID().uuidString)"
        let firstDTO = makeDTO(
            id: firstID,
            agent: .claudeCode,
            sessionId: agentSession,
            interactionType: .toolPermission,
            toolName: "Bash"
        )
        let firstTask = Task {
            try await Self.sendHookRequest(urlSession: session, url: requestURL, dto: firstDTO)
        }
        let queuedFirstReq = await waitForPendingRequest(id: firstID)
        let firstReq = try XCTUnwrap(queuedFirstReq)
        await MainActor.run {
            queue.alwaysAllow(firstReq)
        }
        let (firstData, firstResp) = try await firstTask.value
        XCTAssertEqual(firstResp.statusCode, 200)
        let firstResult = try decoder.decode(AgentDecisionResponseDTO.self, from: firstData)
        XCTAssertEqual(firstResult.decision, .alwaysAllow)
        XCTAssertEqual(firstResult.alwaysAllowSession, true)

        // Request 2: identical (agent, sessionId, toolName) resolves immediately without queueing
        let secondID = "allow-2-\(UUID().uuidString)"
        let secondDTO = makeDTO(
            id: secondID,
            agent: .claudeCode,
            sessionId: agentSession,
            interactionType: .toolPermission,
            toolName: "Bash"
        )
        let startInstant = CFAbsoluteTimeGetCurrent()
        let (secondData, secondResp) = try await postHookRequest(secondDTO, timeout: 2.0)
        let elapsed = CFAbsoluteTimeGetCurrent() - startInstant

        XCTAssertEqual(secondResp.statusCode, 200)
        XCTAssertLessThan(elapsed, 0.5)
        let secondResult = try decoder.decode(AgentDecisionResponseDTO.self, from: secondData)
        XCTAssertEqual(secondResult.requestId, secondID)
        XCTAssertEqual(secondResult.decision, .alwaysAllow)
        XCTAssertEqual(secondResult.alwaysAllowSession, true)

        let pendingAfterAutoAllow = await MainActor.run { queue.pendingRequests.count }
        XCTAssertEqual(pendingAfterAutoAllow, 0)

        // Request 3: different tool name still blocks and queues
        let diffToolID = "allow-diff-\(UUID().uuidString)"
        let diffToolDTO = makeDTO(
            id: diffToolID,
            agent: .claudeCode,
            sessionId: agentSession,
            interactionType: .toolPermission,
            toolName: "Write"
        )
        let diffToolTask = Task {
            try await Self.sendHookRequest(urlSession: session, url: requestURL, dto: diffToolDTO)
        }
        let queuedDiffToolReq = await waitForPendingRequest(id: diffToolID)
        let diffToolReq = try XCTUnwrap(queuedDiffToolReq)
        await MainActor.run {
            queue.approve(diffToolReq)
        }
        let (_, diffToolResp) = try await diffToolTask.value
        XCTAssertEqual(diffToolResp.statusCode, 200)

        // Clearing session rules makes the original (agent, sessionId, toolName) block again
        await MainActor.run {
            queue.clearSessionAllowRules()
        }

        let afterClearID = "allow-after-clear-\(UUID().uuidString)"
        let afterClearDTO = makeDTO(
            id: afterClearID,
            agent: .claudeCode,
            sessionId: agentSession,
            interactionType: .toolPermission,
            toolName: "Bash"
        )
        let afterClearTask = Task {
            try await Self.sendHookRequest(urlSession: session, url: requestURL, dto: afterClearDTO)
        }
        let queuedAfterClearReq = await waitForPendingRequest(id: afterClearID)
        let afterClearReq = try XCTUnwrap(
            queuedAfterClearReq,
            "Expected request to queue after clearSessionAllowRules()"
        )
        await MainActor.run {
            queue.approve(afterClearReq)
        }
        let (afterClearData, afterClearResp) = try await afterClearTask.value
        XCTAssertEqual(afterClearResp.statusCode, 200)
        let afterClearResult = try decoder.decode(AgentDecisionResponseDTO.self, from: afterClearData)
        XCTAssertEqual(afterClearResult.decision, .approve)
    }

    // MARK: - Disabled Agent & Non-Blocking Requests

    func testDisabledAgentReturnsImmediatePassthrough() async throws {
        let settings = try XCTUnwrap(settingsStore)
        let queue = try XCTUnwrap(queueManager)
        await MainActor.run {
            settings.settings.enabledAgents[.hermes] = false
        }

        let requestID = "hermes-disabled-\(UUID().uuidString)"
        let dto = makeDTO(id: requestID, agent: .hermes, interactionType: .toolPermission, blocking: true)

        let (data, http) = try await postHookRequest(dto, timeout: 2.0)
        XCTAssertEqual(http.statusCode, 200)

        let result = try Self.makeISO8601Decoder().decode(AgentDecisionResponseDTO.self, from: data)
        XCTAssertEqual(result.requestId, requestID)
        XCTAssertEqual(result.agent, .hermes)
        XCTAssertEqual(result.decision, .passthrough)

        let pendingCount = await MainActor.run { queue.pendingRequests.count }
        XCTAssertEqual(pendingCount, 0)
    }

    func testNonBlockingRequestReturns202AndRemainsQueued() async throws {
        let queue = try XCTUnwrap(queueManager)
        let state = try XCTUnwrap(appState)
        let requestID = "nonblocking-\(UUID().uuidString)"
        let dto = makeDTO(id: requestID, agent: .codex, interactionType: .question, blocking: false)

        let (data, http) = try await postHookRequest(dto, timeout: 2.0)
        XCTAssertEqual(http.statusCode, 202)

        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["accepted"] as? Bool, true)
        XCTAssertEqual(json["requestId"] as? String, requestID)

        let queued = await waitForPendingRequest(id: requestID)
        XCTAssertNotNil(queued)
        let (count, badgeCount) = await MainActor.run {
            (queue.pendingRequests.count, state.pendingAgentCount)
        }
        XCTAssertEqual(count, 1)
        XCTAssertEqual(badgeCount, 1)
    }

    // MARK: - Pending List & Respond Endpoints

    func testPendingListAndRespondEndpoint() async throws {
        let session = try XCTUnwrap(urlSession)
        let requestURL = makeURL(path: "/api/v1/hooks/request")
        let requestID = "respond-test-\(UUID().uuidString)"
        let dto = makeDTO(id: requestID, agent: .antigravity, interactionType: .toolPermission, blocking: true)

        let blockingTask = Task {
            try await Self.sendHookRequest(urlSession: session, url: requestURL, dto: dto, timeout: 10.0)
        }

        let queuedRespondReq = await waitForPendingRequest(id: requestID)
        _ = try XCTUnwrap(queuedRespondReq)

        // GET /api/v1/hooks/pending contains our queued request
        let (pendingData, pendingResp) = try await urlSession.data(from: makeURL(path: "/api/v1/hooks/pending"))
        XCTAssertEqual((pendingResp as? HTTPURLResponse)?.statusCode, 200)
        let pendingList = try XCTUnwrap(try JSONSerialization.jsonObject(with: pendingData) as? [[String: Any]])
        XCTAssertTrue(pendingList.contains(where: { ($0["id"] as? String) == requestID }))

        // POST /api/v1/hooks/respond for unknown ID -> 404
        let unknownDecision = AgentDecisionResponseDTO(
            requestId: "does-not-exist-\(UUID().uuidString)",
            agent: .antigravity,
            decision: .approve
        )
        var unknownReq = URLRequest(url: makeURL(path: "/api/v1/hooks/respond"))
        unknownReq.httpMethod = "POST"
        unknownReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        unknownReq.httpBody = try Self.makeISO8601Encoder().encode(unknownDecision)
        let (_, unknownResp) = try await urlSession.data(for: unknownReq)
        XCTAssertEqual((unknownResp as? HTTPURLResponse)?.statusCode, 404)

        // POST /api/v1/hooks/respond for valid ID -> 200 and unblocks original request
        let validDecision = AgentDecisionResponseDTO(
            requestId: requestID,
            agent: .antigravity,
            decision: .approve,
            note: "Approved via API"
        )
        var validReq = URLRequest(url: makeURL(path: "/api/v1/hooks/respond"))
        validReq.httpMethod = "POST"
        validReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        validReq.httpBody = try Self.makeISO8601Encoder().encode(validDecision)
        let (respondData, respondResp) = try await urlSession.data(for: validReq)
        XCTAssertEqual((respondResp as? HTTPURLResponse)?.statusCode, 200)
        let respondJSON = try XCTUnwrap(try JSONSerialization.jsonObject(with: respondData) as? [String: Any])
        XCTAssertEqual(respondJSON["ok"] as? Bool, true)
        XCTAssertEqual(respondJSON["requestId"] as? String, requestID)

        let (origData, origResp) = try await blockingTask.value
        XCTAssertEqual(origResp.statusCode, 200)
        let origResult = try Self.makeISO8601Decoder().decode(AgentDecisionResponseDTO.self, from: origData)
        XCTAssertEqual(origResult.requestId, requestID)
        XCTAssertEqual(origResult.decision, .approve)
        XCTAssertEqual(origResult.note, "Approved via API")
    }

    // MARK: - WebSocket Upgrade & Broadcast

    func testWebSocketUpgradeAuthAndBroadcastEvents() async throws {
        let token = "ws-token-\(UUID().uuidString)"
        let session = try XCTUnwrap(urlSession)
        let requestURL = makeURL(path: "/api/v1/hooks/request")
        let queue = try XCTUnwrap(queueManager)
        await hookServer.setBearerToken(token)

        // Unauthorized /ws request is rejected with 401 before upgrade
        let (_, unauthWSResp) = try await session.data(from: makeURL(path: "/ws"))
        XCTAssertEqual((unauthWSResp as? HTTPURLResponse)?.statusCode, 401)

        let wsURL = try XCTUnwrap(URL(string: "ws://127.0.0.1:\(boundPort)/ws?token=\(token)"))
        let wsTask = session.webSocketTask(with: wsURL)
        wsTask.resume()
        defer {
            wsTask.cancel(with: .normalClosure, reason: nil)
        }

        // Send "ping" and await "pong" to confirm upgrade & server-side client registration
        try await wsTask.send(.string("ping"))
        let pongMessage = try await wsTask.receive()
        if case .string(let text) = pongMessage {
            let obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
            XCTAssertEqual(obj["type"] as? String, "pong")
        } else {
            XCTFail("Expected text pong message from WebSocket server")
        }

        // Trigger a blocking hook request and expect request_added broadcast
        let requestID = "ws-req-\(UUID().uuidString)"
        let dto = makeDTO(id: requestID, agent: .claudeCode, interactionType: .toolPermission, blocking: true)
        let httpTask = Task {
            try await Self.sendHookRequest(
                urlSession: session,
                url: requestURL,
                dto: dto,
                bearerToken: token,
                timeout: 10.0
            )
        }

        let addedMessage = try await wsTask.receive()
        if case .string(let text) = addedMessage {
            let envelope = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
            XCTAssertEqual(envelope["type"] as? String, "request_added")
            let payload = try XCTUnwrap(envelope["payload"] as? [String: Any])
            XCTAssertEqual(payload["id"] as? String, requestID)
            XCTAssertEqual(payload["agent"] as? String, AgentKind.claudeCode.rawValue)
        } else {
            XCTFail("Expected text request_added WebSocket broadcast")
        }

        // Resolve request and expect request_resolved broadcast
        let queuedWSReq = await waitForPendingRequest(id: requestID)
        let queued = try XCTUnwrap(queuedWSReq)
        await MainActor.run {
            queue.approve(queued)
        }

        let resolvedMessage = try await wsTask.receive()
        if case .string(let text) = resolvedMessage {
            let envelope = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
            XCTAssertEqual(envelope["type"] as? String, "request_resolved")
            let payload = try XCTUnwrap(envelope["payload"] as? [String: Any])
            XCTAssertEqual(payload["requestId"] as? String, requestID)
            XCTAssertEqual(payload["decision"] as? String, AgentDecisionKind.approve.rawValue)
        } else {
            XCTFail("Expected text request_resolved WebSocket broadcast")
        }

        let (_, httpResp) = try await httpTask.value
        XCTAssertEqual(httpResp.statusCode, 200)
    }

    // MARK: - HookInstallerService Snippet Sanity

    @MainActor
    func testHookInstallerConfigSnippetsAllAgents() {
        let port = 7842
        let token = "sample-token"
        for agent in AgentKind.allCases {
            let snippet = HookInstallerService.configSnippet(
                for: agent,
                port: port,
                bearerToken: token
            )
            XCTAssertFalse(snippet.isEmpty, "Config snippet should not be empty for \(agent.rawValue)")
            XCTAssertTrue(snippet.contains(String(port)), "Snippet should include port for \(agent.rawValue)")
            XCTAssertTrue(snippet.contains(token), "Snippet should include bearer token for \(agent.rawValue)")
        }
    }

    // MARK: - Wave 4 Security, Protocol & Reliability Tests

    private func sendRawTCP(port: UInt16, payload: String, timeoutSeconds: TimeInterval = 5.0) async throws -> String {
        let nwPort = try XCTUnwrap(NWEndpoint.Port(rawValue: port))
        let connection = NWConnection(host: .ipv4(.loopback), port: nwPort, using: .tcp)
        let queue = DispatchQueue(label: "test.raw.tcp.\(UUID().uuidString)")
        defer { connection.cancel() }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            final class Once: @unchecked Sendable {
                private let lock = NSLock()
                private var done = false
                func claim() -> Bool {
                    lock.lock()
                    defer { lock.unlock() }
                    if done { return false }
                    done = true
                    return true
                }
            }
            let once = Once()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.claim() { continuation.resume() }
                case .failed(let error):
                    if once.claim() { continuation.resume(throwing: error) }
                case .cancelled:
                    if once.claim() { continuation.resume(throwing: CancellationError()) }
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: Data(payload.utf8), completion: .contentProcessed { error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }

        var responseData = Data()
        let deadline = CFAbsoluteTimeGetCurrent() + timeoutSeconds
        while CFAbsoluteTimeGetCurrent() < deadline {
            let (chunk, isComplete) = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Data, Bool), Error>) in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, complete, error in
                    if let error = error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(returning: (data ?? Data(), complete))
                    }
                }
            }
            responseData.append(chunk)
            if isComplete || responseData.count > 0 && chunk.isEmpty {
                break
            }
            if let text = String(data: responseData, encoding: .utf8),
               let sepRange = text.range(of: "\r\n\r\n") {
                let headerText = String(text[..<sepRange.lowerBound])
                if headerText.lowercased().contains("content-length:") {
                    let bodyBytes = responseData.count - text[..<sepRange.upperBound].utf8.count
                    let clLine = headerText.components(separatedBy: "\r\n")
                        .first { $0.lowercased().hasPrefix("content-length:") }
                    if let clLine = clLine,
                       let expected = Int(clLine.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)),
                       bodyBytes >= expected {
                        break
                    }
                }
            }
        }
        return String(decoding: responseData, as: UTF8.self)
    }

    func testOriginAndHostProtectionsRejectWith403() async throws {
        // Origin header rejected with 403 on /api/v1/hooks/pending
        var pendingReq = URLRequest(url: makeURL(path: "/api/v1/hooks/pending"))
        pendingReq.setValue("https://evil.example", forHTTPHeaderField: "Origin")
        let (_, pendingResp) = try await urlSession.data(for: pendingReq)
        XCTAssertEqual((pendingResp as? HTTPURLResponse)?.statusCode, 403)

        // Origin header rejected with 403 on /api/v1/hooks/request
        var postReq = URLRequest(url: makeURL(path: "/api/v1/hooks/request"))
        postReq.httpMethod = "POST"
        postReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        postReq.setValue("https://evil.example", forHTTPHeaderField: "Origin")
        postReq.httpBody = try Self.makeISO8601Encoder().encode(
            makeDTO(agent: .claudeCode, interactionType: .toolPermission, blocking: false)
        )
        let (_, postResp) = try await urlSession.data(for: postReq)
        XCTAssertEqual((postResp as? HTTPURLResponse)?.statusCode, 403)

        // Origin header rejected with 403 on /ws
        var wsReq = URLRequest(url: makeURL(path: "/ws"))
        wsReq.setValue("https://evil.example", forHTTPHeaderField: "Origin")
        wsReq.setValue("websocket", forHTTPHeaderField: "Upgrade")
        wsReq.setValue("Upgrade", forHTTPHeaderField: "Connection")
        wsReq.setValue("dGhlIHNhbXBsZSBub25jZQ==", forHTTPHeaderField: "Sec-WebSocket-Key")
        wsReq.setValue("13", forHTTPHeaderField: "Sec-WebSocket-Version")
        let (_, wsResp) = try await urlSession.data(for: wsReq)
        XCTAssertEqual((wsResp as? HTTPURLResponse)?.statusCode, 403)

        // Disallowed Host header rejected with 403 via raw TCP socket
        let rawRequest = [
            "GET /health HTTP/1.1",
            "Host: evil.example:7842",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")
        let rawResponse = try await sendRawTCP(port: boundPort, payload: rawRequest)
        XCTAssertTrue(
            rawResponse.hasPrefix("HTTP/1.1 403 Forbidden"),
            "Expected 403 for disallowed Host header, got: \(rawResponse)"
        )
    }

    func testExpect100ContinueAndInvalidContentLength() async throws {
        // 1) Expect: 100-continue with header sent first, then body after receiving 100 Continue
        let bodyDict: [String: Any] = [
            "id": "expect-100-\(UUID().uuidString)",
            "agent": AgentKind.claudeCode.rawValue,
            "interactionType": AgentInteractionType.question.rawValue,
            "question": "Continue?",
            "blocking": false
        ]
        let bodyData = try JSONSerialization.data(withJSONObject: bodyDict)
        let bodyString = String(decoding: bodyData, as: UTF8.self)

        let nwPort = try XCTUnwrap(NWEndpoint.Port(rawValue: boundPort))
        let connection = NWConnection(host: .ipv4(.loopback), port: nwPort, using: .tcp)
        let queue = DispatchQueue(label: "test.expect100.\(UUID().uuidString)")
        defer { connection.cancel() }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.stateUpdateHandler = { state in
                if case .ready = state {
                    continuation.resume()
                } else if case .failed(let error) = state {
                    continuation.resume(throwing: error)
                }
            }
            connection.start(queue: queue)
        }

        let headers = [
            "POST /api/v1/hooks/request HTTP/1.1",
            "Host: 127.0.0.1:\(boundPort)",
            "Content-Type: application/json",
            "Content-Length: \(bodyData.count)",
            "Expect: 100-continue",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: Data(headers.utf8), completion: .contentProcessed { error in
                if let error = error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }

        let interimData = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, error in
                if let error = error { continuation.resume(throwing: error) } else { continuation.resume(returning: data ?? Data()) }
            }
        }
        let interimText = String(decoding: interimData, as: UTF8.self)
        XCTAssertTrue(interimText.hasPrefix("HTTP/1.1 100 Continue"), "Expected 100 Continue, got: \(interimText)")

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: Data(bodyString.utf8), completion: .contentProcessed { error in
                if let error = error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }

        var finalData = Data()
        for _ in 0..<4 {
            let (chunk, complete) = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Data, Bool), Error>) in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, done, error in
                    if let error = error { continuation.resume(throwing: error) } else { continuation.resume(returning: (data ?? Data(), done)) }
                }
            }
            finalData.append(chunk)
            if complete || chunk.isEmpty { break }
        }
        let finalText = String(decoding: finalData, as: UTF8.self)
        XCTAssertTrue(finalText.hasPrefix("HTTP/1.1 202 Accepted"), "Expected 202 Accepted after body, got: \(finalText)")

        // 2) Invalid non-numeric Content-Length -> 400
        let invalidCLRequest = [
            "POST /api/v1/hooks/request HTTP/1.1",
            "Host: 127.0.0.1:\(boundPort)",
            "Content-Type: application/json",
            "Content-Length: not-a-number",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")
        let invalidCLResponse = try await sendRawTCP(port: boundPort, payload: invalidCLRequest)
        XCTAssertTrue(
            invalidCLResponse.hasPrefix("HTTP/1.1 400 Bad Request"),
            "Expected 400 for invalid Content-Length, got: \(invalidCLResponse)"
        )

        // 3) Conflicting duplicate Content-Length -> 400
        let dupCLRequest = [
            "POST /api/v1/hooks/request HTTP/1.1",
            "Host: 127.0.0.1:\(boundPort)",
            "Content-Type: application/json",
            "Content-Length: 5",
            "Content-Length: 10",
            "Connection: close",
            "",
            "hello"
        ].joined(separator: "\r\n")
        let dupCLResponse = try await sendRawTCP(port: boundPort, payload: dupCLRequest)
        XCTAssertTrue(
            dupCLResponse.hasPrefix("HTTP/1.1 400 Bad Request"),
            "Expected 400 for conflicting duplicate Content-Length, got: \(dupCLResponse)"
        )
    }

    func testDuplicateRequestIDSupersedesFirstContinuationAndResolvesSecond() async throws {
        let queue = try XCTUnwrap(queueManager)
        let sharedID = "dup-\(UUID().uuidString)"

        let firstRequest = AgentRequest(
            id: sharedID,
            agent: .claudeCode,
            sessionId: "sess-1",
            interactionType: .toolPermission,
            title: "First request",
            toolName: "Bash",
            blocking: true
        )
        let secondRequest = AgentRequest(
            id: sharedID,
            agent: .claudeCode,
            sessionId: "sess-1",
            interactionType: .toolPermission,
            title: "Second request",
            toolName: "Read",
            blocking: true
        )

        let firstTask = Task { @MainActor in
            await queue.handleIncomingRequest(firstRequest)
        }
        _ = await waitForPendingRequest(id: sharedID)

        let secondTask = Task { @MainActor in
            await queue.handleIncomingRequest(secondRequest)
        }

        // First continuation must be resumed immediately as superseded (.passthrough).
        let firstDecision = await firstTask.value
        XCTAssertEqual(firstDecision.decision, .passthrough)

        // Wait until the replacement is registered, then approve it.
        let deadline = CFAbsoluteTimeGetCurrent() + 2.0
        var activeReplacement: AgentRequest?
        while CFAbsoluteTimeGetCurrent() < deadline {
            activeReplacement = await MainActor.run {
                queue.pendingRequests.first(where: { $0.id == sharedID && $0.title == "Second request" })
            }
            if activeReplacement != nil { break }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        let replacement = try XCTUnwrap(activeReplacement)
        await MainActor.run {
            queue.approve(replacement)
        }

        let secondDecision = await secondTask.value
        XCTAssertEqual(secondDecision.decision, .approve)
        let remaining = await MainActor.run { queue.pendingRequests.count }
        XCTAssertEqual(remaining, 0)
    }

    func testAlwaysAllowRefusesWildcardRuleWhenToolOrSessionEmpty() async throws {
        let queue = try XCTUnwrap(queueManager)

        // Missing toolName
        let missingToolReq1 = AgentRequest(
            id: "no-tool-1-\(UUID().uuidString)",
            agent: .claudeCode,
            sessionId: "valid-session",
            interactionType: .toolPermission,
            title: "No tool 1",
            toolName: "   ",
            blocking: true
        )
        let t1 = Task { @MainActor in await queue.handleIncomingRequest(missingToolReq1) }
        let found1 = await waitForPendingRequest(id: missingToolReq1.id)
        let queued1 = try XCTUnwrap(found1)
        await MainActor.run { queue.alwaysAllow(queued1) }
        let d1 = await t1.value
        XCTAssertEqual(d1.alwaysAllowSession, false)

        // Follow-up request with same session and empty toolName must NOT auto-allow.
        let missingToolReq2 = AgentRequest(
            id: "no-tool-2-\(UUID().uuidString)",
            agent: .claudeCode,
            sessionId: "valid-session",
            interactionType: .toolPermission,
            title: "No tool 2",
            toolName: "",
            blocking: true
        )
        let t2 = Task { @MainActor in await queue.handleIncomingRequest(missingToolReq2) }
        let found2 = await waitForPendingRequest(id: missingToolReq2.id)
        let queued2 = try XCTUnwrap(
            found2,
            "Expected request with empty toolName to queue instead of matching wildcard rule"
        )
        await MainActor.run { queue.deny(queued2) }
        let d2 = await t2.value
        XCTAssertEqual(d2.decision, .deny)

        // Missing sessionId
        let missingSessionReq1 = AgentRequest(
            id: "no-session-1-\(UUID().uuidString)",
            agent: .codex,
            sessionId: "",
            interactionType: .toolPermission,
            title: "No session 1",
            toolName: "Bash",
            blocking: true
        )
        let t3 = Task { @MainActor in await queue.handleIncomingRequest(missingSessionReq1) }
        let found3 = await waitForPendingRequest(id: missingSessionReq1.id)
        let queued3 = try XCTUnwrap(found3)
        await MainActor.run { queue.alwaysAllow(queued3) }
        let d3 = await t3.value
        XCTAssertEqual(d3.alwaysAllowSession, false)

        // Follow-up request with empty sessionId and same toolName must NOT auto-allow.
        let missingSessionReq2 = AgentRequest(
            id: "no-session-2-\(UUID().uuidString)",
            agent: .codex,
            sessionId: "   ",
            interactionType: .toolPermission,
            title: "No session 2",
            toolName: "Bash",
            blocking: true
        )
        let t4 = Task { @MainActor in await queue.handleIncomingRequest(missingSessionReq2) }
        let found4 = await waitForPendingRequest(id: missingSessionReq2.id)
        let queued4 = try XCTUnwrap(
            found4,
            "Expected request with empty sessionId to queue instead of matching wildcard rule"
        )
        await MainActor.run { queue.deny(queued4) }
        let d4 = await t4.value
        XCTAssertEqual(d4.decision, .deny)
    }

    @MainActor
    func testHookInstallerJSONSnippetsEscapeSpecialTokenCharacters() throws {
        let nastyToken = "tok\"en$1'2"
        let jsonAgents: [AgentKind] = [.claudeCode, .antigravity, .opencode]

        for agent in jsonAgents {
            let snippet = HookInstallerService.configSnippet(
                for: agent,
                port: 7842,
                bearerToken: nastyToken
            )
            let data = try XCTUnwrap(snippet.data(using: .utf8))
            let parsed = try XCTUnwrap(
                try JSONSerialization.jsonObject(with: data) as? [String: Any],
                "Expected valid JSON for \(agent.rawValue), got:\n\(snippet)"
            )
            XCTAssertNotNil(parsed["hooks"] as? [String: Any])
            XCTAssertTrue(snippet.contains("7842"))
        }
    }
}
