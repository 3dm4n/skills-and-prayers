#!/usr/bin/env bash
# shellcheck disable=SC2034 # variables are read inside the check strings
# Tests for pr-ready with a fake gh. No network, no real repository.
set -uo pipefail

SOURCE="$(cd "$(dirname "$0")" && pwd)/pr-ready.sh"
command -v jq >/dev/null || { echo "jq is required" >&2; exit 1; }
TMP=$(mktemp -d "${TMPDIR:-/tmp}/pr-ready-test.XXXXXX")
TMP=$(cd "$TMP" && pwd -P)
trap 'rm -rf "$TMP"' EXIT
FAILURES=0

ok() { printf 'ok - %s\n' "$1"; }
not_ok() { FAILURES=$((FAILURES + 1)); printf 'not ok - %s\n' "$1" >&2; }
check() { if eval "$2"; then ok "$1"; else not_ok "$1"; fi; }

FAKES="$TMP/fakes"
FIX="$TMP/fixtures"
ROOT="$TMP/Root"
CALLS="$TMP/calls"
mkdir -p "$FAKES" "$FIX" "$ROOT/.jj/repo" "$ROOT/.git" "$ROOT/usr/bin"
cp "$SOURCE" "$ROOT/usr/bin/pr-ready"
chmod +x "$ROOT/usr/bin/pr-ready"
SCRIPT="$ROOT/usr/bin/pr-ready"
SHA=0123456789abcdef0123456789abcdef01234567

# gh: logs each call (and the folder `repo view` runs in). `pr view` prints the
# fixtures named in $FAKE_SEQ in turn, repeating the last; `api` answers by path,
# as if --jq had run.
cat >"$FAKES/gh" <<'FAKE'
#!/usr/bin/env bash
printf 'gh %s\n' "$*" >>"$CALLS"
case "$1 $2" in
  "repo view")
    printf 'cwd %s\n' "$PWD" >>"$CALLS"
    printf '%s\n' "${FAKE_REPO:-o/root}" ;;
  "pr view")
    n=$(($(cat "$CALLS.views" 2>/dev/null || echo 0) + 1))
    printf '%s\n' "$n" >"$CALLS.views"
    read -ra seq <<<"$FAKE_SEQ"
    ((n <= ${#seq[@]})) || n=${#seq[@]}
    cat "$FIX/${seq[n - 1]}.json"
    ;;
  api\ *)
    case "$2" in
      */actions/workflows) printf '%s\n' "${FAKE_WORKFLOWS:-1}" ;;
      */compare/*) printf '%s\n' "${FAKE_BEHIND:-0}" ;;
      repos/*/*) printf 'main\n' ;;
      *) exit 2 ;;
    esac
    ;;
  *) exit 2 ;;
esac
FAKE
chmod +x "$FAKES/gh"

# fixture NAME STATE DRAFT BASE MERGE_STATE CHECKS_JSON
fixture() {
  jq -n --arg state "$2" --argjson draft "$3" --arg base "$4" --arg ms "$5" --argjson checks "$6" --arg sha "$SHA" \
    '{title: "ABC-1: Do a thing", state: $state, isDraft: $draft, headRefOid: $sha,
      headRefName: "abc-1-do-a-thing", baseRefName: $base, mergeStateStatus: $ms,
      statusCheckRollup: $checks}' >"$FIX/$1.json"
}
run_check() {
  jq -n --arg s "$2" --arg c "$3" --arg at "${4:-2026-01-01T00:00:00Z}" --arg name "${1}" \
    '{__typename: "CheckRun", workflowName: "CI", name: $name, status: $s, conclusion: $c, startedAt: $at}'
}
GREEN="[$(run_check check COMPLETED SUCCESS)]"
PENDING="[$(run_check check IN_PROGRESS "")]"
RED="[$(run_check check COMPLETED FAILURE)]"
RERUN="[$(run_check check COMPLETED FAILURE 2026-01-01T00:00:00Z), $(run_check check COMPLETED SUCCESS 2026-01-02T00:00:00Z)]"
MIXED="[$(run_check lint COMPLETED SKIPPED), {\"__typename\": \"StatusContext\", \"context\": \"ext\", \"state\": \"SUCCESS\", \"createdAt\": \"2026-01-01T00:00:00Z\"}, $(run_check check COMPLETED SUCCESS)]"
fixture green OPEN false main CLEAN "$GREEN"
fixture pending OPEN false main UNSTABLE "$PENDING"
fixture red OPEN false main UNSTABLE "$RED"
fixture rerun OPEN false main CLEAN "$RERUN"
fixture mixed OPEN false main CLEAN "$MIXED"
fixture none OPEN false main CLEAN "[]"
fixture dirty OPEN false main DIRTY "$GREEN"
fixture unknown OPEN false main UNKNOWN "$GREEN"
fixture draft OPEN true main DRAFT "$GREEN"
fixture stacked OPEN false other-branch CLEAN "$GREEN"
fixture merged MERGED false main UNKNOWN "$GREEN"
fixture blocked OPEN false main BLOCKED "$GREEN"

run_at() {
  local script=$1
  shift
  : >"$CALLS"
  rm -f "$CALLS.views"
  CALLS="$CALLS" FIX="$FIX" PATH="$FAKES:$PATH" "$script" "$@" 2>&1
}
run() { run_at "$SCRIPT" "$@"; }
calls() { cat "$CALLS"; }
last() { tail -n 1 <<<"$out"; }
views() { cat "$CALLS.views"; }

out=$(FAKE_SEQ=green run 7); code=$?
check "green, clean and up to date is READY" '[[ $code -eq 0 && "$(last)" == "READY — #7 can merge at $SHA" ]]'
check "READY prints the squash command pinned to the full head" \
  '[[ "$out" == *"Command: gh pr merge 7 --repo o/root --squash --match-head-commit $SHA"* ]]'
check "a bare number takes the repo of the own checkout" \
  '[[ "$(calls)" == *"gh repo view"* && "$(calls)" == *"cwd $ROOT"* && "$(calls)" == *"pr view 7 --repo o/root"* ]]'
check "it never merges, pushes or edits" '! calls | grep -qE "pr (merge|edit|comment)|-X (POST|PUT|PATCH|DELETE)"'

WSCOPY="$ROOT/agents/Root-x"
mkdir -p "$WSCOPY/.jj" "$WSCOPY/usr/bin"
printf '%s\n' "$ROOT/.jj/repo" >"$WSCOPY/.jj/repo"
cp "$SOURCE" "$WSCOPY/usr/bin/pr-ready"
chmod +x "$WSCOPY/usr/bin/pr-ready"
out=$(FAKE_SEQ=green run_at "$WSCOPY/usr/bin/pr-ready" 7); code=$?
check "the root comes from the script's location: a workspace copy reads the main checkout's repo" \
  '[[ $code -eq 0 && "$(calls)" == *"cwd $ROOT"$'"'"'\n'"'"'* && "$(calls)" != *"cwd $WSCOPY"* ]]'
out=$(FAKE_SEQ=green ROOT="$TMP/elsewhere" BIN="$TMP/elsewhere" run 7); code=$?
check "no env variable moves the root" '[[ $code -eq 0 && "$(calls)" == *"cwd $ROOT"* ]]'

out=$(FAKE_SEQ=green FAKE_BEHIND=2 run 7); code=$?
check "behind the default branch is BEHIND, exit 3" '[[ $code -eq 3 && "$(last)" == "BEHIND — #7 is 2 commit(s) behind main"* ]]'
check "BEHIND prints no merge command" '[[ "$out" != *"Command:"* && "$out" == *"Base:    2 commit(s) behind main"* ]]'

out=$(FAKE_SEQ=pending FAKE_BEHIND=1 run 7); code=$?
check "behind with CI still running is BEHIND: the run is stale anyway" '[[ $code -eq 3 ]]'

out=$(FAKE_SEQ=red FAKE_BEHIND=1 run 7); code=$?
check "failing CI is NOT READY and names the check, even when behind" \
  '[[ $code -eq 2 && "$(last)" == "NOT READY — 1 CI check(s) failing; 1 commit(s) behind main" && "$out" == *"FAIL     CI / check (failure)"* ]]'

out=$(FAKE_SEQ=rerun run 7); code=$?
check "a re-run check keeps only its newest row" '[[ $code -eq 0 && "$out" == *"CI:      1 pass, 0 fail, 0 pending"* ]]'

out=$(FAKE_SEQ=mixed run 7); code=$?
check "skipped checks and commit statuses pass" '[[ $code -eq 0 && "$out" == *"2 pass, 0 fail, 0 pending, 1 skipped"* ]]'

out=$(FAKE_SEQ=none run 7); code=$?
check "zero CI rows is NOT READY" '[[ $code -eq 2 && "$(last)" == *"no CI has run for the head yet"* ]]'
out=$(FAKE_SEQ=none FAKE_WORKFLOWS=0 run 7); code=$?
check "a repo with no workflows asks for the user's say-so" '[[ $code -eq 2 && "$(last)" == *"no CI workflows"*"--allow-no-ci"* ]]'
out=$(FAKE_SEQ=none FAKE_WORKFLOWS=0 run --allow-no-ci 7); code=$?
check "--allow-no-ci accepts a repo with no workflows" '[[ $code -eq 0 && "$out" == *"accepted with --allow-no-ci"* ]]'
out=$(FAKE_SEQ=none FAKE_WORKFLOWS=3 run --allow-no-ci 7); code=$?
check "--allow-no-ci never excuses workflows that did not run" '[[ $code -eq 2 ]]'

out=$(FAKE_SEQ=dirty run 7); code=$?
check "a conflict is NOT READY, without a compare" \
  '[[ $code -eq 2 && "$(last)" == *"conflicts with main (DIRTY)"* && "$(calls)" != *compare* ]]'

out=$(FAKE_SEQ=draft run 7); code=$?
check "a draft is NOT READY" '[[ $code -eq 2 && "$(last)" == *"it is a draft"* ]]'
out=$(FAKE_SEQ=stacked run 7); code=$?
check "a stacked PR is NOT READY" '[[ $code -eq 2 && "$(last)" == *"stacked on other-branch"* ]]'
out=$(FAKE_SEQ=merged run 7); code=$?
check "a merged PR is NOT READY, no command" '[[ $code -eq 2 && "$(last)" == "NOT READY — the PR is MERGED" && "$out" != *Command:* ]]'
out=$(FAKE_SEQ=blocked run 7); code=$?
check "BLOCKED is NOT READY" '[[ $code -eq 2 && "$(last)" == *BLOCKED* ]]'

out=$(FAKE_SEQ=pending run 7); code=$?
check "pending CI without --wait answers at once" '[[ $code -eq 2 && "$(views)" == 1 && "$(last)" == *"still running"* ]]'
out=$(FAKE_SEQ="pending pending green" run --wait 1 --interval 0 7); code=$?
check "--wait re-reads pending CI until green" '[[ $code -eq 0 && "$(views)" == 3 && "$out" == *"Waiting: 1 CI check(s) still running"* ]]'
out=$(FAKE_SEQ="pending red green" run --wait 1 --interval 0 7); code=$?
check "--wait stops at the first failure" '[[ $code -eq 2 && "$(views)" == 2 ]]'
out=$(FAKE_SEQ="none green" run --wait 1 --interval 0 7); code=$?
check "--wait waits for CI to start" '[[ $code -eq 0 && "$(views)" == 2 ]]'
out=$(FAKE_SEQ="unknown green" run --interval 0 7); code=$?
check "an unknown merge state is re-read even without --wait" '[[ $code -eq 0 && "$(views)" == 2 ]]'

out=$(FAKE_SEQ=green run other/repo#12); code=$?
check "owner/repo#N names the repo" '[[ $code -eq 0 && "$(calls)" == *"pr view 12 --repo other/repo"* && "$(calls)" != *"repo view"* ]]'
out=$(FAKE_SEQ=green run https://github.com/other/repo/pull/13/files); code=$?
check "a PR URL names the repo" '[[ $code -eq 0 && "$(calls)" == *"pr view 13 --repo other/repo"* ]]'
out=$(FAKE_SEQ=green run -R x/y '#14'); code=$?
check "-R names the repo of a bare number" '[[ $code -eq 0 && "$(calls)" == *"pr view 14 --repo x/y"* ]]'
out=$(GH_REPO=g/h FAKE_SEQ=green run 15); code=$?
check "GH_REPO names the repo of a bare number" '[[ $code -eq 0 && "$(calls)" == *"pr view 15 --repo g/h"* ]]'

out=$(run not-a-pr); code=$?
check "a bad reference is an error" '[[ $code -eq 1 && "$out" == *"not a PR reference"* ]]'
out=$(run 1 2); code=$?
check "two PRs is an error" '[[ $code -eq 1 && "$out" == *"one PR at a time"* ]]'
out=$(run --wait soon 1); code=$?
check "--wait takes minutes" '[[ $code -eq 1 ]]'
out=$(run); code=$?
check "no PR prints usage and fails" '[[ $code -eq 1 && "$out" == usage:* ]]'
out=$(run --help); code=$?
check "--help prints usage" '[[ $code -eq 0 && "$out" == usage:* ]]'

((FAILURES == 0)) || { printf '%d failed\n' "$FAILURES" >&2; exit 1; }
printf 'all passed\n'
