#!/usr/bin/env bash
# PreToolUse(Bash): check jj, gh and the configured claude and script calls before they run outside the
# sandbox; the logic is in the .rb, which denies by printing JSON. A ruby crash, timeout or absence blocks.
set -uo pipefail

input=$(cat)
here=$(cd "$(dirname "$0")" && pwd)
config="$here/jj-gh-args.json"

# The skill folder's copy is the one pray verifies; a stray .rb beside this file never wins.
rb="$here/../skills/jj-gh-args/hooks/jj-gh-args.rb"
[[ -f "$rb" ]] || rb="$here/jj-gh-args.rb"

# Tool names for the fast path. Any key or type the .rb would refuse makes jq fail, and then
# every command goes to the .rb, which denies it with the reason.
names_filter='
def opt($k; f): (has($k) | not) or (.[$k] | f);
def strs: type == "array" and all(.[]; type == "string");
def name: test("\\A[A-Za-z0-9][A-Za-z0-9._-]*\\z");
if length != 1 then error("one JSON value") else .[0] end
| if type == "object"
    and (keys - ["claude_agents", "name", "scripts", "workspace_hint", "workspaces_dir"]) == []
    and opt("name"; type == "string") and opt("workspace_hint"; type == "string")
    and opt("workspaces_dir"; type == "string") and opt("claude_agents"; type == "boolean")
    and opt("scripts"; type == "object"
      and (keys - ["checkout_dirs", "checkout_flag", "dir", "names", "permission_mode_flag",
                   "permission_modes"]) == []
      and opt("dir"; type == "string") and opt("names"; strs and all(.[]; name))
      and opt("checkout_flag"; strs) and opt("checkout_dirs"; strs)
      and opt("permission_mode_flag"; strs) and opt("permission_modes"; strs))
  then (.scripts.names // [] | .[]), (if .claude_agents then "claude" else empty end)
  else error("bad config") end'
tools=(jj gh)
fast=false
if names=$(jq -rs "$names_filter" "$config" 2>/dev/null); then
  fast=true
  if [[ -n "$names" ]]; then
    while IFS= read -r name; do
      # A name the squashed match below could miss would let that script skip the hook.
      [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || fast=false
      tools+=("$name")
    done <<<"$names"
  fi
fi

# Fast path, kept in step with tools and mentions_tool? in the .rb: drop line breaks and every
# quote, backslash, $, brace and glob character, so j''j, "gh", j{j,} and j\<newline>j still
# read as jj and gh. Only the command counts: transcript_path always holds ".claude".
if command=$(printf '%s' "$input" | jq -er '.tool_input.command | strings' 2>/dev/null); then
  input_check=$command
else
  input_check=$input
fi
squashed=$(printf '%s' "$input_check" | sed -E 's/\\[nrt]//g' | tr -d "\\\\'\"\${},*?[]\n\r")
tool_named=false
for tool in "${tools[@]}"; do
  [[ "$squashed" == *"$tool"* ]] && tool_named=true
done
if [[ $fast == true && "$input" != *"\$'"* && "$input" != *'\u'* && $tool_named == false ]]; then
  exit 0
fi

if ! command -v ruby >/dev/null 2>&1; then
  echo "Blocked: jj-gh-args needs ruby to check this jj or gh call, and none is on PATH." >&2
  exit 2
fi
if [[ ! -f "$rb" ]]; then
  echo "Blocked: jj-gh-args.rb is missing, neither in $here/../skills/jj-gh-args/hooks/ nor in $here/, so this call was not checked." >&2
  exit 2
fi

limit=()
for cmd in timeout gtimeout; do
  if command -v "$cmd" >/dev/null 2>&1; then
    limit=("$cmd" -k 1 "${JJ_GH_ARGS_RUBY_TIMEOUT:-5}")
    break
  fi
done
output=$(printf '%s' "$input" |
  RUBYOPT='' RUBYLIB='' ${limit[@]+"${limit[@]}"} ruby --disable-gems "$rb" "$config" 2>/dev/null)
status=$?
if [[ $status -ne 0 ]]; then
  echo "Blocked: jj-gh-args.rb failed or timed out (exit $status) under $(command -v ruby), so this jj or gh call was not checked." >&2
  exit 2
fi
printf '%s' "$output"
exit 0
