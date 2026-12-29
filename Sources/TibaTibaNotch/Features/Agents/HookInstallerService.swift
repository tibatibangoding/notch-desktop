import AppKit
import Combine
import Foundation

public enum HookInstallerError: Error, LocalizedError, Sendable {
    case invalidPort(Int)
    case httpError(statusCode: Int, body: String)

    public var errorDescription: String? {
        switch self {
        case .invalidPort(let port):
            return "Invalid hook server port: \(port)"
        case .httpError(let statusCode, let body):
            return "Hook server returned HTTP \(statusCode): \(body)"
        }
    }
}

@MainActor
public final class HookInstallerService: ObservableObject {
    @Published public private(set) var lastInstallMessage: String? = nil
    @Published public private(set) var installedHooksDirectory: URL

    public init(hooksDirectory: URL? = nil) {
        if let hooksDirectory = hooksDirectory {
            self.installedHooksDirectory = hooksDirectory
        } else {
            self.installedHooksDirectory = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".tiba-notch", isDirectory: true)
                .appendingPathComponent("hooks", isDirectory: true)
        }
    }

    // MARK: - Config Snippets

    public static func configSnippet(
        for agent: AgentKind,
        port: Int,
        bearerToken: String,
        hooksDir: String = "~/.tiba-notch/hooks"
    ) -> String {
        let trimmedToken = bearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let envPrefix: String
        if trimmedToken.isEmpty {
            envPrefix = "TTN_PORT=\(port)"
        } else {
            envPrefix = "TTN_PORT=\(port) TTN_TOKEN=\"\(trimmedToken)\""
        }

        switch agent {
        case .claudeCode:
            return """
            {
              "hooks": {
                "PreToolUse": [
                  {
                    "matcher": "*",
                    "hooks": [
                      {
                        "type": "command",
                        "command": "\(envPrefix) \(hooksDir)/ttn-hook.sh --agent claude_code --type tool_permission"
                      }
                    ]
                  }
                ],
                "Notification": [
                  {
                    "matcher": "",
                    "hooks": [
                      {
                        "type": "command",
                        "command": "\(envPrefix) \(hooksDir)/ttn-hook.sh --agent claude_code --type question --non-blocking"
                      }
                    ]
                  }
                ]
              }
            }
            """

        case .codex:
            return """
            # Add to ~/.codex/config.toml or invoke from your Codex hook wrapper:
            notify = ["\(hooksDir)/codex-hook.sh", "--type", "tool_permission"]

            # Direct CLI usage:
            \(envPrefix) \(hooksDir)/codex-hook.sh --type tool_permission --tool "shell" --command "npm test"
            """

        case .antigravity:
            return """
            {
              "hooks": {
                "onToolApproval": "\(envPrefix) \(hooksDir)/antigravity-hook.sh --type tool_permission",
                "onPlanReview": "\(envPrefix) \(hooksDir)/antigravity-hook.sh --type plan_approval",
                "onQuestion": "\(envPrefix) \(hooksDir)/antigravity-hook.sh --type question"
              }
            }
            """

        case .opencode:
            return """
            {
              "hooks": {
                "permission": "\(envPrefix) \(hooksDir)/opencode-hook.sh --type tool_permission",
                "plan": "\(envPrefix) \(hooksDir)/opencode-hook.sh --type plan_approval",
                "question": "\(envPrefix) \(hooksDir)/opencode-hook.sh --type question"
              }
            }
            """

        case .hermes:
            return """
            # Add to Hermes agent hook configuration or invoke directly:
            export TTN_PORT=\(port)\(trimmedToken.isEmpty ? "" : "\nexport TTN_TOKEN=\"\(trimmedToken)\"")
            \(hooksDir)/hermes-hook.sh --type tool_permission --tool "exec" --command "<command>"
            """
        }
    }

    public func copyConfig(for agent: AgentKind, port: Int, bearerToken: String) {
        let snippet = Self.configSnippet(
            for: agent,
            port: port,
            bearerToken: bearerToken,
            hooksDir: installedHooksDirectory.path
        )
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(snippet, forType: .string)
        lastInstallMessage = "Copied \(agent.displayName) hook config to clipboard."
    }

    // MARK: - Installation

    @discardableResult
    public func installAllHooks(port: Int, bearerToken: String) throws -> URL {
        let fileManager = FileManager.default
        let targetDir = installedHooksDirectory

        try fileManager.createDirectory(
            at: targetDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o755]
        )

        let files: [(name: String, ext: String, executable: Bool, fallback: String)] = [
            ("ttn-hook", "sh", true, Self.fallbackMainHookScript),
            ("claude-code-hook", "json", false, Self.configSnippet(for: .claudeCode, port: port, bearerToken: bearerToken)),
            ("codex-hook", "sh", true, Self.fallbackAgentWrapper(agent: "codex")),
            ("antigravity-hook", "sh", true, Self.fallbackAgentWrapper(agent: "antigravity")),
            ("opencode-hook", "sh", true, Self.fallbackAgentWrapper(agent: "opencode")),
            ("hermes-hook", "sh", true, Self.fallbackAgentWrapper(agent: "hermes"))
        ]

        for entry in files {
            let filename = "\(entry.name).\(entry.ext)"
            let destination = targetDir.appendingPathComponent(filename, isDirectory: false)

            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }

            if let bundledURL = Bundle.main.url(
                forResource: entry.name,
                withExtension: entry.ext,
                subdirectory: "Hooks"
            ) {
                if entry.name == "claude-code-hook" {
                    let template = try String(contentsOf: bundledURL, encoding: .utf8)
                    let rendered = template
                        .replacingOccurrences(of: "__TTN_PORT__", with: String(port))
                        .replacingOccurrences(of: "__TTN_HOOKS_DIR__", with: targetDir.path)
                    try rendered.write(to: destination, atomically: true, encoding: .utf8)
                } else {
                    try fileManager.copyItem(at: bundledURL, to: destination)
                }
            } else {
                try entry.fallback.write(to: destination, atomically: true, encoding: .utf8)
            }

            if entry.executable {
                try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destination.path)
            } else {
                try fileManager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: destination.path)
            }
        }

        // Write env.sh sourced by ttn-hook.sh (restricted permissions if token present).
        let envURL = targetDir.appendingPathComponent("env.sh", isDirectory: false)
        let escapedToken = shellSingleQuote(bearerToken.trimmingCharacters(in: .whitespacesAndNewlines))
        let envContents = """
        # Generated by TibaTibaNotch HookInstallerService
        export TTN_PORT=\(port)
        export TTN_TOKEN=\(escapedToken)
        """
        try envContents.write(to: envURL, atomically: true, encoding: .utf8)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: envURL.path)

        lastInstallMessage = "Installed \(files.count) hook files to \(targetDir.path)."
        return targetDir
    }

    // MARK: - Test Ping

    public func sendTestPing(
        agent: AgentKind,
        interactionType: AgentInteractionType,
        port: Int,
        bearerToken: String
    ) async throws {
        guard (1...65535).contains(port) else {
            throw HookInstallerError.invalidPort(port)
        }

        guard let url = URL(string: "http://127.0.0.1:\(port)/api/v1/hooks/request") else {
            throw HookInstallerError.invalidPort(port)
        }

        let sample = AgentQueueManager.makeSampleRequest(agent: agent, interactionType: interactionType)
        let dto = AgentHookIncomingDTO(
            id: sample.id,
            agent: sample.agent,
            sessionId: sample.sessionId,
            interactionType: sample.interactionType,
            title: sample.title,
            toolName: sample.toolName,
            commandPreview: sample.commandPreview,
            argumentsJSON: sample.argumentsJSON,
            planSummary: sample.planSummary,
            planSteps: sample.planSteps.isEmpty ? nil : sample.planSteps,
            question: sample.question,
            options: sample.options.isEmpty ? nil : sample.options,
            blocking: false,
            timeoutSeconds: 30,
            workingDirectory: sample.workingDirectory
        )

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 5.0

        let trimmedToken = bearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedToken.isEmpty {
            request.setValue("Bearer \(trimmedToken)", forHTTPHeaderField: "Authorization")
        }

        let encoder = JSONEncoder()
        request.httpBody = try encoder.encode(dto)

        let (data, response) = try await URLSession.shared.data(for: request)
        if let httpResponse = response as? HTTPURLResponse,
           !(200...299).contains(httpResponse.statusCode) {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw HookInstallerError.httpError(statusCode: httpResponse.statusCode, body: body)
        }

        lastInstallMessage = "Test ping sent to \(agent.displayName) on port \(port)."
    }

    // MARK: - Helpers

    private func shellSingleQuote(_ value: String) -> String {
        let escaped = value.replacingOccurrences(of: "'", with: "'\"'\"'")
        return "'\(escaped)'"
    }

    private static func fallbackAgentWrapper(agent: String) -> String {
        """
        #!/usr/bin/env bash
        set -euo pipefail
        SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
        exec "${SCRIPT_DIR}/ttn-hook.sh" --agent \(agent) "$@"
        """
    }

    private static let fallbackMainHookScript = """
    #!/usr/bin/env bash
    set -euo pipefail

    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    if [[ -f "${SCRIPT_DIR}/env.sh" ]]; then
      # shellcheck source=/dev/null
      source "${SCRIPT_DIR}/env.sh"
    fi

    PORT="${TTN_PORT:-7842}"
    TOKEN="${TTN_TOKEN:-}"
    AGENT="claude_code"
    TYPE="tool_permission"
    SESSION=""
    TITLE=""
    TOOL=""
    CMD=""
    BLOCKING="true"
    TIMEOUT="120"
    CWD="$(pwd)"

    while [[ $# -gt 0 ]]; do
      case "$1" in
        --agent) AGENT="${2:-claude_code}"; shift 2 ;;
        --type) TYPE="${2:-tool_permission}"; shift 2 ;;
        --session) SESSION="${2:-}"; shift 2 ;;
        --title) TITLE="${2:-}"; shift 2 ;;
        --tool) TOOL="${2:-}"; shift 2 ;;
        --command) CMD="${2:-}"; shift 2 ;;
        --cwd) CWD="${2:-$PWD}"; shift 2 ;;
        --timeout) TIMEOUT="${2:-120}"; shift 2 ;;
        --non-blocking) BLOCKING="false"; shift ;;
        --blocking) BLOCKING="true"; shift ;;
        *) shift ;;
      esac
    done

    STDIN_DATA=""
    if [[ ! -t 0 ]]; then
      STDIN_DATA="$(cat || true)"
    fi

    PAYLOAD="$(python3 - "$AGENT" "$TYPE" "$SESSION" "$TITLE" "$TOOL" "$CMD" "$BLOCKING" "$TIMEOUT" "$CWD" "$STDIN_DATA" <<'PYEOF'
    import json, sys
    agent, itype, session, title, tool, cmd, blocking, timeout, cwd, raw = sys.argv[1:11]
    data = {}
    if raw.strip():
        try:
            parsed = json.loads(raw)
            if isinstance(parsed, dict):
                data = parsed
        except Exception:
            pass
    payload = {
        "agent": data.get("agent") or agent,
        "interactionType": data.get("interactionType") or itype,
        "blocking": data.get("blocking") if isinstance(data.get("blocking"), bool) else (blocking == "true"),
        "timeoutSeconds": float(data.get("timeoutSeconds") or timeout),
        "workingDirectory": data.get("workingDirectory") or data.get("cwd") or cwd,
    }
    if session or data.get("sessionId") or data.get("session_id"):
        payload["sessionId"] = session or data.get("sessionId") or data.get("session_id")
    if title or data.get("title"):
        payload["title"] = title or data.get("title")
    if tool or data.get("toolName") or data.get("tool_name"):
        payload["toolName"] = tool or data.get("toolName") or data.get("tool_name")
    if cmd or data.get("commandPreview"):
        payload["commandPreview"] = cmd or data.get("commandPreview")
    elif isinstance(data.get("tool_input"), dict) and data["tool_input"].get("command"):
        payload["commandPreview"] = str(data["tool_input"]["command"])
    if data.get("argumentsJSON"):
        payload["argumentsJSON"] = data["argumentsJSON"]
    elif isinstance(data.get("tool_input"), dict):
        payload["argumentsJSON"] = json.dumps(data["tool_input"])
    for key in ("planSummary", "planSteps", "question", "options"):
        if key in data:
            payload[key] = data[key]
    print(json.dumps(payload))
    PYEOF
    )"

    CURL_ARGS=(-sS --fail --max-time "$((TIMEOUT + 5))" -H "Content-Type: application/json")
    if [[ -n "$TOKEN" ]]; then
      CURL_ARGS+=(-H "Authorization: Bearer ${TOKEN}")
    fi

    if RESPONSE="$(curl "${CURL_ARGS[@]}" -X POST --data "$PAYLOAD" "http://127.0.0.1:${PORT}/api/v1/hooks/request" 2>/dev/null)" && [[ -n "$RESPONSE" ]]; then
      printf '%s\n' "$RESPONSE"
    else
      printf '%s\n' '{"decision":"passthrough"}'
    fi
    """
}
