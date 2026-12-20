#!/usr/bin/env bash
# Pipe-tests for pr-body-format.sh: feed synthetic PreToolUse payloads and
# assert allow (exit 0) / deny (exit 2).
set -uo pipefail

HOOK="$(cd "$(dirname "$0")" && pwd)/pr-body-format.sh"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/pr-body-format-test.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
FAILURES=0

GOOD=$'### Why?\n\nAgents drifted from the format.\n\n### How?\n\nA hook checks it.'
NO_HOW=$'### Why?\n\nAgents drifted.'
SUMMARY=$'## Summary\n- a\n\n### Why?\n\nx\n\n### How?\n\ny'
TEST_PLAN=$'### Why?\n\nx\n\n### How?\n\ny\n\n## Test plan\n- [ ] run it'
printf '%s\n' "$GOOD" >"$TMP/good.md"
printf '%s\n' "$NO_HOW" >"$TMP/no-how.md"
printf '%s\n' "$SUMMARY" >"$TMP/summary.md"
printf '%s\n' "$TEST_PLAN" >"$TMP/test-plan.md"
jq -n --arg b "$GOOD" '{body: $b}' >"$TMP/good.json"
jq -n --arg b "$NO_HOW" '{body: $b}' >"$TMP/no-how.json"
# Bodies far over a 64 KiB pipe buffer, headings first, so grep -q stops early.
FILLER=$(for i in $(seq 1 6000); do printf 'Plan line %d of a long implementation plan.\n' "$i"; done)
printf '%s\n\n%s\n' "$GOOD" "$FILLER" >"$TMP/large-good.md"
printf '%s\n\n%s\n' "$NO_HOW" "$FILLER" >"$TMP/large-no-how.md"
printf '%s\n\n%s\n' "$SUMMARY" "$FILLER" >"$TMP/large-summary.md"
jq -n --rawfile b "$TMP/large-good.md" '{body: $b}' >"$TMP/large-good.json"

# run <allow|deny> <command>
run() {
  local expect="$1" command="$2" status got
  jq -cn --arg cwd "$TMP" --arg c "$command" '{tool_name: "Bash", cwd: $cwd, tool_input: {command: $c}}' |
    bash "$HOOK" >/dev/null 2>"$TMP/stderr"
  status=$?
  case "$status" in 0) got=allow ;; 2) got=deny ;; *) got="error($status)" ;; esac
  if [[ "$got" == "$expect" ]]; then
    printf 'ok - %s: %s\n' "$expect" "${command%%$'\n'*}"
  else
    FAILURES=$((FAILURES + 1))
    printf 'not ok - expected %s, got %s: %s\n%s\n' "$expect" "$got" "$command" "$(cat "$TMP/stderr")" >&2
  fi
}

heredoc() {  # heredoc <gh subcommand> <body>
  printf '%s --body "$(cat <<'"'"'EOF'"'"'\n%s\nEOF\n)"' "$1" "$2"
}

echo "# not a PR body write"
run allow "gh pr view 19 --json body"
run allow "gh pr list"
run allow "gh pr edit 19 --add-label tooling"
run allow "gh pr edit 19 --title 'chore: rename'"
run allow "gh api repos/o/r/pulls/19/comments -f body='## Summary'"
run allow "gh api repos/o/r/pulls/19/reviews -f event=COMMENT -f body=x"
run allow "gh api repos/o/r/pulls"
run allow "git log --oneline"

echo "# --body-file"
run allow "gh pr create --base main --title t --body-file good.md"
run allow "gh pr create --title t --body-file=$TMP/good.md"
run allow "gh pr create --title t -F good.md"
run allow "gh pr edit 19 --body-file \"good.md\""
run deny "gh pr create --title t --body-file no-how.md"
run deny "gh pr create --title t --body-file summary.md"
run deny "gh pr create --title t --body-file test-plan.md"
run deny "gh pr edit 19 --body-file no-how.md"
run deny "gh pr create --title t --body-file missing.md"

echo "# inline --body and heredoc"
run allow "$(heredoc 'gh pr create --title t' "$GOOD")"
run allow "$(heredoc 'gh pr edit 19' "$GOOD")"
run deny "$(heredoc 'gh pr create --title t' "$NO_HOW")"
run deny "$(heredoc 'gh pr create --title t' "$SUMMARY")"
run deny "$(heredoc 'gh pr edit 19' "$TEST_PLAN")"
run allow "gh pr create --title t --body \"$GOOD\""
run deny "gh pr create --title t --body 'Fixes the thing.'"
run deny "gh pr create --title t -b 'Fixes the thing.'"
run allow "gh pr create --title t --body-file - <<'EOF'
$GOOD
EOF"
run deny "gh pr create --title t --body-file - <<'EOF'
$SUMMARY
EOF"
run allow "cat > body.md <<'EOF'
$GOOD
EOF
gh pr create --title t --body-file body.md"

echo "# gh pr create with no body"
run deny "gh pr create --title t --fill"
run deny "gh pr create"

echo "# gh api"
run allow "gh api -X PATCH repos/o/r/pulls/19 --input good.json"
run deny "gh api -X PATCH repos/o/r/pulls/19 --input no-how.json"
run allow "gh api repos/o/r/pulls/19 -X PATCH -F body=@good.md"
run deny "gh api repos/o/r/pulls/19 -X PATCH -F body=@summary.md"
run deny "gh api repos/o/r/pulls -f title=t -f head=x -f base=main -f body='Does a thing'"
run allow "gh api -X PATCH repos/o/r/pulls/19 --input - < good.json"
run deny "gh api --method PATCH repos/o/r/pulls/19 --input - < no-how.json"

echo "# large bodies"
if [[ $(wc -c <"$TMP/large-good.md") -gt 131072 ]]; then
  printf 'ok - large body is over 128 KiB\n'
else
  FAILURES=$((FAILURES + 1)); printf 'not ok - large body is too small\n' >&2
fi
for _ in 1 2 3 4 5; do
  run allow "gh pr create --title t --body-file large-good.md"
  run allow "gh api -X PATCH repos/o/r/pulls/19 --input large-good.json"
  run deny "gh pr edit 19 --body-file large-no-how.md"
  run deny "gh pr edit 19 --body-file large-summary.md"
done

echo "# malformed payloads"
for raw in "" "not json" "[]" '{"tool_input": {}}'; do
  if printf '%s' "$raw" | bash "$HOOK" >/dev/null 2>&1; then
    printf 'ok - allow: raw %q\n' "$raw"
  else
    FAILURES=$((FAILURES + 1)); printf 'not ok - raw %q was blocked\n' "$raw" >&2
  fi
done

printf '\n%d failed\n' "$FAILURES"
[[ "$FAILURES" -eq 0 ]]
