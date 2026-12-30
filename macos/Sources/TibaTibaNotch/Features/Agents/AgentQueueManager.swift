import Combine
import Foundation

@MainActor
public final class AgentQueueManager: ObservableObject {
    @Published public private(set) var pendingRequests: [AgentRequest] = []
    @Published public var selectedAgentFilter: AgentKind? = nil {
        didSet {
            ensureValidSelection()
        }
    }
    @Published public var selectedRequestId: String? = nil
    @Published public private(set) var serverIsRunning: Bool = false
    @Published public private(set) var serverBoundPort: UInt16 = 0
    @Published public private(set) var lastServerError: String? = nil

    private struct AllowRule: Hashable {
        let agent: AgentKind
        let sessionId: String
        let toolName: String
    }

    private static let maxPendingRequests = 100
    private static let maxSessionAllowRules = 200

    private let appState: AppState
    private let settingsStore: SettingsStore
    private let hookServer: LocalHookServer

    private var sessionAllowRules: Set<AllowRule> = []
    private var sessionAllowRuleOrder: [AllowRule] = []
    private var pendingContinuations: [String: CheckedContinuation<AgentDecision, Never>] = [:]
    private var continuationTokens: [String: UUID] = [:]
    private var resolvedEarlyDecisions: [String: AgentDecision] = [:]

    private var handlersBindingTask: Task<Void, Never>?
    private var serverLifecycleTask: Task<Void, Never>?
    private var lifecycleGeneration: UInt64 = 0

    public init(
        appState: AppState,
        settingsStore: SettingsStore,
        hookServer: LocalHookServer
    ) {
        self.appState = appState
        self.settingsStore = settingsStore
        self.hookServer = hookServer
    }

    // MARK: - Computed Properties

    public var filteredRequests: [AgentRequest] {
        guard let filter = selectedAgentFilter else {
            return pendingRequests
        }
        return pendingRequests.filter { $0.agent == filter }
    }

    public var activeRequest: AgentRequest? {
        let list = filteredRequests
        guard !list.isEmpty else { return nil }
        if let selectedId = selectedRequestId,
           let matched = list.first(where: { $0.id == selectedId }) {
            return matched
        }
        return list.first
    }

    public var activeIndexInFiltered: Int? {
        guard let active = activeRequest else { return nil }
        return filteredRequests.firstIndex(where: { $0.id == active.id })
    }

    public func pendingCount(for agent: AgentKind) -> Int {
        pendingRequests.reduce(0) { count, request in
            count + (request.agent == agent ? 1 : 0)
        }
    }

    public var enabledAgentCount: Int {
        AgentKind.allCases.filter { settingsStore.isAgentEnabled($0) }.count
    }

    // MARK: - Queue Navigation

    public func selectPrevious() {
        let list = filteredRequests
        guard list.count > 1 else { return }
        let currentIndex = activeIndexInFiltered ?? 0
        let prevIndex = (currentIndex - 1 + list.count) % list.count
        selectedRequestId = list[prevIndex].id
    }

    public func selectNext() {
        let list = filteredRequests
        guard list.count > 1 else { return }
        let currentIndex = activeIndexInFiltered ?? 0
        let nextIndex = (currentIndex + 1) % list.count
        selectedRequestId = list[nextIndex].id
    }

    // MARK: - Session Allow Rules

    public func clearSessionAllowRules() {
        sessionAllowRules.removeAll()
        sessionAllowRuleOrder.removeAll()
    }

    private func normalizedAllowRule(for request: AgentRequest) -> AllowRule? {
        guard request.interactionType == .toolPermission else { return nil }
        let sessionId = request.sessionId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let toolName = request.toolName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !sessionId.isEmpty, !toolName.isEmpty else { return nil }
        return AllowRule(agent: request.agent, sessionId: sessionId, toolName: toolName)
    }

    private func isAllowedBySessionRule(_ request: AgentRequest) -> Bool {
        guard let rule = normalizedAllowRule(for: request) else { return false }
        return sessionAllowRules.contains(rule)
    }

    @discardableResult
    private func recordSessionAllowRule(for request: AgentRequest) -> Bool {
        guard let rule = normalizedAllowRule(for: request) else { return false }
        if sessionAllowRules.contains(rule) {
            return true
        }
        while sessionAllowRules.count >= Self.maxSessionAllowRules, !sessionAllowRuleOrder.isEmpty {
            let evicted = sessionAllowRuleOrder.removeFirst()
            sessionAllowRules.remove(evicted)
        }
        sessionAllowRules.insert(rule)
        sessionAllowRuleOrder.append(rule)
        return true
    }

    // MARK: - Incoming Request Handling

    public func handleIncomingRequest(_ request: AgentRequest) async -> AgentDecision {
        // Respect per-agent toggle in Settings.
        guard settingsStore.isAgentEnabled(request.agent) else {
            return AgentDecision(
                requestId: request.id,
                agent: request.agent,
                decision: .passthrough,
                note: "\(request.agent.displayName) is disabled in TibaTibaNotch"
            )
        }

        // Fast-path session Always Allow rule for tool permission requests.
        if isAllowedBySessionRule(request) {
            return AgentDecision(
                requestId: request.id,
                agent: request.agent,
                decision: .alwaysAllow,
                note: "Allowed by session rule",
                alwaysAllowSession: true
            )
        }

        let requestId = request.id
        let agent = request.agent

        // Supersede any existing duplicate request ID safely before inserting the new one.
        if let existingIndex = pendingRequests.firstIndex(where: { $0.id == requestId }) {
            pendingRequests.remove(at: existingIndex)
        }
        if let previousContinuation = pendingContinuations.removeValue(forKey: requestId) {
            continuationTokens.removeValue(forKey: requestId)
            previousContinuation.resume(returning: AgentDecision(
                requestId: requestId,
                agent: agent,
                decision: .passthrough,
                note: "Superseded by duplicate request"
            ))
        }
        resolvedEarlyDecisions.removeValue(forKey: requestId)

        // Cap queue growth: evict oldest non-blocking notification first.
        evictIfNeededForNewRequest()

        pendingRequests.append(request)
        if selectedRequestId == nil || activeRequest == nil {
            selectedRequestId = requestId
        }
        appState.pendingAgentCount = pendingRequests.count

        // Trigger compact pill alert immediately (< 100 ms target).
        let alertSubtitle: String
        if let tool = request.toolName, !tool.isEmpty {
            alertSubtitle = tool
        } else if let question = request.question, !question.isEmpty {
            alertSubtitle = question
        } else if let summary = request.planSummary, !summary.isEmpty {
            alertSubtitle = summary
        } else {
            alertSubtitle = request.title
        }

        appState.showCompactAlert(
            CompactAlert(
                sourceIcon: request.agent.iconName,
                accentHex: request.agent.accentHex,
                title: "\(request.agent.displayName) · \(request.interactionType.displayName)",
                subtitle: alertSubtitle,
                badgeCount: pendingRequests.count,
                targetTab: .agents
            ),
            autoDismissAfter: 6.0
        )

        broadcastRequestAdded(request)

        guard request.blocking else {
            return AgentDecision(
                requestId: requestId,
                agent: agent,
                decision: .passthrough,
                note: "Queued non-blocking notification"
            )
        }

        let registrationToken = UUID()
        continuationTokens[requestId] = registrationToken

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // If superseded before attaching continuation, resume immediately without touching the replacement.
                guard continuationTokens[requestId] == registrationToken else {
                    continuation.resume(returning: AgentDecision(
                        requestId: requestId,
                        agent: agent,
                        decision: .passthrough,
                        note: "Superseded by duplicate request"
                    ))
                    return
                }
                if let earlyDecision = resolvedEarlyDecisions.removeValue(forKey: requestId) {
                    continuationTokens.removeValue(forKey: requestId)
                    continuation.resume(returning: earlyDecision)
                    return
                }
                pendingContinuations[requestId] = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelPendingRequest(id: requestId, agent: agent, token: registrationToken)
            }
        }
    }

    private func evictIfNeededForNewRequest() {
        while pendingRequests.count >= Self.maxPendingRequests {
            let evictIndex = pendingRequests.firstIndex(where: { !$0.blocking }) ?? 0
            let evicted = pendingRequests[evictIndex]
            let evictedId = evicted.id
            let continuation = pendingContinuations.removeValue(forKey: evictedId)
            continuationTokens.removeValue(forKey: evictedId)
            resolvedEarlyDecisions.removeValue(forKey: evictedId)
            _ = removePendingRequest(id: evictedId)
            let decision = AgentDecision(
                requestId: evictedId,
                agent: evicted.agent,
                decision: .passthrough,
                note: "Evicted because pending queue reached capacity"
            )
            continuation?.resume(returning: decision)
            broadcastRequestResolved(decision)
        }
    }

    private func cancelPendingRequest(id: String, agent: AgentKind, token: UUID) {
        // Ignore stale cancellation from a superseded or already-resolved registration.
        guard continuationTokens[id] == token else { return }

        let timeoutDecision = AgentDecision(
            requestId: id,
            agent: agent,
            decision: .timeout,
            note: "Request cancelled or timed out"
        )

        if let continuation = pendingContinuations.removeValue(forKey: id) {
            continuationTokens.removeValue(forKey: id)
            _ = removePendingRequest(id: id)
            broadcastRequestResolved(timeoutDecision)
            continuation.resume(returning: timeoutDecision)
        } else {
            resolvedEarlyDecisions[id] = timeoutDecision
            _ = removePendingRequest(id: id)
            broadcastRequestResolved(timeoutDecision)
        }
    }

    @discardableResult
    private func removePendingRequest(id: String) -> AgentRequest? {
        let wasSelected = (selectedRequestId == id)
        var removed: AgentRequest?
        if let index = pendingRequests.firstIndex(where: { $0.id == id }) {
            removed = pendingRequests.remove(at: index)
        }

        ensureValidSelection()
        appState.pendingAgentCount = pendingRequests.count

        if wasSelected && appState.selectedTab == .agents {
            appState.isTextInputActive = false
        }

        if pendingRequests.isEmpty && appState.compactAlert?.targetTab == .agents {
            appState.dismissCompactAlert()
        } else if let currentAlert = appState.compactAlert, currentAlert.targetTab == .agents {
            appState.compactAlert = CompactAlert(
                id: currentAlert.id,
                sourceIcon: currentAlert.sourceIcon,
                accentHex: currentAlert.accentHex,
                title: currentAlert.title,
                subtitle: currentAlert.subtitle,
                badgeCount: pendingRequests.count,
                targetTab: currentAlert.targetTab,
                createdAt: currentAlert.createdAt
            )
        }

        return removed
    }

    private func resumeAllPendingContinuationsAsPassthrough() {
        let continuations = pendingContinuations
        pendingContinuations.removeAll()
        continuationTokens.removeAll()
        resolvedEarlyDecisions.removeAll()

        for (requestId, continuation) in continuations {
            let agent = pendingRequests.first(where: { $0.id == requestId })?.agent ?? .claudeCode
            continuation.resume(returning: AgentDecision(
                requestId: requestId,
                agent: agent,
                decision: .passthrough,
                note: "Hook server stopped"
            ))
        }
    }

    // MARK: - User Actions

    public func approve(_ request: AgentRequest) {
        let decision = AgentDecision(
            requestId: request.id,
            agent: request.agent,
            decision: .approve
        )
        _ = resolve(decision)
    }

    public func deny(_ request: AgentRequest, note: String? = nil) {
        let trimmedNote = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let decision = AgentDecision(
            requestId: request.id,
            agent: request.agent,
            decision: .deny,
            note: (trimmedNote?.isEmpty == false) ? trimmedNote : nil
        )
        _ = resolve(decision)
    }

    public func alwaysAllow(_ request: AgentRequest) {
        let recorded = recordSessionAllowRule(for: request)
        let decision = AgentDecision(
            requestId: request.id,
            agent: request.agent,
            decision: recorded ? .alwaysAllow : .approve,
            note: recorded ? "Always allowed for this session" : "Approved once (missing session or tool name)",
            alwaysAllowSession: recorded
        )
        _ = resolve(decision)
    }

    public func approvePlan(_ request: AgentRequest) {
        let decision = AgentDecision(
            requestId: request.id,
            agent: request.agent,
            decision: .approve
        )
        _ = resolve(decision)
    }

    public func requestChanges(_ request: AgentRequest, note: String) {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let decision = AgentDecision(
            requestId: request.id,
            agent: request.agent,
            decision: .requestChanges,
            note: trimmed.isEmpty ? nil : trimmed
        )
        _ = resolve(decision)
    }

    public func rejectPlan(_ request: AgentRequest, note: String? = nil) {
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let decision = AgentDecision(
            requestId: request.id,
            agent: request.agent,
            decision: .reject,
            note: (trimmed?.isEmpty == false) ? trimmed : nil
        )
        _ = resolve(decision)
    }

    public func answerQuestion(_ request: AgentRequest, option: String?, text: String?) {
        let trimmedOption = option?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedText = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        let decision = AgentDecision(
            requestId: request.id,
            agent: request.agent,
            decision: .answer,
            selectedOption: (trimmedOption?.isEmpty == false) ? trimmedOption : nil,
            answerText: (trimmedText?.isEmpty == false) ? trimmedText : nil
        )
        _ = resolve(decision)
    }

    @discardableResult
    public func resolve(_ decision: AgentDecision) -> Bool {
        if let requestIndex = pendingRequests.firstIndex(where: { $0.id == decision.requestId }) {
            let matchedRequest = pendingRequests[requestIndex]
            guard decision.agent == matchedRequest.agent else {
                return false
            }

            let continuation = pendingContinuations.removeValue(forKey: decision.requestId)
            continuationTokens.removeValue(forKey: decision.requestId)
            resolvedEarlyDecisions.removeValue(forKey: decision.requestId)
            _ = removePendingRequest(id: decision.requestId)

            if decision.decision == .alwaysAllow || decision.alwaysAllowSession {
                recordSessionAllowRule(for: matchedRequest)
            }

            continuation?.resume(returning: decision)
            broadcastRequestResolved(decision)
            return true
        }

        if let continuation = pendingContinuations.removeValue(forKey: decision.requestId) {
            continuationTokens.removeValue(forKey: decision.requestId)
            resolvedEarlyDecisions.removeValue(forKey: decision.requestId)
            _ = removePendingRequest(id: decision.requestId)
            continuation.resume(returning: decision)
            broadcastRequestResolved(decision)
            return true
        }

        return false
    }

    // MARK: - Server Wiring & Lifecycle

    public func bindServerHandlers(
        onYTMusicUpdate: (@Sendable (YTMusicBridgePayload) async -> [String])? = nil,
        onYTMusicWaitCommand: (@Sendable () async -> [String])? = nil
    ) {
        let previousBind = handlersBindingTask
        handlersBindingTask = Task { @MainActor [weak self] in
            await previousBind?.value
            guard let self = self else { return }
            await self.hookServer.setStatusHandler { [weak self] running, port in
                Task { @MainActor [weak self] in
                    self?.serverIsRunning = running
                    self?.serverBoundPort = port
                }
            }
            await self.hookServer.setHandlers(
                onIncomingRequest: { [weak self] request in
                    guard let self = self else {
                        return AgentDecision(
                            requestId: request.id,
                            agent: request.agent,
                            decision: .passthrough
                        )
                    }
                    return await self.handleIncomingRequest(request)
                },
                onListPending: { [weak self] in
                    await MainActor.run {
                        self?.pendingRequests ?? []
                    }
                },
                onRespondDecision: { [weak self] decision in
                    await MainActor.run {
                        self?.resolve(decision) ?? false
                    }
                },
                onYTMusicUpdate: onYTMusicUpdate,
                onYTMusicWaitCommand: onYTMusicWaitCommand
            )
        }
    }

    public func startServer() {
        let port = UInt16(validatedPort())
        let token = settingsStore.settings.hookBearerToken
        lastServerError = nil

        enqueueServerLifecycle { [weak self] generation in
            guard let self = self, self.lifecycleGeneration == generation else { return }
            do {
                try await self.hookServer.start(port: port, bearerToken: token)
                guard self.lifecycleGeneration == generation else { return }
                self.lastServerError = nil
            } catch {
                guard self.shouldReportServerError(error, generation: generation) else { return }
                self.lastServerError = error.localizedDescription
                self.serverIsRunning = false
                self.serverBoundPort = 0
            }
        }
    }

    public func stopServer() {
        resumeAllPendingContinuationsAsPassthrough()

        enqueueServerLifecycle { [weak self] generation in
            guard let self = self else { return }
            await self.hookServer.stop()
            guard self.lifecycleGeneration == generation else { return }
            self.lastServerError = nil
        }
    }

    public func restartServer() {
        let port = UInt16(validatedPort())
        let token = settingsStore.settings.hookBearerToken
        lastServerError = nil

        enqueueServerLifecycle { [weak self] generation in
            guard let self = self, self.lifecycleGeneration == generation else { return }
            do {
                try await self.hookServer.restart(port: port, bearerToken: token)
                guard self.lifecycleGeneration == generation else { return }
                self.lastServerError = nil
            } catch {
                guard self.shouldReportServerError(error, generation: generation) else { return }
                self.lastServerError = error.localizedDescription
                self.serverIsRunning = false
                self.serverBoundPort = 0
            }
        }
    }

    public func shutdown() {
        stopServer()
    }

    private func enqueueServerLifecycle(
        _ action: @escaping @MainActor (UInt64) async -> Void
    ) {
        lifecycleGeneration &+= 1
        let generation = lifecycleGeneration
        let bindTask = handlersBindingTask
        let previousTask = serverLifecycleTask
        previousTask?.cancel()

        serverLifecycleTask = Task { @MainActor [weak self] in
            await bindTask?.value
            await previousTask?.value
            guard self != nil else { return }
            await action(generation)
        }
    }

    private func shouldReportServerError(_ error: Error, generation: UInt64) -> Bool {
        if lifecycleGeneration != generation {
            return false
        }
        if error is CancellationError {
            return false
        }
        if case LocalHookServerError.cancelled = error {
            return false
        }
        return true
    }

    // MARK: - Local Test Ping

    public func sendLocalTestPing(
        agent: AgentKind = .claudeCode,
        interactionType: AgentInteractionType = .toolPermission
    ) {
        let sample = Self.makeSampleRequest(agent: agent, interactionType: interactionType)
        Task { @MainActor [weak self] in
            _ = await self?.handleIncomingRequest(sample)
        }
    }

    static func makeSampleRequest(
        agent: AgentKind,
        interactionType: AgentInteractionType
    ) -> AgentRequest {
        switch interactionType {
        case .toolPermission:
            return AgentRequest(
                agent: agent,
                sessionId: "demo-session",
                interactionType: .toolPermission,
                title: "Run unit test suite",
                toolName: "Bash",
                commandPreview: "swift test --filter HookServerTests && bash -n Resources/Hooks/*.sh",
                argumentsJSON: "{\"timeout\": 60}",
                blocking: false,
                workingDirectory: "~/Projects/tibatibanotch"
            )
        case .planApproval:
            return AgentRequest(
                agent: agent,
                sessionId: "demo-session",
                interactionType: .planApproval,
                title: "Refactor hook authentication",
                planSummary: "Add optional bearer token verification and rotate loopback token helper.",
                planSteps: [
                    "Read Authorization header or ?token query param",
                    "Skip auth on GET /health and OPTIONS preflight",
                    "Add constant-time token comparison helper",
                    "Update hook scripts to source ~/.tiba-notch/hooks/env.sh"
                ],
                blocking: false,
                workingDirectory: "~/Projects/tibatibanotch"
            )
        case .question:
            return AgentRequest(
                agent: agent,
                sessionId: "demo-session",
                interactionType: .question,
                title: "Confirm deployment target",
                question: "Should the hook server accept connections on IPv6 loopback as well as 127.0.0.1?",
                options: ["127.0.0.1 only", "IPv4 + IPv6 loopback", "Ask later"],
                blocking: false,
                workingDirectory: "~/Projects/tibatibanotch"
            )
        }
    }

    // MARK: - Helpers

    public func validatedPort() -> Int {
        let configured = settingsStore.settings.hookServerPort
        if (1024...65535).contains(configured) {
            return configured
        }
        return 7842
    }

    private func ensureValidSelection() {
        let list = filteredRequests
        if list.isEmpty {
            selectedRequestId = nil
            return
        }
        if let selectedId = selectedRequestId,
           list.contains(where: { $0.id == selectedId }) {
            return
        }
        selectedRequestId = list.first?.id
    }

    private func broadcastRequestAdded(_ request: AgentRequest) {
        let dict: [String: Any] = [
            "id": request.id,
            "agent": request.agent.rawValue,
            "interactionType": request.interactionType.rawValue,
            "title": request.title,
            "toolName": request.toolName ?? "",
            "blocking": request.blocking
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let json = String(data: data, encoding: .utf8) else {
            return
        }
        Task { [weak self] in
            await self?.hookServer.broadcastEvent(type: "request_added", payloadJSON: json)
        }
    }

    private func broadcastRequestResolved(_ decision: AgentDecision) {
        let dict: [String: Any] = [
            "requestId": decision.requestId,
            "agent": decision.agent.rawValue,
            "decision": decision.decision.rawValue,
            "alwaysAllowSession": decision.alwaysAllowSession
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let json = String(data: data, encoding: .utf8) else {
            return
        }
        Task { [weak self] in
            await self?.hookServer.broadcastEvent(type: "request_resolved", payloadJSON: json)
        }
    }
}
