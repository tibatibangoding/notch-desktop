import Foundation

public enum AgentKind: String, CaseIterable, Codable, Sendable, Identifiable, Hashable {
    case claudeCode = "claude_code"
    case codex = "codex"
    case antigravity = "antigravity"
    case opencode = "opencode"
    case hermes = "hermes"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claudeCode:
            return "Claude Code"
        case .codex:
            return "Codex"
        case .antigravity:
            return "Antigravity"
        case .opencode:
            return "OpenCode"
        case .hermes:
            return "Hermes"
        }
    }

    public var accentHex: String {
        switch self {
        case .claudeCode:
            return "#D97757"
        case .codex:
            return "#10A37F"
        case .antigravity:
            return "#4C8BF5"
        case .opencode:
            return "#A855F7"
        case .hermes:
            return "#F59E0B"
        }
    }

    public var iconName: String {
        switch self {
        case .claudeCode:
            return "sparkles"
        case .codex:
            return "chevron.left.forwardslash.chevron.right"
        case .antigravity:
            return "paperplane.fill"
        case .opencode:
            return "cube.transparent"
        case .hermes:
            return "bolt.horizontal.fill"
        }
    }

    public var assetIconName: String {
        switch self {
        case .claudeCode:
            return "ClaudeLogo"
        case .codex:
            return "CodexLogo"
        case .antigravity:
            return "AntigravityLogo"
        case .opencode:
            return "OpenCodeLogo"
        case .hermes:
            return "HermesLogo"
        }
    }
}

public enum AgentInteractionType: String, CaseIterable, Codable, Sendable {
    case toolPermission = "tool_permission"
    case planApproval = "plan_approval"
    case question = "question"

    public var displayName: String {
        switch self {
        case .toolPermission:
            return "Tool Permission"
        case .planApproval:
            return "Plan Approval"
        case .question:
            return "Question"
        }
    }
}

public enum AgentDecisionKind: String, Codable, Sendable {
    case approve = "approve"
    case deny = "deny"
    case alwaysAllow = "always_allow"
    case requestChanges = "request_changes"
    case reject = "reject"
    case answer = "answer"
    case passthrough = "passthrough"
    case timeout = "timeout"
}

public struct AgentHookIncomingDTO: Codable, Sendable {
    public let id: String?
    public let agent: AgentKind
    public let sessionId: String?
    public let interactionType: AgentInteractionType
    public let title: String?
    public let toolName: String?
    public let commandPreview: String?
    public let argumentsJSON: String?
    public let planSummary: String?
    public let planSteps: [String]?
    public let question: String?
    public let options: [String]?
    public let blocking: Bool?
    public let timeoutSeconds: Double?
    public let workingDirectory: String?

    public init(
        id: String? = nil,
        agent: AgentKind,
        sessionId: String? = nil,
        interactionType: AgentInteractionType,
        title: String? = nil,
        toolName: String? = nil,
        commandPreview: String? = nil,
        argumentsJSON: String? = nil,
        planSummary: String? = nil,
        planSteps: [String]? = nil,
        question: String? = nil,
        options: [String]? = nil,
        blocking: Bool? = nil,
        timeoutSeconds: Double? = nil,
        workingDirectory: String? = nil
    ) {
        self.id = id
        self.agent = agent
        self.sessionId = sessionId
        self.interactionType = interactionType
        self.title = title
        self.toolName = toolName
        self.commandPreview = commandPreview
        self.argumentsJSON = argumentsJSON
        self.planSummary = planSummary
        self.planSteps = planSteps
        self.question = question
        self.options = options
        self.blocking = blocking
        self.timeoutSeconds = timeoutSeconds
        self.workingDirectory = workingDirectory
    }
}

public struct AgentDecisionResponseDTO: Codable, Sendable {
    public let requestId: String
    public let agent: AgentKind
    public let decision: AgentDecisionKind
    public let note: String?
    public let selectedOption: String?
    public let answerText: String?
    public let alwaysAllowSession: Bool?
    public let timestamp: Date

    public init(
        requestId: String,
        agent: AgentKind,
        decision: AgentDecisionKind,
        note: String? = nil,
        selectedOption: String? = nil,
        answerText: String? = nil,
        alwaysAllowSession: Bool? = nil,
        timestamp: Date = Date()
    ) {
        self.requestId = requestId
        self.agent = agent
        self.decision = decision
        self.note = note
        self.selectedOption = selectedOption
        self.answerText = answerText
        self.alwaysAllowSession = alwaysAllowSession
        self.timestamp = timestamp
    }
}

public struct AgentRequest: Identifiable, Sendable, Equatable, Encodable {
    public let id: String
    public let agent: AgentKind
    public let sessionId: String?
    public let interactionType: AgentInteractionType
    public let title: String
    public let toolName: String?
    public let commandPreview: String?
    public let argumentsJSON: String?
    public let planSummary: String?
    public let planSteps: [String]
    public let question: String?
    public let options: [String]
    public let blocking: Bool
    public let timeoutSeconds: Double
    public let workingDirectory: String?
    public let createdAt: Date

    public init(
        id: String = UUID().uuidString,
        agent: AgentKind,
        sessionId: String? = nil,
        interactionType: AgentInteractionType,
        title: String,
        toolName: String? = nil,
        commandPreview: String? = nil,
        argumentsJSON: String? = nil,
        planSummary: String? = nil,
        planSteps: [String] = [],
        question: String? = nil,
        options: [String] = [],
        blocking: Bool = true,
        timeoutSeconds: Double = 120,
        workingDirectory: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.agent = agent
        self.sessionId = sessionId
        self.interactionType = interactionType
        self.title = title
        self.toolName = toolName
        self.commandPreview = commandPreview
        self.argumentsJSON = argumentsJSON
        self.planSummary = planSummary
        self.planSteps = planSteps
        self.question = question
        self.options = options
        self.blocking = blocking
        self.timeoutSeconds = timeoutSeconds
        self.workingDirectory = workingDirectory
        self.createdAt = createdAt
    }

    public init(from dto: AgentHookIncomingDTO, createdAt: Date = Date()) {
        let trimmedId = dto.id?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.id = trimmedId.isEmpty ? UUID().uuidString : trimmedId
        self.agent = dto.agent
        self.sessionId = dto.sessionId
        self.interactionType = dto.interactionType
        self.title = dto.title ?? "\(dto.agent.displayName) — \(dto.interactionType.displayName)"
        self.toolName = dto.toolName
        self.commandPreview = dto.commandPreview
        self.argumentsJSON = dto.argumentsJSON
        self.planSummary = dto.planSummary
        self.planSteps = dto.planSteps ?? []
        self.question = dto.question
        self.options = dto.options ?? []
        self.blocking = dto.blocking ?? true
        let rawTimeout = dto.timeoutSeconds ?? 120.0
        self.timeoutSeconds = rawTimeout.isNaN ? 120.0 : min(86_400.0, max(1.0, rawTimeout))
        self.workingDirectory = dto.workingDirectory
        self.createdAt = createdAt
    }
}

public struct AgentDecision: Sendable, Equatable {
    public let requestId: String
    public let agent: AgentKind
    public let decision: AgentDecisionKind
    public let note: String?
    public let selectedOption: String?
    public let answerText: String?
    public let alwaysAllowSession: Bool
    public let timestamp: Date

    public init(
        requestId: String,
        agent: AgentKind,
        decision: AgentDecisionKind,
        note: String? = nil,
        selectedOption: String? = nil,
        answerText: String? = nil,
        alwaysAllowSession: Bool = false,
        timestamp: Date = Date()
    ) {
        self.requestId = requestId
        self.agent = agent
        self.decision = decision
        self.note = note
        self.selectedOption = selectedOption
        self.answerText = answerText
        self.alwaysAllowSession = alwaysAllowSession
        self.timestamp = timestamp
    }

    public func toResponseDTO() -> AgentDecisionResponseDTO {
        AgentDecisionResponseDTO(
            requestId: requestId,
            agent: agent,
            decision: decision,
            note: note,
            selectedOption: selectedOption,
            answerText: answerText,
            alwaysAllowSession: alwaysAllowSession,
            timestamp: timestamp
        )
    }
}
