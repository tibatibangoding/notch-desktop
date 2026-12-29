import AppKit
import Combine
import Darwin
import Foundation

public enum HookInstallerError: Error, LocalizedError, Sendable {
    case invalidPort(Int)
    case httpError(statusCode: Int, body: String)
    case fileWriteFailed(path: String, errno: Int32)

    public var errorDescription: String? {
        switch self {
        case .invalidPort(let port):
            return "Invalid hook server port: \(port)"
        case .httpError(let statusCode, let body):
            return "Hook server returned HTTP \(statusCode): \(body)"
        case .fileWriteFailed(let path, let code):
            return "Failed to write \(path): \(String(cString: strerror(code)))"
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

    public nonisolated static func configSnippet(
        for agent: AgentKind,
        port: Int,
        bearerToken: String,
        hooksDir: String = "~/.tiba-notch/hooks"
    ) -> String {
        let trimmedToken = bearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let quotedHooksDir = shellQuotePath(hooksDir)
        let envPrefix: String
        if trimmedToken.isEmpty {
            envPrefix = "TTN_PORT=\(port)"
        } else {
            envPrefix = "TTN_PORT=\(port) TTN_TOKEN=\(shellSingleQuote(trimmedToken))"
        }

        switch agent {
        case .claudeCode:
            let object: [String: Any] = [
                "hooks": [
                    "PreToolUse": [
                        [
                            "matcher": "*",
                            "hooks": [
                                [
                                    "type": "command",
                                    "command": "\(envPrefix) \(quotedHooksDir)/ttn-hook.sh --agent claude_code --type tool_permission"
                                ]
                            ]
                        ]
                    ],
                    "Notification": [
                        [
                            "matcher": "",
                            "hooks": [
                                [
                                    "type": "command",
                                    "command": "\(envPrefix) \(quotedHooksDir)/ttn-hook.sh --agent claude_code --type question --non-blocking"
                                ]
                            ]
                        ]
                    ]
                ]
            ]
            return encodeJSON(object)

        case .codex:
            return """
            # Add to ~/.codex/config.toml or invoke from your Codex hook wrapper:
            notify = ["\(hooksDir)/codex-hook.sh", "--type", "tool_permission"]

            # Direct CLI usage:
            \(envPrefix) \(quotedHooksDir)/codex-hook.sh --type tool_permission --tool "shell" --command "npm test"
            """

        case .antigravity:
            let object: [String: Any] = [
                "hooks": [
                    "onToolApproval": "\(envPrefix) \(quotedHooksDir)/antigravity-hook.sh --type tool_permission",
                    "onPlanReview": "\(envPrefix) \(quotedHooksDir)/antigravity-hook.sh --type plan_approval",
                    "onQuestion": "\(envPrefix) \(quotedHooksDir)/antigravity-hook.sh --type question"
                ]
            ]
            return encodeJSON(object)

        case .opencode:
            let object: [String: Any] = [
                "hooks": [
                    "permission": "\(envPrefix) \(quotedHooksDir)/opencode-hook.sh --type tool_permission",
                    "plan": "\(envPrefix) \(quotedHooksDir)/opencode-hook.sh --type plan_approval",
                    "question": "\(envPrefix) \(quotedHooksDir)/opencode-hook.sh --type question"
                ]
            ]
            return encodeJSON(object)

        case .hermes:
            let tokenLine = trimmedToken.isEmpty ? "" : "\nexport TTN_TOKEN=\(shellSingleQuote(trimmedToken))"
            return """
            # Add to Hermes agent hook configuration or invoke directly:
            export TTN_PORT=\(port)\(tokenLine)
            \(quotedHooksDir)/hermes-hook.sh --type tool_permission --tool "exec" --command "<command>"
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
        let result = try Self.performInstallAllHooks(
            port: port,
            bearerToken: bearerToken,
            targetDir: installedHooksDirectory,
            resourceBundle: Bundle.main
        )
        lastInstallMessage = "Installed \(result.count) hook files to \(result.directory.path)."
        return result.directory
    }

    @discardableResult
    public func installAllHooksAsync(port: Int, bearerToken: String) async throws -> URL {
        let targetDir = installedHooksDirectory
        let result = try await Self.installAllHooksDetached(
            port: port,
            bearerToken: bearerToken,
            targetDir: targetDir
        )
        lastInstallMessage = "Installed \(result.count) hook files to \(result.directory.path)."
        return result.directory
    }

    private nonisolated static func installAllHooksDetached(
        port: Int,
        bearerToken: String,
        targetDir: URL
    ) async throws -> (directory: URL, count: Int) {
        try await Task.detached(priority: .userInitiated) {
            try performInstallAllHooks(
                port: port,
                bearerToken: bearerToken,
                targetDir: targetDir,
                resourceBundle: Bundle.main
            )
        }.value
    }

    private nonisolated static func performInstallAllHooks(
        port: Int,
        bearerToken: String,
        targetDir: URL,
        resourceBundle: Bundle
    ) throws -> (directory: URL, count: Int) {
        let fileManager = FileManager.default

        try fileManager.createDirectory(
            at: targetDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: targetDir.path)

        let files: [(name: String, ext: String, permissions: mode_t, fallback: String)] = [
            ("ttn-hook", "sh", 0o755, fallbackMainHookScript),
            ("claude-code-hook", "json", 0o644, configSnippet(for: .claudeCode, port: port, bearerToken: bearerToken)),
            ("codex-hook", "sh", 0o755, fallbackAgentWrapper(agent: "codex")),
            ("antigravity-hook", "sh", 0o755, fallbackAgentWrapper(agent: "antigravity")),
            ("opencode-hook", "sh", 0o755, fallbackAgentWrapper(agent: "opencode")),
            ("hermes-hook", "sh", 0o755, fallbackAgentWrapper(agent: "hermes"))
        ]

        for entry in files {
            let filename = "\(entry.name).\(entry.ext)"
            let destination = targetDir.appendingPathComponent(filename, isDirectory: false)
            let contentData: Data

            if let bundledURL = resourceBundle.url(
                forResource: entry.name,
                withExtension: entry.ext,
                subdirectory: "Hooks"
            ) {
                if entry.name == "claude-code-hook" {
                    let template = try String(contentsOf: bundledURL, encoding: .utf8)
                    let rendered = template
                        .replacingOccurrences(of: "__TTN_PORT__", with: String(port))
                        .replacingOccurrences(of: "__TTN_HOOKS_DIR__", with: targetDir.path)
                    contentData = Data(rendered.utf8)
                } else {
                    contentData = try Data(contentsOf: bundledURL)
                }
            } else {
                contentData = Data(entry.fallback.utf8)
            }

            try writeFileAtomically(contentData, to: destination, permissions: entry.permissions)
        }

        // Write env.sh sourced by ttn-hook.sh with 0600 permissions at creation time and atomic swap.
        let envURL = targetDir.appendingPathComponent("env.sh", isDirectory: false)
        let trimmedToken = bearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let escapedToken = shellSingleQuote(trimmedToken)
        let envContents = """
        # Generated by TibaTibaNotch HookInstallerService
        _ttn_default_token=\(escapedToken)
        export TTN_PORT="${TTN_PORT:-\(port)}"
        export TTN_TOKEN="${TTN_TOKEN:-$_ttn_default_token}"
        unset _ttn_default_token
        """
        try writeFileAtomically(Data(envContents.utf8), to: envURL, permissions: 0o600)

        return (targetDir, files.count)
    }

    /// Creates a temporary file in the destination directory with exact POSIX permissions at creation time,
    /// writes all bytes, and atomically replaces the destination file.
    private nonisolated static func writeFileAtomically(
        _ data: Data,
        to destination: URL,
        permissions: mode_t
    ) throws {
        let fileManager = FileManager.default
        let directory = destination.deletingLastPathComponent()
        let tempURL = directory.appendingPathComponent(
            ".\(destination.lastPathComponent).tmp.\(UUID().uuidString)",
            isDirectory: false
        )

        var movedOrReplaced = false
        defer {
            if !movedOrReplaced {
                try? fileManager.removeItem(at: tempURL)
            }
        }

        let fd = open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL, permissions)
        guard fd >= 0 else {
            throw HookInstallerError.fileWriteFailed(path: tempURL.path, errno: errno)
        }

        var writeError: Int32 = 0
        if fchmod(fd, permissions) != 0 {
            writeError = errno
        }

        if writeError == 0 {
            data.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else { return }
                var remaining = rawBuffer.count
                var offset = 0
                while remaining > 0 {
                    let written = write(fd, base.advanced(by: offset), remaining)
                    if written < 0 {
                        if errno == EINTR { continue }
                        writeError = errno
                        break
                    }
                    offset += written
                    remaining -= written
                }
            }
        }

        if fsync(fd) != 0 && writeError == 0 {
            writeError = errno
        }
        if close(fd) != 0 && writeError == 0 {
            writeError = errno
        }

        if writeError != 0 {
            throw HookInstallerError.fileWriteFailed(path: tempURL.path, errno: writeError)
        }

        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: tempURL)
            movedOrReplaced = true
        } else {
            try fileManager.moveItem(at: tempURL, to: destination)
            movedOrReplaced = true
        }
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

        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpShouldSetCookies = false
        config.connectionProxyDictionary = [:]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let (data, response) = try await session.data(for: request)
        if let httpResponse = response as? HTTPURLResponse,
           !(200...299).contains(httpResponse.statusCode) {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw HookInstallerError.httpError(statusCode: httpResponse.statusCode, body: body)
        }

        lastInstallMessage = "Test ping sent to \(agent.displayName) on port \(port)."
    }

    // MARK: - Helpers

    private nonisolated static func encodeJSON(_ object: Any) -> String {
        guard let data = try? JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ),
        let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    private nonisolated static func shellSingleQuote(_ value: String) -> String {
        let escaped = value.replacingOccurrences(of: "'", with: "'\\''")
        return "'\(escaped)'"
    }

    private nonisolated static func shellQuotePath(_ path: String) -> String {
        if path == "~" {
            return "\"$HOME\""
        }
        if path.hasPrefix("~/") {
            let suffix = String(path.dropFirst(2))
            return "\"$HOME\"/\(shellSingleQuote(suffix))"
        }
        return shellSingleQuote(path)
    }

    private nonisolated static func fallbackAgentWrapper(agent: String) -> String {
        """
        #!/usr/bin/env bash
        set -euo pipefail
        SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
        exec "${SCRIPT_DIR}/ttn-hook.sh" --agent \(agent) "$@"
        """
    }

    private nonisolated static let fallbackMainHookScript = """
    #!/usr/bin/env bash
    # Tiba Tiba Notch (ttn) blocking local hook CLI.
    # Reads CLI arguments and/or JSON on stdin, POSTs to 127.0.0.1:${TTN_PORT:-7842}/api/v1/hooks/request,
    # prints the JSON decision to stdout, and gracefully returns {"decision":"passthrough"} if unreachable.
    set -euo pipefail

    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    if [[ -f "${SCRIPT_DIR}/env.sh" ]]; then
      # shellcheck source=/dev/null
      source "${SCRIPT_DIR}/env.sh"
    fi

    PORT="${TTN_PORT:-7842}"
    TOKEN="${TTN_TOKEN:-}"

    AGENT="claude_code"
    INTERACTION_TYPE="tool_permission"
    SESSION=""
    TITLE=""
    TOOL=""
    CMD=""
    ARGS_JSON=""
    PLAN_SUMMARY=""
    QUESTION=""
    BLOCKING="true"
    TIMEOUT="120"
    CWD="$(pwd)"

    while [[ $# -gt 0 ]]; do
      case "$1" in
        --agent) if [[ $# -ge 2 ]]; then AGENT="$2"; shift 2; else shift; fi ;;
        --type) if [[ $# -ge 2 ]]; then INTERACTION_TYPE="$2"; shift 2; else shift; fi ;;
        --session) if [[ $# -ge 2 ]]; then SESSION="$2"; shift 2; else shift; fi ;;
        --title) if [[ $# -ge 2 ]]; then TITLE="$2"; shift 2; else shift; fi ;;
        --tool) if [[ $# -ge 2 ]]; then TOOL="$2"; shift 2; else shift; fi ;;
        --command) if [[ $# -ge 2 ]]; then CMD="$2"; shift 2; else shift; fi ;;
        --args-json) if [[ $# -ge 2 ]]; then ARGS_JSON="$2"; shift 2; else shift; fi ;;
        --plan-summary) if [[ $# -ge 2 ]]; then PLAN_SUMMARY="$2"; shift 2; else shift; fi ;;
        --question) if [[ $# -ge 2 ]]; then QUESTION="$2"; shift 2; else shift; fi ;;
        --cwd) if [[ $# -ge 2 ]]; then CWD="$2"; shift 2; else shift; fi ;;
        --timeout) if [[ $# -ge 2 ]]; then TIMEOUT="$2"; shift 2; else shift; fi ;;
        --non-blocking) BLOCKING="false"; shift ;;
        --blocking) BLOCKING="true"; shift ;;
        -h|--help)
          cat <<'EOF'
    Usage: ttn-hook.sh [options]
      --agent <claude_code|codex|antigravity|opencode|hermes>
      --type <tool_permission|plan_approval|question>
      --session <id>
      --title <text>
      --tool <name>
      --command <preview>
      --args-json <json-string>
      --plan-summary <text>
      --question <text>
      --cwd <path>
      --timeout <seconds>
      --blocking | --non-blocking
    EOF
          exit 0
          ;;
        *)
          shift
          ;;
      esac
    done

    STDIN_DATA=""
    if [[ ! -t 0 ]]; then
      STDIN_DATA="$(cat || true)"
    fi

    if ! command -v python3 >/dev/null 2>&1; then
      printf '%s\\n' '{"decision":"passthrough"}'
      exit 0
    fi

    # Validate/coerce TIMEOUT safely as a positive integer without bash arithmetic injection.
    if [[ "$TIMEOUT" =~ ^[0-9]+(\\.[0-9]+)?$ ]]; then
      TIMEOUT_INT="${TIMEOUT%%.*}"
    else
      TIMEOUT_INT="120"
    fi
    if [[ -z "$TIMEOUT_INT" || "$TIMEOUT_INT" -lt 1 ]]; then
      TIMEOUT_INT="120"
    fi

    PAYLOAD="$(python3 - "$AGENT" "$INTERACTION_TYPE" "$SESSION" "$TITLE" "$TOOL" "$CMD" "$ARGS_JSON" "$PLAN_SUMMARY" "$QUESTION" "$BLOCKING" "$TIMEOUT_INT" "$CWD" "$STDIN_DATA" <<'PYEOF'
    import json, sys

    (
        agent,
        itype,
        session,
        title,
        tool,
        cmd,
        args_json,
        plan_summary,
        question,
        blocking,
        timeout,
        cwd,
        raw_stdin,
    ) = sys.argv[1:14]

    data = {}
    if raw_stdin.strip():
        try:
            parsed = json.loads(raw_stdin)
            if isinstance(parsed, dict):
                data = parsed
        except Exception:
            pass

    try:
        timeout_val = float(data.get("timeoutSeconds") or timeout)
    except Exception:
        timeout_val = 120.0

    payload = {
        "agent": data.get("agent") or agent,
        "interactionType": data.get("interactionType") or itype,
        "blocking": data.get("blocking") if isinstance(data.get("blocking"), bool) else (blocking == "true"),
        "timeoutSeconds": timeout_val,
        "workingDirectory": data.get("workingDirectory") or data.get("cwd") or cwd,
    }

    for key, candidates in [
        ("id", [data.get("id")]),
        ("sessionId", [session, data.get("sessionId"), data.get("session_id")]),
        ("title", [title, data.get("title")]),
        ("toolName", [tool, data.get("toolName"), data.get("tool_name")]),
        ("planSummary", [plan_summary, data.get("planSummary"), data.get("plan_summary")]),
        ("question", [question, data.get("question"), data.get("message")]),
    ]:
        for val in candidates:
            if val is not None and str(val).strip():
                payload[key] = str(val)
                break

    if cmd:
        payload["commandPreview"] = cmd
    elif data.get("commandPreview"):
        payload["commandPreview"] = str(data["commandPreview"])
    elif isinstance(data.get("tool_input"), dict) and data["tool_input"].get("command"):
        payload["commandPreview"] = str(data["tool_input"]["command"])

    if args_json:
        payload["argumentsJSON"] = args_json
    elif data.get("argumentsJSON"):
        payload["argumentsJSON"] = str(data["argumentsJSON"])
    elif isinstance(data.get("tool_input"), dict):
        payload["argumentsJSON"] = json.dumps(data["tool_input"])

    if isinstance(data.get("planSteps"), list):
        payload["planSteps"] = [str(item) for item in data["planSteps"]]
    elif isinstance(data.get("plan_steps"), list):
        payload["planSteps"] = [str(item) for item in data["plan_steps"]]

    if isinstance(data.get("options"), list):
        payload["options"] = [str(item) for item in data["options"]]

    print(json.dumps(payload))
    PYEOF
    )"

    CURL_MAX_TIME=$((TIMEOUT_INT + 5))
    if [[ "$CURL_MAX_TIME" -lt 5 ]]; then
      CURL_MAX_TIME=5
    fi
    URL="http://127.0.0.1:${PORT}/api/v1/hooks/request"

    CURL_ARGS=(-sS --fail --max-time "$CURL_MAX_TIME" -H "Content-Type: application/json" -H "Expect:")
    if [[ -n "$TOKEN" ]]; then
      CURL_ARGS+=(-H "Authorization: Bearer ${TOKEN}")
    fi

    if RESPONSE="$(printf '%s' "$PAYLOAD" | curl "${CURL_ARGS[@]}" -X POST --data-binary @- "$URL" 2>/dev/null)" && [[ -n "$RESPONSE" ]]; then
      printf '%s\\n' "$RESPONSE"
    else
      printf '%s\\n' '{"decision":"passthrough"}'
    fi
    """
}
