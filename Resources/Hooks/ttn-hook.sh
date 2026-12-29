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
    --agent) AGENT="${2:-claude_code}"; shift 2 ;;
    --type) INTERACTION_TYPE="${2:-tool_permission}"; shift 2 ;;
    --session) SESSION="${2:-}"; shift 2 ;;
    --title) TITLE="${2:-}"; shift 2 ;;
    --tool) TOOL="${2:-}"; shift 2 ;;
    --command) CMD="${2:-}"; shift 2 ;;
    --args-json) ARGS_JSON="${2:-}"; shift 2 ;;
    --plan-summary) PLAN_SUMMARY="${2:-}"; shift 2 ;;
    --question) QUESTION="${2:-}"; shift 2 ;;
    --cwd) CWD="${2:-$PWD}"; shift 2 ;;
    --timeout) TIMEOUT="${2:-120}"; shift 2 ;;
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
  printf '%s\n' '{"decision":"passthrough"}'
  exit 0
fi

PAYLOAD="$(python3 - "$AGENT" "$INTERACTION_TYPE" "$SESSION" "$TITLE" "$TOOL" "$CMD" "$ARGS_JSON" "$PLAN_SUMMARY" "$QUESTION" "$BLOCKING" "$TIMEOUT" "$CWD" "$STDIN_DATA" <<'PYEOF'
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

# Validate integer timeout for curl --max-time
CURL_MAX_TIME="$(python3 -c 'import sys; print(max(5, int(float(sys.argv[1])) + 5))' "$TIMEOUT" 2>/dev/null || echo 125)"
URL="http://127.0.0.1:${PORT}/api/v1/hooks/request"

CURL_ARGS=(-sS --fail --max-time "$CURL_MAX_TIME" -H "Content-Type: application/json")
if [[ -n "$TOKEN" ]]; then
  CURL_ARGS+=(-H "Authorization: Bearer ${TOKEN}")
fi

if RESPONSE="$(curl "${CURL_ARGS[@]}" -X POST --data "$PAYLOAD" "$URL" 2>/dev/null)" && [[ -n "$RESPONSE" ]]; then
  printf '%s\n' "$RESPONSE"
else
  printf '%s\n' '{"decision":"passthrough"}'
fi
