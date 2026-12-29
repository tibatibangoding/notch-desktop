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
  printf '%s\n' '{"decision":"passthrough"}'
  exit 0
fi

# Validate/coerce TIMEOUT safely as a positive integer without bash arithmetic injection.
if [[ "$TIMEOUT" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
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
  printf '%s\n' "$RESPONSE"
else
  printf '%s\n' '{"decision":"passthrough"}'
fi
