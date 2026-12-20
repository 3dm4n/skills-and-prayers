#!/usr/bin/env bash
# shellcheck disable=SC2034 # variables are read inside the check strings
# Tests for cleanup-merged with fake gh, jj and git. No network, no real repository.
set -uo pipefail

SCRIPT="$(cd "$(dirname "$0")" && pwd)/cleanup-merged.sh"
command -v ruby >/dev/null || { echo "ruby is required" >&2; exit 1; }
command -v jq >/dev/null || { echo "jq is required" >&2; exit 1; }
TMP=$(mktemp -d "${TMPDIR:-/tmp}/cleanup-merged-test.XXXXXX")
TMP=$(cd "$TMP" && pwd -P)
trap 'rm -rf "$TMP"' EXIT
FAILURES=0

ok() { printf 'ok - %s\n' "$1"; }
not_ok() { FAILURES=$((FAILURES + 1)); printf 'not ok - %s\n' "$1" >&2; }
check() { if eval "$2"; then ok "$1"; else not_ok "$1"; fi; }

FAKES="$TMP/fakes"
JJS="$TMP/jj"
ROOT="$TMP/Root"
WS="$ROOT/agents"
CALLS="$TMP/calls"
CONFIG="$ROOT/.claude/hooks/jj-gh-args.json"
GOOD_CONFIG='{"workspaces_dir": "agents", "scripts": {"dir": "usr/bin", "checkout_dirs": ["repos"]}}'
mkdir -p "$FAKES" "$JJS" "$ROOT/.jj/repo" "$ROOT/.git" "$ROOT/repos/other/.jj/repo" "$ROOT/repos/other/.git" \
  "$ROOT/usr/bin" "$ROOT/.claude/hooks"
cp "$SCRIPT" "$ROOT/usr/bin/cleanup-merged"
chmod +x "$ROOT/usr/bin/cleanup-merged"
printf '%s\n' "$GOOD_CONFIG" >"$CONFIG"
HEAD_SHA=0123456789abcdef0123456789abcdef01234567
OTHER_SHA=fedcba9876543210fedcba9876543210fedcba98
BRANCH=user/abc-30-merge-pr

# gh: logs each call; $FAKE_STATE, $FAKE_CHILDREN, $FAKE_REMOTE (a sha, or empty
# for gone) and $FAKE_CROSS steer it. `api` answers as if --jq had run.
cat >"$FAKES/gh" <<'FAKE'
#!/usr/bin/env bash
printf 'gh %s\n' "$*" >>"$CALLS"
case "$1 $2" in
  "repo view") printf 'o/root\n' ;;
  "pr view")
    jq -n --arg state "${FAKE_STATE:-MERGED}" --arg title "${FAKE_TITLE-ABC-30: Add a /merge-pr command}" \
      --arg branch "$FAKE_BRANCH" --arg sha "$FAKE_HEAD" --argjson cross "${FAKE_CROSS:-false}" \
      '{title: $title, state: $state, headRefName: $branch, headRefOid: $sha, isCrossRepository: $cross}'
    ;;
  "pr list") printf '%s' "${FAKE_CHILDREN:-}" ;;
  "api -X") exit "${FAKE_DELETE_RC:-0}" ;;
  api\ *)
    case "$2" in
      */git/ref/heads/*)
        [[ -n "${FAKE_REMOTE-$FAKE_HEAD}" ]] || { echo 'gh: Not Found (HTTP 404)' >&2; exit 1; }
        printf '%s\n' "${FAKE_REMOTE-$FAKE_HEAD}"
        ;;
      repos/*/*) printf 'main\n' ;;
      *) exit 2 ;;
    esac
    ;;
  *) exit 2 ;;
esac
FAKE
# jj: logs each call; answers from $JJS/<workspace>.{mine,at,bookmark}.
cat >"$FAKES/jj" <<'FAKE'
#!/usr/bin/env bash
printf 'jj %s\n' "$*" >>"$CALLS"
[[ "$1" == -R ]] || exit 2
name=$(basename "$2")
shift 2
[[ "$1" == --ignore-working-copy ]] && shift
case "$1" in
  workspace) [[ "$2" == forget ]] || exit 2 ;;
  log)
    while (($#)); do [[ "$1" == -r ]] && rev=$2; shift; done
    case "$rev" in
      @) cat "$JJS/$name.at" ;;
      *'::@') cat "$JJS/$name.mine" 2>/dev/null || true ;;
      bookmarks*) cat "$JJS/$name.bookmark" 2>/dev/null || true ;;
      *) exit 2 ;;
    esac
    ;;
  *) exit 2 ;;
esac
FAKE
cat >"$FAKES/git" <<'FAKE'
#!/usr/bin/env bash
case "$2" in
  */repos/other) printf 'https://github.com/o/other.git\n' ;;
  *) printf 'github.com:O/Root.git\n' ;;
esac
FAKE
chmod +x "$FAKES/gh" "$FAKES/jj" "$FAKES/git"

OTHER="$ROOT/repos/other"

# workspace NAME MAIN_CHECKOUT MINE AT EMPTY DESCRIBED PARENTS [BOOKMARK]
# Made in $WS, or in $IN when set; NAME must be unique across both.
workspace() {
  local dir=${IN:-$WS}
  mkdir -p "$dir/$1/.jj"
  printf '%s\n' "$2/.jj/repo" >"$dir/$1/.jj/repo"
  printf '%s' "$3" >"$JJS/$1.mine"
  printf '%s %s %s %s' "$4" "$5" "$6" "$7" >"$JJS/$1.at"
  printf '%s' "${8:-}" >"$JJS/$1.bookmark"
}
reset_workspaces() {
  rm -rf "$WS" "$JJS" "$OTHER/tmp" "$TMP/elsewhere"
  mkdir -p "$WS" "$JJS"
  workspace Root-unrelated "$ROOT" "" aaaa changed described "$OTHER_SHA"
  workspace other-x "$ROOT/repos/other" "$HEAD_SHA" cccc changed described "$HEAD_SHA" "$HEAD_SHA"
}

run() {
  : >"$CALLS"
  CALLS="$CALLS" JJS="$JJS" FAKE_HEAD="${FAKE_HEAD:-$HEAD_SHA}" FAKE_BRANCH="${FAKE_BRANCH:-$BRANCH}" \
    PATH="$FAKES:$PATH" "$ROOT/usr/bin/cleanup-merged" "$@" 2>&1
}
calls() { cat "$CALLS"; }
deleted() { calls | grep -q -- "-X DELETE repos/o/root/git/refs/heads/$BRANCH"; }
forgot() { calls | grep -q "jj -R $WS/$1 workspace forget"; }

reset_workspaces
workspace Root-abc-30 "$ROOT" "$HEAD_SHA" "$HEAD_SHA" changed described "$OTHER_SHA" "$HEAD_SHA"
out=$(run 30); code=$?
check "merged: deletes the remote branch" '[[ $code -eq 0 ]] && deleted && [[ "$out" == *"Remote:  deleted $BRANCH"* ]]'
check "merged: forgets and deletes the workspace whose @ is the head" \
  'forgot Root-abc-30 && [[ ! -e "$WS/Root-abc-30" && "$out" == *"forgot and deleted $WS/Root-abc-30"* ]]'
check "other workspaces are left alone" '! forgot Root-unrelated && ! forgot other-x && [[ -d "$WS/Root-unrelated" && -d "$WS/other-x" ]]'

reset_workspaces
workspace victim "$ROOT" "$HEAD_SHA" "$HEAD_SHA" changed described "$OTHER_SHA" "$HEAD_SHA"
mv "$WS/victim" "$ROOT/victim"
ln -s "$ROOT/victim" "$WS/victim"
out=$(run 30); code=$?
check "a symlinked entry under the workspaces_dir is never forgotten or deleted" \
  '[[ -d "$ROOT/victim/.jj" ]] && ! calls | grep -q "victim workspace forget"'
rm -rf "$ROOT/victim"
check "only the PR's workspace is snapshotted" \
  '! calls | grep -E "jj -R $WS/Root-unrelated log" | grep -vq -- --ignore-working-copy'
check "the ticket comes from the title" '[[ "$out" == *"Ticket:  ABC-30"* ]]'

reset_workspaces
workspace Root-abc-30 "$ROOT" "$HEAD_SHA" bbbb empty undescribed "$HEAD_SHA" "$HEAD_SHA"
out=$(FAKE_TITLE="Add a command" run 30); code=$?
check "an empty undescribed change on the head is forgotten" '[[ $code -eq 0 ]] && forgot Root-abc-30 && [[ ! -e "$WS/Root-abc-30" ]]'
check "the ticket falls back to the branch" '[[ "$out" == *"Ticket:  ABC-30"* ]]'

reset_workspaces
workspace Root-abc-30 "$ROOT" "$HEAD_SHA" bbbb empty undescribed "$HEAD_SHA" "$HEAD_SHA"
out=$(run 30); code=$?
check "the PR's own workspace is snapshotted before it goes" \
  'calls | grep "jj -R $WS/Root-abc-30 log" | grep -q -v -- --ignore-working-copy && forgot Root-abc-30'

reset_workspaces
workspace Root-stacked "$ROOT" "$HEAD_SHA" bbbb empty undescribed "$HEAD_SHA"
out=$(run 30); code=$?
check "an empty @ an agent made on the head, with no local bookmark, is kept, exit 3" \
  '[[ $code -eq 3 && -d "$WS/Root-stacked" && "$out" == *"kept $WS/Root-stacked: no local bookmark $BRANCH"* && "$out" == *"Kept:    $WS/Root-stacked"* ]] && ! forgot Root-stacked'

reset_workspaces
workspace Root-stacked "$ROOT" "$HEAD_SHA" "$HEAD_SHA" changed described "$OTHER_SHA"
out=$(run 30); code=$?
check "@ at the head with no local bookmark is kept" \
  '[[ $code -eq 3 && -d "$WS/Root-stacked" && "$out" == *"no local bookmark"* ]] && ! forgot Root-stacked'

reset_workspaces
workspace Root-stacked "$ROOT" "$HEAD_SHA" bbbb empty undescribed "$HEAD_SHA"
out=$(run --dry-run 30); code=$?
check "--dry-run names the kept workspace too" '[[ $code -eq 3 && "$out" == *"no local bookmark"* ]] && ! forgot Root-stacked'

reset_workspaces
out=$(FAKE_TITLE="XYZ-29: Add a command" run 30)
check "a ticket with another key comes from the title" '[[ "$out" == *"Ticket:  XYZ-29"* ]]'
out=$(FAKE_TITLE="Add a command" FAKE_BRANCH=user/xyz-29-add-a-command run 30)
check "a lower-case branch gives its ticket upper-cased" '[[ "$out" == *"Ticket:  XYZ-29"* ]]'

reset_workspaces
workspace Root-abc-30 "$ROOT" "$HEAD_SHA" bbbb changed undescribed "$HEAD_SHA" "$HEAD_SHA"
out=$(run 30); code=$?
check "changes beyond the head keep the workspace, exit 3" \
  '[[ $code -eq 3 && -d "$WS/Root-abc-30" && "$out" == *"has changes beyond the merged head"* && "$out" == *"Kept:    $WS/Root-abc-30"* ]] && ! forgot Root-abc-30'
check "the remote branch still goes when the workspace stays" 'deleted'

reset_workspaces
workspace Root-abc-30 "$ROOT" "$HEAD_SHA" bbbb described undescribed "$HEAD_SHA" "$HEAD_SHA"
out=$(run 30); code=$?
check "a described change on the head keeps the workspace" '[[ $code -eq 3 && -d "$WS/Root-abc-30" ]]'

reset_workspaces
workspace Root-abc-30 "$ROOT" "$OTHER_SHA" "$OTHER_SHA" changed described "$HEAD_SHA" "$OTHER_SHA"
out=$(run 30); code=$?
check "a bookmark moved past the head keeps the workspace" \
  '[[ $code -eq 3 && -d "$WS/Root-abc-30" && "$out" == *"bookmark $BRANCH is at $OTHER_SHA"* ]] && ! forgot Root-abc-30'

reset_workspaces
workspace Root-abc-30 "$ROOT" "$HEAD_SHA" "$HEAD_SHA" changed described "$OTHER_SHA" "$HEAD_SHA"
out=$(cd "$WS/Root-abc-30" && run 30); code=$?
check "the current folder's workspace is kept" '[[ $code -eq 3 && -d "$WS/Root-abc-30" && "$out" == *"it is the current folder"* ]]'

reset_workspaces
workspace Root-abc-30 "$ROOT" "$HEAD_SHA" "$HEAD_SHA" changed described "$OTHER_SHA" "$HEAD_SHA"
out=$(run --dry-run 30); code=$?
check "--dry-run changes nothing" \
  '[[ $code -eq 0 && -d "$WS/Root-abc-30" ]] && ! deleted && ! forgot Root-abc-30 && [[ "$out" == *"would delete $BRANCH"* && "$out" == *"would forget and delete"* ]]'

reset_workspaces
out=$(FAKE_STATE=OPEN run 30); code=$?
check "an unmerged PR is refused, nothing deleted" '[[ $code -eq 2 && "$out" == *"#30 is OPEN, not MERGED"* ]] && ! deleted && ! calls | grep -q " forget"'

out=$(FAKE_CHILDREN="  #31 Child" run 30); code=$?
check "a PR stacked on the branch refuses, nothing deleted" '[[ $code -eq 2 && "$out" == *"#31 Child"* && "$out" == *"retarget"* ]] && ! deleted'

out=$(FAKE_REMOTE="$OTHER_SHA" run 30); code=$?
check "a remote branch past the head is kept, exit 3" '[[ $code -eq 3 && "$out" == *"kept $BRANCH: it is at $OTHER_SHA"* ]] && ! deleted'

out=$(FAKE_REMOTE="" run 30); code=$?
check "a remote branch already gone is fine" '[[ $code -eq 0 && "$out" == *"$BRANCH already gone"* ]] && ! deleted'

out=$(FAKE_DELETE_RC=1 run 30); code=$?
check "a failed delete is an error" '[[ $code -eq 1 && "$out" == *"cannot delete the remote branch"* ]]'

out=$(FAKE_CROSS=true run 30); code=$?
check "a fork's branch is never touched" '[[ $code -eq 0 && "$out" == *"a fork"* ]] && ! calls | grep -q "git/ref"'

out=$(FAKE_BRANCH=main run 30); code=$?
check "the default branch is never deleted" '[[ "$out" == *"kept main (the default branch)"* ]] && ! calls | grep -q "git/ref"'

reset_workspaces
out=$(run o/other#5); code=$?
check "a project's PR finds its checkout by origin and its workspaces" \
  '[[ $code -eq 3 && "$out" == *"has changes beyond the merged head"* ]] && ! forgot other-x && calls | grep -q "pr view 5 --repo o/other"'

out=$(run x/unknown#5); code=$?
check "a repo with no checkout under the root checks no workspace" '[[ $code -eq 0 && "$out" == *"no checkout of x/unknown"* ]] && ! calls | grep -q "^jj"'

reset_workspaces
out=$(run -C "$ROOT" 30); code=$?
check "-C names the checkout; no workspace holding the branch is said" '[[ $code -eq 0 && "$out" == *"none of $ROOT holds $BRANCH"* ]]'

project_forgot() { calls | grep -q "jj -R $1 workspace forget"; }

reset_workspaces
rm -rf "$WS/other-x"
IN="$OTHER/tmp" workspace ws-x "$OTHER" "$HEAD_SHA" bbbb empty undescribed "$HEAD_SHA" "$HEAD_SHA"
out=$(run o/other#5); code=$?
check "a clean workspace in the checkout's tmp/ws-* is forgotten and deleted" \
  '[[ $code -eq 0 && ! -e "$OTHER/tmp/ws-x" && "$out" == *"forgot and deleted $OTHER/tmp/ws-x"* ]] && project_forgot "$OTHER/tmp/ws-x"'

reset_workspaces
rm -rf "$WS/other-x"
IN="$OTHER/tmp" workspace ws-dirty "$OTHER" "$HEAD_SHA" bbbb changed undescribed "$HEAD_SHA" "$HEAD_SHA"
out=$(run o/other#5); code=$?
check "a dirty workspace in tmp/ws-* is kept, exit 3" \
  '[[ $code -eq 3 && -d "$OTHER/tmp/ws-dirty" && "$out" == *"Kept:    $OTHER/tmp/ws-dirty"* ]] && ! project_forgot "$OTHER/tmp/ws-dirty"'

reset_workspaces
rm -rf "$WS/other-x"
IN="$TMP/elsewhere" workspace ws-y "$OTHER" "$HEAD_SHA" bbbb empty undescribed "$HEAD_SHA" "$HEAD_SHA"
mkdir -p "$OTHER/tmp"
ln -s "$TMP/elsewhere/ws-y" "$OTHER/tmp/ws-y"
out=$(run o/other#5); code=$?
check "a symlinked tmp/ws-* entry is never forgotten or deleted" \
  '[[ -d "$TMP/elsewhere/ws-y/.jj" ]] && ! calls | grep -q "ws-y workspace forget"'

reset_workspaces
rm -rf "$WS/other-x"
IN="$TMP/elsewhere" workspace ws-z "$OTHER" "$HEAD_SHA" bbbb empty undescribed "$HEAD_SHA" "$HEAD_SHA"
ln -s "$TMP/elsewhere" "$OTHER/tmp"
out=$(run o/other#5); code=$?
check "a symlinked tmp/ is skipped and said, nothing in it touched" \
  '[[ -d "$TMP/elsewhere/ws-z/.jj" && "$out" == *"$OTHER/tmp is a symlink"* ]] && ! calls | grep -q "ws-z"'
rm -f "$OTHER/tmp"

reset_workspaces
rm -rf "$WS/other-x"
IN="$OTHER/tmp" workspace notws "$OTHER" "$HEAD_SHA" bbbb empty undescribed "$HEAD_SHA" "$HEAD_SHA"
out=$(run o/other#5); code=$?
check "a workspace in tmp/ not named ws-* is not touched" \
  '[[ $code -eq 0 && -d "$OTHER/tmp/notws" ]] && ! calls | grep -q "notws"'

check "no jj call abandons, rebases or pushes" '! grep -E "jj -R" "$SCRIPT" | grep -qE "abandon|rebase|git push"'

out=$(run not-a-pr); code=$?
check "a bad reference is an error" '[[ $code -eq 1 && "$out" == *"not a PR reference"* ]]'
out=$(run); code=$?
check "no PR prints usage and fails" '[[ $code -eq 1 && "$out" == usage:* ]]'
out=$(run --help); code=$?
check "--help prints usage" '[[ $code -eq 0 && "$out" == usage:* ]]'

# -C stays inside the root's own checkout_dirs.
mkdir -p "$TMP/outside/.jj/repo" "$ROOT/repos/other/deep/.jj/repo"
reset_workspaces
out=$(run -C "$TMP/outside" 30); code=$?
check "-C on a folder outside the root is refused, nothing deleted" \
  '[[ $code -eq 1 && "$out" == *"neither this checkout"* ]] && ! calls | grep -q "^gh"'
out=$(run -C "$ROOT/repos/other/deep" 30); code=$?
check "-C deeper than a checkout_dirs folder is refused" '[[ $code -eq 1 && "$out" == *"neither this checkout"* ]]'
out=$(run -C "$OTHER" 5); code=$?
check "-C on a folder directly under a checkout_dirs folder is allowed" \
  '[[ $code -eq 3 && "$out" == *"has changes beyond the merged head"* ]]'

# The root comes from where the script lives.
reset_workspaces
workspace Root-abc-30 "$ROOT" "$HEAD_SHA" "$HEAD_SHA" changed described "$OTHER_SHA" "$HEAD_SHA"
COPY="$WS/Root-copy"
mkdir -p "$COPY/.jj" "$COPY/usr/bin" "$COPY/.claude/hooks"
printf '%s\n' "$ROOT/.jj/repo" >"$COPY/.jj/repo"
cp "$SCRIPT" "$COPY/usr/bin/cleanup-merged"
chmod +x "$COPY/usr/bin/cleanup-merged"
printf '{"workspaces_dir": ".."}\n' >"$COPY/.claude/hooks/jj-gh-args.json"
: >"$CALLS"
out=$(CALLS="$CALLS" JJS="$JJS" FAKE_HEAD="$HEAD_SHA" FAKE_BRANCH="$BRANCH" PATH="$FAKES:$PATH" "$COPY/usr/bin/cleanup-merged" 30 2>&1); code=$?
check "a copy in a jj workspace acts for the main checkout, with the main checkout's config" \
  '[[ $code -eq 0 ]] && forgot Root-abc-30 && [[ -d "$COPY" ]]'
rm -rf "$COPY"

reset_workspaces
workspace Root-abc-30 "$ROOT" "$HEAD_SHA" "$HEAD_SHA" changed described "$OTHER_SHA" "$HEAD_SHA"
mkdir -p "$TMP/Other/.jj/repo" "$TMP/Other/agents"
out=$(REPO_ROOT="$TMP/Other" CHECKOUT_ROOT="$TMP/Other" run 30); code=$?
check "no env variable moves the root" '[[ $code -eq 0 ]] && forgot Root-abc-30 && ! calls | grep -q Other'

# config_case NAME JSON PATTERN: the config fails with PATTERN and nothing runs.
config_case() {
  pattern=$3
  printf '%s\n' "$2" >"$CONFIG"
  out=$(run 30); code=$?
  check "config: $1 is an error" '[[ $code -eq 1 && "$out" == *"$pattern"* && -z "$(calls)" ]]'
}
config_case "malformed JSON" '{"workspaces_dir": ' "not valid JSON"
config_case "a .. workspaces_dir" '{"workspaces_dir": ".."}' "without empty, . or .. segments"
config_case "an absolute workspaces_dir" '{"workspaces_dir": "/tmp"}' "without empty, . or .. segments"
config_case "a nested workspaces_dir" '{"workspaces_dir": "a/b"}' "one folder name"
config_case "a non-string workspaces_dir" '{"workspaces_dir": ["agents"]}' "without empty, . or .. segments"
config_case "a scripts that is no object" '{"scripts": "x"}' "scripts must be an object"
config_case "a checkout_dirs that is no array" '{"scripts": {"checkout_dirs": {"a": 1}}}' "must be an array of strings"
config_case "a .. checkout_dirs entry" '{"scripts": {"checkout_dirs": [".."]}}' "without empty, . or .. segments"
config_case "an absolute checkout_dirs entry" '{"scripts": {"checkout_dirs": ["/"]}}' "without empty, . or .. segments"
config_case "an empty checkout_dirs segment" '{"scripts": {"checkout_dirs": ["repos/"]}}' "without empty, . or .. segments"

rm -f "$CONFIG"
out=$(run 30); code=$?
check "config: a missing file is an error" '[[ $code -eq 1 && "$out" == *"the file is missing"* && -z "$(calls)" ]]'

printf '%s\n' "$GOOD_CONFIG" >"$CONFIG"
reset_workspaces
workspace Root-abc-30 "$ROOT" "$HEAD_SHA" "$HEAD_SHA" changed described "$OTHER_SHA" "$HEAD_SHA"
mv "$WS" "$TMP/agents"
ln -s "$TMP/agents" "$WS"
out=$(run 30); code=$?
check "config: a symlinked workspaces_dir is an error, nothing deleted" \
  '[[ $code -eq 1 && "$out" == *"is a symlink"* && -z "$(calls)" && -d "$TMP/agents/Root-abc-30" ]]'
rm "$WS"
mv "$TMP/agents" "$WS"

printf '{"scripts": {"checkout_dirs": ["repos"]}}\n' >"$CONFIG"
reset_workspaces
workspace Root-abc-30 "$ROOT" "$HEAD_SHA" "$HEAD_SHA" changed described "$OTHER_SHA" "$HEAD_SHA"
out=$(run 30); code=$?
check "config: no workspaces_dir skips that scan" \
  '[[ $code -eq 0 && -d "$WS/Root-abc-30" && "$out" == *"none of $ROOT holds $BRANCH"* ]] && ! calls | grep -q "^jj"'

printf '{}\n' >"$CONFIG"
reset_workspaces
out=$(run o/other#5); code=$?
check "config: no checkout_dirs finds no project checkout" '[[ $code -eq 0 && "$out" == *"no checkout of o/other"* ]]'
out=$(run -C "$OTHER" 5); code=$?
check "config: no checkout_dirs refuses any -C but the own root" '[[ $code -eq 1 && "$out" == *"neither this checkout"* ]]'
printf '%s\n' "$GOOD_CONFIG" >"$CONFIG"

((FAILURES == 0)) || { printf '%d failed\n' "$FAILURES" >&2; exit 1; }
printf 'all passed\n'
