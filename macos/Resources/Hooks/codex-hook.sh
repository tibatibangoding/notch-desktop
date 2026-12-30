#!/usr/bin/env bash
# Tiba Tiba Notch hook wrapper for OpenAI Codex CLI.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec "${SCRIPT_DIR}/ttn-hook.sh" --agent codex "$@"
