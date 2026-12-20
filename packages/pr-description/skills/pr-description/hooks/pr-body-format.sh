#!/usr/bin/env bash
# PreToolUse(Bash): blocks `gh pr create` / `gh pr edit --body*` / `gh api .../pulls`
# writes whose body is not in the format from .claude/skills/pr-description/SKILL.md.
#
# Agents tend to reach for `gh pr create` without reading the command file; a
# hook runs whether or not anyone remembered.
set -uo pipefail

INPUT=$(cat)
COMMAND=$(printf '%s' "$INPUT" | jq -r '.tool_input.command // empty' 2>/dev/null)
CWD=$(printf '%s' "$INPUT" | jq -r '.cwd // empty' 2>/dev/null)
[[ -n "$COMMAND" ]] || exit 0
[[ -n "$CWD" && -d "$CWD" ]] && { cd "$CWD" || exit 0; }

q="[\"']"
pr_create_re='gh[[:space:]]+pr[[:space:]]+create([[:space:]]|$)'
pr_edit_re='gh[[:space:]]+pr[[:space:]]+edit([[:space:]]|$)'
api_re='gh[[:space:]]+api[[:space:]]'
# Only the PR itself: pulls/N/comments, /reviews etc. do not match.
pulls_re="/pulls(/[0-9]+)?([[:space:]?]|${q}|\$)"
api_body_re='(body|--input|[<])'

kind=""
if [[ "$COMMAND" =~ $pr_create_re ]]; then
  kind=create
elif [[ "$COMMAND" =~ $pr_edit_re ]]; then
  kind=edit
elif [[ "$COMMAND" =~ $api_re && "$COMMAND" =~ $pulls_re && "$COMMAND" =~ $api_body_re ]]; then
  kind=api
fi
[[ -n "$kind" ]] || exit 0

read_file() {  # read_file <path>: the file's text, or a JSON payload's .body
  local path="${1/#\~/$HOME}"
  [[ -f "$path" ]] || return 1
  if jq -e 'type == "object" and has("body")' "$path" >/dev/null 2>&1; then
    jq -r '.body' "$path"
  else
    cat "$path"
  fi
}

# Recover the body. When it comes from a file that does not exist yet (written
# earlier in the same command), or inline / via heredoc, inspect the command
# text itself: heredoc lines and quoted bodies start a line or follow a quote.
BODY=""
has_body=false
unread=""
path_re="[[:space:]]*=?[[:space:]]*${q}?([^[:space:];|&)\"']+)"
file_flag_re="(--body-file|[[:space:]]-F|--input)${path_re}"
redirect_re="[[:space:]][<][[:space:]]*${q}?([^[:space:];|&)<\"']+)"
inline_re="(--body|[[:space:]]-b[[:space:]]|[[:space:]]-[fF][[:space:]]+${q}?body=)"
file=""
if [[ "$COMMAND" =~ $file_flag_re ]]; then
  has_body=true
  file="${BASH_REMATCH[2]}"
  file="${file#body=@}"
fi
# `--body-file -` / `--input -` read stdin, which may be a `< file` redirect.
if [[ ( -z "$file" || "$file" == "-" ) && "$COMMAND" =~ $redirect_re ]]; then
  has_body=true
  file="${BASH_REMATCH[1]}"
fi
if [[ -n "$file" && "$file" != "-" ]]; then
  BODY=$(read_file "$file") || unread="$file"
fi
[[ "$COMMAND" =~ $inline_re ]] && has_body=true
if [[ "$has_body" == true && -z "$BODY" ]]; then
  BODY="$COMMAND"
fi

if [[ "$has_body" != true ]]; then
  # `gh pr edit --title ...` and friends leave the body alone.
  [[ "$kind" == create ]] || exit 0
  echo "Blocked: gh pr create without --body / --body-file would fall back to an editor or --fill. Pass a body in the .claude/skills/pr-description/SKILL.md format." >&2
  exit 2
fi

start='(^|["'\''])[[:space:]]*'
problems=()
# A here-string, not a pipe: grep -q exits on its first match, and under
# pipefail the writer's SIGPIPE on a large body would fail the check.
grep -Eq "${start}### Why\?" <<<"$BODY" || problems+=("missing ### Why?")
grep -Eq "${start}### How\?" <<<"$BODY" || problems+=("missing ### How?")
grep -Eiq "${start}#{1,6}[[:space:]]*Summary" <<<"$BODY" && problems+=("has a Summary heading")
grep -Eiq "${start}(#{1,6}[[:space:]]*|\*\*)Test plan" <<<"$BODY" && problems+=("has a Test plan section")

[[ ${#problems[@]} -eq 0 ]] && exit 0

{
  printf 'Blocked: PR body %s.\n' "$(IFS=,; echo "${problems[*]}" | sed 's/,/, /g')"
  [[ -n "$unread" ]] && printf 'Could not read %s, so the command text was checked instead; pass a literal path to an existing file.\n' "$unread"
  cat <<'MSG'

Read .claude/skills/pr-description/SKILL.md and use its format:

  ### Why?
  [the problem being solved - from the user, never fabricated]

  ### How?
  [1-2 sentences; the diff shows the implementation]

  <details>
  <summary>Implementation Plan</summary>
  [contents of docs/tasks/<TICKET>/plan.md; omit the block if there is no plan]
  </details>

No "## Summary" list, no "Test plan" section, no file lists, no narration of
the diff. Optional, only when the user discussed them: ### Decisions,
### Risks.
MSG
} >&2
exit 2
