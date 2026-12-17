#!/usr/bin/env bash
# Notification: raises a desktop notification for a prompt in a session nobody
# watches. Claude Code ignores the exit code; this always exits 0 anyway.
set -euo pipefail

INPUT=$(cat 2>/dev/null) || INPUT=""
field() { jq -r --arg key "$1" '.[$key] // "" | tostring' <<<"$INPUT" 2>/dev/null || true; }

cwd=$(field cwd)
name=$(field session_title)
agent=$(field agent_type)
[[ -n "$agent" ]] || agent=$(field agent_id)
message=$(field message)
[[ -n "$message" ]] || message="Claude needs your attention"

title="Claude Code"
[[ -z "$cwd" ]] || title+=": ${cwd##*/}"
[[ -z "$name" ]] || title+=" ($name)"
[[ -z "$agent" ]] || title+=" [$agent]"

if command -v osascript >/dev/null 2>&1; then
  osascript -e 'on run argv' -e 'display notification (item 2 of argv) with title (item 1 of argv)' \
    -e 'end run' "$title" "$message" >/dev/null 2>&1 || true
elif command -v notify-send >/dev/null 2>&1; then
  notify-send --urgency=critical --app-name="Claude Code" -- "$title" "$message" >/dev/null 2>&1 || true
fi
exit 0
