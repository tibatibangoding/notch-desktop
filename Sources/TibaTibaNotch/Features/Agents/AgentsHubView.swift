import SwiftUI

public struct AgentsHubView: View {
    @ObservedObject private var queueManager: AgentQueueManager
    @ObservedObject private var appState: AppState
    @ObservedObject private var settingsStore: SettingsStore

    @State private var isEditingChangeNote: Bool = false
    @State private var changeNoteText: String = ""
    @State private var questionAnswerText: String = ""
    @FocusState private var focusedField: InputField?

    private enum InputField: Hashable {
        case changeNote
        case questionAnswer
    }

    public init(
        queueManager: AgentQueueManager,
        appState: AppState,
        settingsStore: SettingsStore
    ) {
        self.queueManager = queueManager
        self.appState = appState
        self.settingsStore = settingsStore
    }

    public var body: some View {
        let pending = queueManager.pendingRequests
        let filtered = queueManager.selectedAgentFilter.map { filter in
            pending.filter { $0.agent == filter }
        } ?? pending
        let agentCounts = computeAgentCounts(from: pending)
        let activeRequest = resolveActiveRequest(in: filtered)
        let activeIndex = activeRequest.flatMap { active in
            filtered.firstIndex(where: { $0.id == active.id })
        }

        VStack(spacing: 8) {
            if !pending.isEmpty {
                filterQueueBar(
                    totalCount: pending.count,
                    agentCounts: agentCounts,
                    filteredCount: filtered.count,
                    activeIndex: activeIndex
                )
            }

            if let request = activeRequest {
                requestCard(for: request)
            } else {
                emptyStateView
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: focusedField) { newValue in
            appState.isTextInputActive = (newValue != nil)
        }
        .onChange(of: queueManager.selectedRequestId) { _ in
            resetInlineInputs()
        }
        .onDisappear {
            let hadActiveInput = isEditingChangeNote || focusedField != nil
            resetInlineInputs(clearTextInputActive: hadActiveInput)
        }
    }

    private func computeAgentCounts(from requests: [AgentRequest]) -> [AgentKind: Int] {
        var counts: [AgentKind: Int] = [:]
        for request in requests {
            counts[request.agent, default: 0] += 1
        }
        return counts
    }

    private func resolveActiveRequest(in filtered: [AgentRequest]) -> AgentRequest? {
        guard !filtered.isEmpty else { return nil }
        if let selectedId = queueManager.selectedRequestId,
           let matched = filtered.first(where: { $0.id == selectedId }) {
            return matched
        }
        return filtered.first
    }

    // MARK: - Top Filter & Queue Bar

    private func filterQueueBar(
        totalCount: Int,
        agentCounts: [AgentKind: Int],
        filteredCount: Int,
        activeIndex: Int?
    ) -> some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    filterChip(
                        title: "All",
                        count: totalCount,
                        accentHex: nil,
                        isSelected: queueManager.selectedAgentFilter == nil
                    ) {
                        withAnimation(NotchTheme.springAnimation) {
                            queueManager.selectedAgentFilter = nil
                        }
                    }

                    ForEach(AgentKind.allCases) { agent in
                        let count = agentCounts[agent] ?? 0
                        if count > 0 {
                            filterChip(
                                title: shortName(for: agent),
                                count: count,
                                accentHex: agent.accentHex,
                                isSelected: queueManager.selectedAgentFilter == agent
                            ) {
                                withAnimation(NotchTheme.springAnimation) {
                                    queueManager.selectedAgentFilter = agent
                                }
                            }
                        }
                    }
                }
            }

            if filteredCount > 1, let index = activeIndex {
                HStack(spacing: 4) {
                    navButton(systemName: "chevron.left") {
                        withAnimation(NotchTheme.springAnimation) {
                            queueManager.selectPrevious()
                        }
                    }

                    Text("\(index + 1)/\(filteredCount)")
                        .font(NotchTheme.monoFont)
                        .foregroundColor(NotchTheme.secondaryText)
                        .frame(minWidth: 28)

                    navButton(systemName: "chevron.right") {
                        withAnimation(NotchTheme.springAnimation) {
                            queueManager.selectNext()
                        }
                    }
                }
            }
        }
        .frame(height: 24)
    }

    private func filterChip(
        title: String,
        count: Int,
        accentHex: String?,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let hex = accentHex {
                    Circle()
                        .fill(Color(hex: hex))
                        .frame(width: 6, height: 6)
                }

                Text(title)
                    .font(NotchTheme.microFont)
                    .foregroundColor(isSelected ? NotchTheme.primaryText : NotchTheme.secondaryText)

                Text("\(count)")
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundColor(isSelected ? NotchTheme.primaryText : NotchTheme.tertiaryText)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(
                        Capsule()
                            .fill(Color.white.opacity(isSelected ? 0.18 : 0.08))
                    )
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                Capsule()
                    .fill(isSelected ? Color.white.opacity(0.14) : Color.white.opacity(0.05))
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        isSelected ? Color.white.opacity(0.22) : NotchTheme.hairlineStroke,
                        lineWidth: 0.75
                    )
            )
        }
        .buttonStyle(.plain)
    }

    private func navButton(systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(NotchTheme.secondaryText)
                .frame(width: 18, height: 18)
                .background(Circle().fill(Color.white.opacity(0.07)))
                .overlay(Circle().strokeBorder(NotchTheme.hairlineStroke, lineWidth: 0.75))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Request Cards

    @ViewBuilder
    private func requestCard(for request: AgentRequest) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            requestHeader(for: request)

            switch request.interactionType {
            case .toolPermission:
                toolPermissionBody(for: request)
            case .planApproval:
                planApprovalBody(for: request)
            case .question:
                questionBody(for: request)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: NotchTheme.cardCornerRadius, style: .continuous)
                .fill(NotchTheme.cardSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: NotchTheme.cardCornerRadius, style: .continuous)
                .strokeBorder(
                    Color(hex: request.agent.accentHex).opacity(0.28),
                    lineWidth: 0.85
                )
        )
    }

    private func requestHeader(for request: AgentRequest) -> some View {
        HStack(spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: request.agent.iconName)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(Color(hex: request.agent.accentHex))
                Text(request.agent.displayName)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(NotchTheme.primaryText)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Capsule()
                    .fill(Color(hex: request.agent.accentHex).opacity(0.16))
            )

            Text(request.interactionType.displayName)
                .font(NotchTheme.microFont)
                .foregroundColor(NotchTheme.secondaryText)

            if let tool = request.toolName, !tool.isEmpty, request.interactionType == .toolPermission {
                Text(tool)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundColor(NotchTheme.accentBlue)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(NotchTheme.accentBlue.opacity(0.15))
                    )
            }

            Spacer(minLength: 4)

            if let dir = request.workingDirectory, !dir.isEmpty {
                let leaf = URL(fileURLWithPath: dir).lastPathComponent
                Text(leaf.isEmpty ? dir : leaf)
                    .font(.system(size: 9, weight: .regular, design: .monospaced))
                    .foregroundColor(NotchTheme.tertiaryText)
                    .lineLimit(1)
            }
        }
    }

    // MARK: - Tool Permission

    private func toolPermissionBody(for request: AgentRequest) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            let codeContent = buildCodePreview(for: request)
            ScrollView(.vertical, showsIndicators: true) {
                Text(codeContent)
                    .font(NotchTheme.monoFont)
                    .foregroundColor(NotchTheme.primaryText.opacity(0.92))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(7)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.black.opacity(0.55))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(NotchTheme.hairlineStroke, lineWidth: 0.65)
            )

            HStack(spacing: 6) {
                actionButton(
                    title: "Approve",
                    icon: "checkmark",
                    tint: NotchTheme.successGreen,
                    style: .primary
                ) {
                    queueManager.approve(request)
                }

                actionButton(
                    title: "Deny",
                    icon: "xmark",
                    tint: NotchTheme.dangerRed,
                    style: .subtle
                ) {
                    queueManager.deny(request)
                }

                let hasToolName = !(request.toolName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                let hasSessionId = !(request.sessionId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                if hasToolName && hasSessionId {
                    actionButton(
                        title: "Always Allow (Session)",
                        icon: "checkmark.shield",
                        tint: NotchTheme.secondaryText,
                        style: .secondary
                    ) {
                        queueManager.alwaysAllow(request)
                    }
                }

                Spacer(minLength: 0)
            }
        }
    }

    private func buildCodePreview(for request: AgentRequest) -> String {
        if let command = request.commandPreview, !command.isEmpty {
            if let args = request.argumentsJSON, !args.isEmpty {
                return "\(command)\n\n\(args)"
            }
            return command
        }
        if let args = request.argumentsJSON, !args.isEmpty {
            return args
        }
        return request.title
    }

    // MARK: - Plan Approval

    private func planApprovalBody(for request: AgentRequest) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 5) {
                    if let summary = request.planSummary, !summary.isEmpty {
                        Text(summary)
                            .font(NotchTheme.bodyFont)
                            .foregroundColor(NotchTheme.primaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(request.title)
                            .font(NotchTheme.bodyFont)
                            .foregroundColor(NotchTheme.primaryText)
                    }

                    if !request.planSteps.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(Array(request.planSteps.enumerated()), id: \.offset) { idx, step in
                                HStack(alignment: .top, spacing: 5) {
                                    Text("\(idx + 1).")
                                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                        .foregroundColor(NotchTheme.tertiaryText)
                                        .frame(width: 16, alignment: .trailing)
                                    Text(step)
                                        .font(NotchTheme.captionFont)
                                        .foregroundColor(NotchTheme.secondaryText)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if isEditingChangeNote {
                HStack(spacing: 6) {
                    TextField("Describe requested changes...", text: $changeNoteText)
                        .textFieldStyle(.plain)
                        .font(NotchTheme.captionFont)
                        .foregroundColor(NotchTheme.primaryText)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.black.opacity(0.55))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(NotchTheme.warningAmber.opacity(0.45), lineWidth: 0.75)
                        )
                        .focused($focusedField, equals: .changeNote)
                        .onSubmit {
                            submitChangeNote(for: request)
                        }

                    actionButton(
                        title: "Send",
                        icon: "paperplane.fill",
                        tint: NotchTheme.warningAmber,
                        style: .primary
                    ) {
                        submitChangeNote(for: request)
                    }

                    actionButton(
                        title: "Cancel",
                        icon: nil,
                        tint: NotchTheme.secondaryText,
                        style: .secondary
                    ) {
                        isEditingChangeNote = false
                        changeNoteText = ""
                        focusedField = nil
                        appState.isTextInputActive = false
                    }
                }
            } else {
                HStack(spacing: 6) {
                    actionButton(
                        title: "Approve Plan",
                        icon: "checkmark.circle",
                        tint: NotchTheme.successGreen,
                        style: .primary
                    ) {
                        queueManager.approvePlan(request)
                    }

                    actionButton(
                        title: "Request Changes",
                        icon: "pencil",
                        tint: NotchTheme.warningAmber,
                        style: .subtle
                    ) {
                        isEditingChangeNote = true
                        appState.isTextInputActive = true
                        Task { @MainActor in
                            focusedField = .changeNote
                        }
                    }

                    actionButton(
                        title: "Reject",
                        icon: "xmark",
                        tint: NotchTheme.dangerRed,
                        style: .subtle
                    ) {
                        queueManager.rejectPlan(request)
                    }

                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func submitChangeNote(for request: AgentRequest) {
        let note = changeNoteText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !note.isEmpty else { return }
        resetInlineInputs()
        queueManager.requestChanges(request, note: note)
    }

    // MARK: - Question

    private func questionBody(for request: AgentRequest) -> some View {
        let trimmedAnswer = questionAnswerText.trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(alignment: .leading, spacing: 7) {
            ScrollView(.vertical, showsIndicators: true) {
                Text(request.question ?? request.title)
                    .font(NotchTheme.bodyFont)
                    .foregroundColor(NotchTheme.primaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if !request.options.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(Array(request.options.enumerated()), id: \.offset) { _, option in
                            Button {
                                resetInlineInputs()
                                queueManager.answerQuestion(request, option: option, text: nil)
                            } label: {
                                Text(option)
                                    .font(NotchTheme.microFont)
                                    .foregroundColor(NotchTheme.primaryText)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(
                                        Capsule()
                                            .fill(Color(hex: request.agent.accentHex).opacity(0.20))
                                    )
                                    .overlay(
                                        Capsule()
                                            .strokeBorder(
                                                Color(hex: request.agent.accentHex).opacity(0.45),
                                                lineWidth: 0.75
                                            )
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            HStack(spacing: 6) {
                TextField("Type a reply...", text: $questionAnswerText)
                    .textFieldStyle(.plain)
                    .font(NotchTheme.captionFont)
                    .foregroundColor(NotchTheme.primaryText)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.black.opacity(0.55))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(NotchTheme.hairlineStroke, lineWidth: 0.75)
                    )
                    .focused($focusedField, equals: .questionAnswer)
                    .onSubmit {
                        submitQuestionAnswer(for: request)
                    }

                actionButton(
                    title: "Send",
                    icon: "arrow.up.circle.fill",
                    tint: NotchTheme.accentBlue,
                    style: .primary
                ) {
                    submitQuestionAnswer(for: request)
                }
                .disabled(trimmedAnswer.isEmpty)
                .opacity(trimmedAnswer.isEmpty ? 0.5 : 1.0)

                if !request.blocking && request.options.isEmpty {
                    actionButton(
                        title: "Dismiss",
                        icon: "xmark",
                        tint: NotchTheme.secondaryText,
                        style: .secondary
                    ) {
                        resetInlineInputs()
                        _ = queueManager.resolve(
                            AgentDecision(
                                requestId: request.id,
                                agent: request.agent,
                                decision: .passthrough,
                                note: "Dismissed"
                            )
                        )
                    }
                }
            }
        }
    }

    private func submitQuestionAnswer(for request: AgentRequest) {
        let answer = questionAnswerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty else { return }
        resetInlineInputs()
        queueManager.answerQuestion(request, option: nil, text: answer)
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        let displayPort = queueManager.serverBoundPort > 0
            ? Int(queueManager.serverBoundPort)
            : settingsStore.settings.hookServerPort

        return VStack(spacing: 10) {
            HStack(spacing: 7) {
                Circle()
                    .fill(queueManager.serverIsRunning ? NotchTheme.successGreen : NotchTheme.dangerRed)
                    .frame(width: 8, height: 8)

                Text(queueManager.serverIsRunning ? "Listening on" : "Server stopped ·")
                    .font(NotchTheme.bodyFont)
                    .foregroundColor(NotchTheme.secondaryText)

                Text("127.0.0.1:\(String(displayPort))")
                    .font(NotchTheme.monoBoldFont)
                    .foregroundColor(NotchTheme.primaryText)
            }

            HStack(spacing: 10) {
                Text("\(queueManager.enabledAgentCount)/\(AgentKind.allCases.count) agents enabled")
                    .font(NotchTheme.captionFont)
                    .foregroundColor(NotchTheme.tertiaryText)

                actionButton(
                    title: "Test Ping",
                    icon: "bolt.fill",
                    tint: NotchTheme.accentBlue,
                    style: .secondary
                ) {
                    queueManager.sendLocalTestPing()
                }
            }

            if let errorMessage = queueManager.lastServerError, !errorMessage.isEmpty {
                Text(errorMessage)
                    .font(NotchTheme.microFont)
                    .foregroundColor(NotchTheme.dangerRed)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: NotchTheme.cardCornerRadius, style: .continuous)
                .fill(NotchTheme.cardSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: NotchTheme.cardCornerRadius, style: .continuous)
                .strokeBorder(NotchTheme.hairlineStroke, lineWidth: 0.75)
        )
    }

    // MARK: - Buttons & Utilities

    private enum ActionButtonStyle {
        case primary
        case subtle
        case secondary
    }

    private func actionButton(
        title: String,
        icon: String?,
        tint: Color,
        style: ActionButtonStyle,
        action: @escaping () -> Void
    ) -> some View {
        let backgroundColor: Color
        let borderColor: Color
        let foregroundColor: Color

        switch style {
        case .primary:
            backgroundColor = tint.opacity(0.24)
            borderColor = tint.opacity(0.55)
            foregroundColor = Color.white
        case .subtle:
            backgroundColor = tint.opacity(0.13)
            borderColor = tint.opacity(0.32)
            foregroundColor = tint
        case .secondary:
            backgroundColor = Color.white.opacity(0.07)
            borderColor = NotchTheme.hairlineStroke
            foregroundColor = NotchTheme.secondaryText
        }

        return Button(action: action) {
            HStack(spacing: 4) {
                if let icon = icon {
                    Image(systemName: icon)
                        .font(.system(size: 9, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundColor(foregroundColor)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(backgroundColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
    }

    private func shortName(for agent: AgentKind) -> String {
        switch agent {
        case .claudeCode:
            return "Claude"
        case .codex:
            return "Codex"
        case .antigravity:
            return "AG"
        case .opencode:
            return "OpenCode"
        case .hermes:
            return "Hermes"
        }
    }

    private func resetInlineInputs(clearTextInputActive: Bool = true) {
        isEditingChangeNote = false
        changeNoteText = ""
        questionAnswerText = ""
        focusedField = nil
        if clearTextInputActive {
            appState.isTextInputActive = false
        }
    }
}
