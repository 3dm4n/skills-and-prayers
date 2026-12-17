#!/usr/bin/env bash
# Tests for notify-permission-prompt.sh: runs it on a PATH holding only jq, cat
# and fake notify-send/osascript that log their arguments.
set -uo pipefail

HOOK="$(cd "$(dirname "$0")" && pwd)/notify-permission-prompt.sh"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/notify-permission-prompt-test.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
FAILURES=0
JQ=$(command -v jq)
CAT=$(command -v cat)
BASH_BIN=$(command -v bash)

ok() { printf 'ok - %s\n' "$1"; }
not_ok() { FAILURES=$((FAILURES + 1)); printf 'not ok - %s\n' "$1" >&2; }

# bin <tools...>: a fresh PATH dir with jq, cat and the named fakes; a fake
# named fail-<tool> logs, then exits 1
bin() {
  local dir="$TMP/bin" tool
  rm -rf "$dir"
  mkdir -p "$dir"
  ln -s "$JQ" "$dir/jq"
  ln -s "$CAT" "$dir/cat"
  for tool in "$@"; do
    local code=0
    [[ "$tool" == fail-* ]] && { tool=${tool#fail-}; code=1; }
    printf '#!%s\nprintf "%%s\\n" "%s" "$@" >>"%s"\nexit %s\n' "$BASH_BIN" "$tool" "$TMP/log" "$code" >"$dir/$tool"
    chmod +x "$dir/$tool"
  done
}

# run <payload>: runs the hook on the current bin dir, returns its exit status
run() {
  rm -f "$TMP/log"
  PATH="$TMP/bin" "$BASH_BIN" "$HOOK" <<<"$1" >"$TMP/out" 2>"$TMP/err"
}

log() { [[ -f "$TMP/log" ]] && "$CAT" "$TMP/log"; }

# expect <label> <payload> <expected log>
expect() {
  local status got
  run "$2"
  status=$?
  got=$(log)
  if [[ "$status" -eq 0 && "$got" == "$3" && ! -s "$TMP/out" ]]; then
    ok "$1"
  else
    not_ok "$1: exit $status, expected log $(printf '%q' "$3"), got $(printf '%q' "$got"), stdout $(printf '%q' "$("$CAT" "$TMP/out")")"
  fi
}

notify() { printf 'notify-send\n--urgency=critical\n--app-name=Claude Code\n--\n%s\n%s' "$1" "$2"; }
osa() {
  printf 'osascript\n-e\non run argv\n-e\n%s\n-e\nend run\n%s\n%s' \
    'display notification (item 2 of argv) with title (item 1 of argv)' "$1" "$2"
}

PROMPT='{"session_id":"s1","cwd":"/work/app","hook_event_name":"Notification","message":"Claude needs your permission to use Bash","notification_type":"permission_prompt"}'
MSG="Claude needs your permission to use Bash"

echo "# Linux"
bin notify-send
expect "cwd basename in the title" "$PROMPT" "$(notify "Claude Code: app" "$MSG")"
expect "session name and agent type" \
  "$("$JQ" -c '. + {session_title: "review-session", agent_type: "implementer", agent_id: "a1"}' <<<"$PROMPT")" \
  "$(notify "Claude Code: app (review-session) [implementer]" "$MSG")"
expect "agent id without a type" "$("$JQ" -c '. + {agent_id: "a1"}' <<<"$PROMPT")" \
  "$(notify "Claude Code: app [a1]" "$MSG")"
ODD=$'-x "q" \'s\' $(id)\nline 2'
expect "message with quotes, a leading dash and a newline" "$("$JQ" -c --arg m "$ODD" '.message = $m' <<<"$PROMPT")" \
  "$(notify "Claude Code: app" "$ODD")"
expect "no message" '{"cwd":"/w/app-feature"}' "$(notify "Claude Code: app-feature" "Claude needs your attention")"

echo "# macOS"
bin osascript
expect "osascript gets title and message as arguments" "$PROMPT" "$(osa "Claude Code: app" "$MSG")"
bin osascript notify-send
expect "osascript wins when both exist" "$PROMPT" "$(osa "Claude Code: app" "$MSG")"

echo "# fails open"
bin
expect "neither tool: no-op" "$PROMPT" ""
bin fail-notify-send
expect "failing notify-send still exits 0" "$PROMPT" "$(notify "Claude Code: app" "$MSG")"
bin fail-osascript
expect "failing osascript still exits 0" "$PROMPT" "$(osa "Claude Code: app" "$MSG")"
bin notify-send
for raw in "" "not json" "[]" "{}" '{"cwd": 5, "message": null}'; do
  expected=$(notify "Claude Code" "Claude needs your attention")
  [[ "$raw" == '{"cwd": 5'* ]] && expected=$(notify "Claude Code: 5" "Claude needs your attention")
  expect "malformed input: $(printf '%q' "$raw")" "$raw" "$expected"
done
rm "$TMP/bin/jq"
expect "no jq: notifies with defaults" "$PROMPT" "$(notify "Claude Code" "Claude needs your attention")"

printf '\n%d failed\n' "$FAILURES"
[[ "$FAILURES" -eq 0 ]]
