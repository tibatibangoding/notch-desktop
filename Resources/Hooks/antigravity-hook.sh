#!/usr/bin/env bash
# Tiba Tiba Notch hook wrapper for Antigravity.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec "${SCRIPT_DIR}/ttn-hook.sh" --agent antigravity "$@"
