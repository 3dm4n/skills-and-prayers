#!/usr/bin/env bash
# shellcheck disable=SC2034 # variables are read inside the check strings
# Tests for merge-queue with fake gh, jj, git, pr-ready, cleanup-merged and
# refresh-main. No network, no real repository.
set -uo pipefail

SOURCE="$(cd "$(dirname "$0")" && pwd)/merge-queue.sh"
command -v ruby >/dev/null || { echo "ruby is required" >&2; exit 1; }
command -v jq >/dev/null || { echo "jq is required" >&2; exit 1; }
TMP=$(mktemp -d "${TMPDIR:-/tmp}/merge-queue-test.XXXXXX")
TMP=$(cd "$TMP" && pwd -P)
trap 'rm -rf "$TMP"' EXIT
FAILURES=0

ok() { printf 'ok - %s\n' "$1"; }
not_ok() { FAILURES=$((FAILURES + 1)); printf 'not ok - %s\n' "$1" >&2; }
check() { if eval "$2"; then ok "$1"; else not_ok "$1"; fi; }

FAKES="$TMP/fakes"
ROOT="$TMP/Root"
BINDIR="$ROOT/usr/bin"
WSDIR="$ROOT/agents"
OTHER="$ROOT/repos/other"
STATE="$TMP/state"
JJS="$TMP/jj"
CALLS="$TMP/calls"
CONFIG="$ROOT/.claude/hooks/jj-gh-args.json"
GOOD_CONFIG='{"workspaces_dir": "agents", "scripts": {"dir": "usr/bin", "checkout_dirs": ["repos"]}}'
NO_WS_CONFIG='{"scripts": {"dir": "usr/bin", "checkout_dirs": ["repos"]}}'
mkdir -p "$FAKES" "$BINDIR" "$ROOT/.jj/repo" "$ROOT/.git" "$OTHER/.jj/repo" "$OTHER/.git" "$ROOT/.claude/hooks"
cp "$SOURCE" "$BINDIR/merge-queue"
chmod +x "$BINDIR/merge-queue"
SCRIPT="$BINDIR/merge-queue"
SHA1=1111111111111111111111111111111111111111
SHA2=2222222222222222222222222222222222222222
SHA3=3333333333333333333333333333333333333333

# pr-ready: answers from $STATE/pr.<N>, one "CODE HEAD" line per call, repeating the last.
# CODE 4 is CI still running: with --wait above 0 it reads on to the next line.
cat >"$BINDIR/pr-ready" <<'FAKE'
#!/usr/bin/env bash
printf 'pr-ready %s\n' "$*" >>"$CALLS"
n=${!#}
wait=0
args=("$@")
for ((i = 0; i < $#; i++)); do [[ "${args[i]}" != --wait ]] || wait=${args[i + 1]}; done
file="$STATE/pr.$n"
drop() { if (($(wc -l <"$file") > 1)); then tail -n +2 "$file" >"$file.next" && mv "$file.next" "$file"; fi; }
read -r code head <"$file"
while [[ "$code" == 4 ]] && ((wait > 0 && $(wc -l <"$file") > 1)); do
  printf 'Waiting: 1 CI check(s) still running\n'
  drop
  read -r code head <"$file"
done
drop
[[ "$code" != 1 ]] || { echo 'pr-ready: cannot read PR' >&2; exit 1; }
printf 'PR #%s (o/root): ABC-%s: Thing %s\n' "$n" "$n" "$n"
printf 'Head:    %s (abc-%s-thing -> main)\n\n' "$head" "$n"
case "$code" in
  0) printf 'Command: gh pr merge %s --repo o/root --squash --match-head-commit %s\n' "$n" "$head"
     printf 'READY — #%s can merge at %s\n' "$n" "$head" ;;
  2) printf 'NOT READY — %s\n' "${FAKE_REASON:-1 CI check(s) failing}" ;;
  3) printf 'BEHIND — #%s is 1 commit(s) behind main: rebase\n' "$n" ;;
  4) printf 'NOT READY — 1 CI check(s) still running\n'; exit 2 ;;
esac
exit "$code"
FAKE
cat >"$BINDIR/cleanup-merged" <<'FAKE'
#!/usr/bin/env bash
printf 'cleanup-merged %s\n' "$*" >>"$CALLS"
printf 'Ticket:  ABC-%s\n' "${!#}"
[[ "${FAKE_CLEANUP_RC:-0}" != 3 ]] || printf 'Kept:    /ws/x\n'
exit "${FAKE_CLEANUP_RC:-0}"
FAKE
cat >"$BINDIR/refresh-main" <<'FAKE'
#!/usr/bin/env bash
printf 'refresh-main %s\n' "$*" >>"$CALLS"
if [[ "${FAKE_MAIN_RC:-0}" == 3 ]]; then
  printf "Held back: main changes protected files; fetched only. The user runs:\n  ! jj -R /p new 'commit_id(abc)'\n"
fi
exit "${FAKE_MAIN_RC:-0}"
FAKE
# gh: logs each call; a merge records the pinned head in $STATE/merged.<N>. An open PR's
# head is the next line of $STATE/heads.<N>, else the head of pr-ready's next answer.
cat >"$FAKES/gh" <<'FAKE'
#!/usr/bin/env bash
printf 'gh %s\n' "$*" >>"$CALLS"
merged() {
  jq -n --arg h "$(cat "$STATE/merged.$1")" '{state: "MERGED", merged: true, headRefOid: $h, head: {sha: $h},
    mergeCommit: {oid: "m\($h[0:8])"}, merge_commit_sha: "m\($h[0:8])"}'
}
head_of() {
  local f="$STATE/heads.$1" h _
  if [[ -f "$f" ]]; then
    read -r h <"$f"
    if (($(wc -l <"$f") > 1)); then tail -n +2 "$f" >"$f.next" && mv "$f.next" "$f"; fi
  else
    read -r _ h <"$STATE/pr.$1"
  fi
  printf '%s' "$h"
}
case "$1 $2" in
  "repo view") printf 'o/root\n' ;;
  "pr merge")
    [[ -z "${FAKE_GRAPHQL_DOWN:-}" ]] || exit 1
    [[ "${FAKE_MERGE_RC:-0}" == 0 ]] || exit "$FAKE_MERGE_RC"
    printf '%s\n' "${!#}" >"$STATE/merged.$3"
    ;;
  "pr view")
    [[ -z "${FAKE_GRAPHQL_DOWN:-}" ]] || exit 1
    if [[ -f "$STATE/merged.$3" ]]; then
      merged "$3"
    else
      jq -n --arg h "$(head_of "$3")" '{state: "OPEN", headRefOid: $h, mergeCommit: null}'
    fi
    ;;
  "api -X")
    [[ "${FAKE_PUT_RC:-0}" == 0 ]] || exit "$FAKE_PUT_RC"
    n=${4#*/pulls/}; n=${n%/merge}
    for a in "$@"; do [[ "$a" != sha=* ]] || printf '%s\n' "${a#sha=}" >"$STATE/merged.$n"; done
    ;;
  api\ *)
    case "$2" in
      */check-runs*) printf '%s\n' "${FAKE_CHECKS:-pass}" ;;
      */compare/*) printf '%s\n' "${FAKE_BEHIND:-0}" ;;
      */pulls/*)
        n=${2##*/}
        if [[ -f "$STATE/merged.$n" ]]; then merged "$n"; else cat "$STATE/rest.$n"; fi
        ;;
      repos/*/*) printf 'main\n' ;;
      *) exit 2 ;;
    esac
    ;;
  *) exit 2 ;;
esac
FAKE
# jj: logs each call; answers from $JJS/<folder>.{mine,bookmark,conflicts}. A rebase
# moves the bookmark to $JJS/<folder>.rebased; $JJS/<folder>.signfail fails it once.
cat >"$FAKES/jj" <<'FAKE'
#!/usr/bin/env bash
printf 'jj %s\n' "$*" >>"$CALLS"
[[ "$1" == -R ]] || exit 2
name=$(basename "$2")
shift 2
[[ "$1" == --ignore-working-copy ]] && shift
case "$1 ${2:-}" in
  "git fetch" | "bookmark track" | "undo ") ;;
  "git push") exit "${FAKE_PUSH_RC:-0}" ;;
  rebase*)
    if [[ -f "$JJS/$name.signfail" ]]; then
      rm "$JJS/$name.signfail"
      echo 'Error: Failed to sign commit' >&2
      exit 1
    fi
    [[ ! -f "$JJS/$name.rebased" ]] || cp "$JJS/$name.rebased" "$JJS/$name.bookmark"
    ;;
  "workspace add")
    ws=${!#}
    mkdir -p "$ws/.jj"
    printf '%s\n' "${FAKE_MAIN_REPO:-$FAKE_ROOT/.jj/repo}" >"$ws/.jj/repo"
    w=$(basename "$ws")
    printf '%s\n' "$FAKE_TRACKED" >"$JJS/$w.bookmark"
    printf '%s\n' "$FAKE_TRACKED" >"$JJS/$w.mine"
    [[ -z "${FAKE_TRACK_REBASED:-}" ]] || printf '%s\n' "$FAKE_TRACK_REBASED" >"$JJS/$w.rebased"
    ;;
  log*)
    while (($#)); do [[ "$1" == -r ]] && rev=$2; shift; done
    case "$rev" in
      *'::@') cat "$JJS/$name.mine" 2>/dev/null || true ;;
      *'conflicts()') cat "$JJS/$name.conflicts" 2>/dev/null || true ;;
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
chmod +x "$FAKES"/* "$BINDIR/pr-ready" "$BINDIR/cleanup-merged" "$BINDIR/refresh-main"

# pr N LINE... : the pr-ready answers for #N, in order.
pr() { local n=$1; shift; printf '%s\n' "$@" >"$STATE/pr.$n"; }
# workspace NAME MAIN BOOKMARK [REBASED]: a workspace whose @ holds the bookmark, made in
# $WSDIR, or in $IN when set.
workspace() {
  local dir=${IN:-$WSDIR}
  mkdir -p "$dir/$1/.jj"
  printf '%s\n' "$2/.jj/repo" >"$dir/$1/.jj/repo"
  printf '%s\n' "$3" >"$JJS/$1.mine"
  printf '%s\n' "$3" >"$JJS/$1.bookmark"
  [[ -z "${4:-}" ]] || printf '%s\n' "$4" >"$JJS/$1.rebased"
}
config() { printf '%s\n' "$1" >"$CONFIG"; }
reset() {
  rm -rf "$STATE" "$JJS" "$WSDIR" "$ROOT/tmp" "$TMP/elsewhere"
  mkdir -p "$STATE" "$JJS" "$WSDIR"
  config "$GOOD_CONFIG"
}

run_at() {
  local script=$1
  shift
  : >"$CALLS"
  CALLS="$CALLS" STATE="$STATE" JJS="$JJS" FAKE_ROOT="$ROOT" MERGE_QUEUE_SIGN_WAIT=0 MERGE_QUEUE_HEAD_POLL=0 \
    PATH="$FAKES:$PATH" "$script" --interval 0 "$@" 2>&1
}
run() { run_at "$SCRIPT" "$@"; }
calls() { cat "$CALLS"; }
merges() { calls | grep -E '^gh (pr merge|api -X PUT)' || true; }
# No gh write, jj rebase or jj push happened.
untouched() { ! calls | grep -qE '^gh (pr merge|api -X)|^jj .* (rebase|git push)'; }

reset
pr 7 "0 $SHA1"
pr 8 "0 $SHA2"
out=$(run 7 8); code=$?
check "two READY PRs merge in order, exit 0" \
  '[[ $code -eq 0 && "$(merges)" == "gh pr merge 7 --repo o/root --squash --match-head-commit $SHA1"$'"'"'\n'"'"'"gh pr merge 8 --repo o/root --squash --match-head-commit $SHA2" ]]'
check "each merged PR is cleaned up" '[[ "$(calls | grep -c ^cleanup-merged)" == 2 && "$(calls)" == *"cleanup-merged -R o/root 8"* ]]'
check "refresh-main runs once, after the queue, on the own checkout" \
  '[[ "$(calls | grep -c ^refresh-main)" == 1 && "$(calls | tail -n 1)" == "refresh-main " ]]'
check "the summary names the merges and tickets" \
  '[[ "$out" == *"Merged:  o/root#7 ABC-7: Thing 7 -> m11111111"* && "$out" == *"Ticket:  ABC-8"* ]]'
check "no rebase when nothing is behind" '! calls | grep -q "^jj"'

reset
WSCOPY="$WSDIR/Root-copy"
mkdir -p "$WSCOPY/.jj" "$WSCOPY/usr/bin" "$WSCOPY/.claude/hooks"
printf '%s\n' "$ROOT/.jj/repo" >"$WSCOPY/.jj/repo"
printf '%s\n' '{"scripts": {"dir": "elsewhere"}}' >"$WSCOPY/.claude/hooks/jj-gh-args.json"
cp "$SOURCE" "$WSCOPY/usr/bin/merge-queue"
for child in pr-ready cleanup-merged refresh-main; do
  printf '#!/usr/bin/env bash\nprintf "workspace-child %%s\\n" "$*" >>"$CALLS"\nexit 1\n' >"$WSCOPY/usr/bin/$child"
done
chmod +x "$WSCOPY/usr/bin"/*
pr 7 "0 $SHA1"
out=$(run_at "$WSCOPY/usr/bin/merge-queue" 7); code=$?
check "the root comes from the script's location: a workspace copy runs the main checkout's children" \
  '[[ $code -eq 0 ]] && calls | grep -q "^pr-ready " && calls | grep -q "^refresh-main" && ! calls | grep -q "^workspace-child"'
check "a workspace copy reads the main checkout's config and repo" \
  '[[ "$(merges)" == "gh pr merge 7 --repo o/root --squash --match-head-commit $SHA1" && "$out" != *"bad jj-gh-args config"* ]]'

reset
workspace Root-abc-7 "$ROOT" "$SHA1" "$SHA3"
workspace Root-unrelated "$ROOT" ""
pr 7 "3 $SHA1" "0 $SHA3"
out=$(run 7); code=$?
check "BEHIND: rebased in its own workspace onto the default branch" \
  'calls | grep -qF "jj -R $WSDIR/Root-abc-7 rebase -b bookmarks(exact:\"abc-7-thing\") -d remote_bookmarks(exact:\"main\", exact:\"origin\")"'
check "BEHIND: fetched first and pushed only the PR's bookmark" \
  'calls | grep -qF "jj -R $WSDIR/Root-abc-7 git fetch" && calls | grep -qF "jj -R $WSDIR/Root-abc-7 git push --bookmark exact:abc-7-thing"'
check "BEHIND: waits for CI after the push" 'calls | grep -qF "pr-ready -R o/root --interval 0 --wait 30 7"'
check "BEHIND: merged pinned to the rebased head" \
  '[[ $code -eq 0 && "$(merges)" == "gh pr merge 7 --repo o/root --squash --match-head-commit $SHA3" ]]'
check "other workspaces are not touched" '! calls | grep -q "Root-unrelated rebase\|Root-unrelated git"'

reset
pr 7 "3 $SHA1" "0 $SHA3"
out=$(FAKE_TRACKED=$SHA1 FAKE_TRACK_REBASED=$SHA3 run --wait 6 7); code=$?
check "no workspace: tracks the branch and makes one under the workspaces_dir" \
  'calls | grep -qF "jj -R $ROOT bookmark track exact:abc-7-thing --remote exact:origin" &&
   calls | grep -qF "jj -R $ROOT workspace add --revision bookmarks(exact:\"abc-7-thing\") $WSDIR/Root-merge-7"'
check "the new workspace is the one rebased, and --wait passes through" \
  '[[ $code -eq 0 ]] && calls | grep -qF "jj -R $WSDIR/Root-merge-7 rebase" && calls | grep -qF -- "--wait 6 7"'
check "the main checkout is never rebased or pushed" '! calls | grep -qE "jj -R $ROOT (rebase|git push|new|edit)"'

reset
pr 7 "3 $SHA1" "0 $SHA3"
out=$(FAKE_TRACKED=$SHA1 FAKE_TRACK_REBASED=$SHA3 FAKE_MAIN_REPO="$OTHER/.jj/repo" run 7); code=$?
check "a new workspace that is not the checkout's stops before any rebase" \
  '[[ $code -eq 2 && "$out" == *"is not a workspace of $ROOT"* ]] && untouched'

reset
pr 7 "0 $SHA1"
pr 8 "3 $SHA2"
pr 9 "0 $SHA3"
workspace Root-abc-8 "$ROOT" "$SHA2" "$SHA3"
printf '%s\n' "$SHA3" >"$JJS/Root-abc-8.conflicts"
out=$(run 7 8 9); code=$?
check "a conflicting rebase is undone and stops the queue, exit 2" \
  '[[ $code -eq 2 ]] && calls | grep -qF "jj -R $WSDIR/Root-abc-8 undo" && ! calls | grep -q "Root-abc-8 git push"'
check "the PRs after the stop are left" '[[ "$(merges)" != *" 8 "* && "$(merges)" != *" 9 "* && "$out" == *"Left:    #8 #9"* ]]'
check "the stop names the PR and the conflict" '[[ "$out" == *"Stopped: #8: rebasing abc-8-thing onto main conflicts"* ]]'
check "what merged before the stop still gets one refresh-main" '[[ "$(calls | grep -c ^refresh-main)" == 1 ]]'

reset
pr 7 "2 $SHA1"
pr 8 "0 $SHA2"
out=$(FAKE_REASON="it conflicts with main (DIRTY)" run 7 8); code=$?
check "NOT READY stops at once, nothing merged" '[[ $code -eq 2 && -z "$(merges)" && "$out" == *"Stopped: #7: NOT READY — it conflicts with main (DIRTY)"* ]]'
check "nothing merged: refresh-main not run" '! calls | grep -q ^refresh-main && [[ "$out" == *"Nothing merged"* ]]'

reset
workspace Root-abc-7 "$ROOT" "$SHA2"
pr 7 "3 $SHA1"
out=$(run 7); code=$?
check "a local bookmark that is not the PR's head stops before any rebase" \
  '[[ $code -eq 2 && "$out" == *"local bookmark abc-7-thing is at $SHA2, not the PR'"'"'s head $SHA1"* ]] && ! calls | grep -q " rebase "'

reset
workspace Root-abc-7 "$ROOT" "$SHA1"
workspace Root-abc-7b "$ROOT" "$SHA1"
pr 7 "3 $SHA1"
out=$(run 7); code=$?
check "two workspaces holding the branch stop the queue" '[[ $code -eq 2 && "$out" == *"several workspaces hold"* ]] && ! calls | grep -q " rebase "'

reset
workspace Root-abc-7 "$ROOT" "$SHA1"
IN="$ROOT/tmp" workspace ws-abc-7 "$ROOT" "$SHA1"
pr 7 "3 $SHA1"
out=$(run 7); code=$?
check "a holder in the workspaces_dir and one in tmp/ws-* stop the queue" \
  '[[ $code -eq 2 && "$out" == *"several workspaces hold abc-7-thing: $WSDIR/Root-abc-7 $ROOT/tmp/ws-abc-7"* ]] && untouched'

reset
config "$NO_WS_CONFIG"
IN="$ROOT/tmp" workspace ws-x "$ROOT" "$SHA1" "$SHA3"
pr 7 "3 $SHA1" "0 $SHA3"
out=$(run 7); code=$?
check "without workspaces_dir: an existing tmp/ws-* holding the branch is the one rebased" \
  '[[ $code -eq 0 && "$(merges)" == *"--match-head-commit $SHA3" ]] && calls | grep -qF "jj -R $ROOT/tmp/ws-x rebase"'

reset
config "$NO_WS_CONFIG"
pr 7 "3 $SHA1" "0 $SHA3"
out=$(FAKE_TRACKED=$SHA1 FAKE_TRACK_REBASED=$SHA3 run 7); code=$?
check "without workspaces_dir: none holds it, so tmp/ and tmp/ws-merge-<N> are made" \
  '[[ $code -eq 0 && -d "$ROOT/tmp" ]] &&
   calls | grep -qF "jj -R $ROOT workspace add --revision bookmarks(exact:\"abc-7-thing\") $ROOT/tmp/ws-merge-7" &&
   calls | grep -qF "jj -R $ROOT/tmp/ws-merge-7 rebase"'

reset
config "$NO_WS_CONFIG"
mkdir -p "$TMP/elsewhere"
ln -s "$TMP/elsewhere" "$ROOT/tmp"
pr 7 "3 $SHA1" "0 $SHA3"
out=$(FAKE_TRACKED=$SHA1 FAKE_TRACK_REBASED=$SHA3 run 7); code=$?
check "a symlinked tmp/ stops the PR, nothing merged" \
  '[[ $code -eq 2 && -z "$(merges)" && "$out" == *"$ROOT/tmp is a symlink"* ]] && ! calls | grep -q "workspace add" && untouched'
rm "$ROOT/tmp"

reset
config "$NO_WS_CONFIG"
mkdir -p "$ROOT/tmp"
ln -s "$TMP/nowhere" "$ROOT/tmp/ws-merge-7"
pr 7 "3 $SHA1" "0 $SHA3"
out=$(FAKE_TRACKED=$SHA1 FAKE_TRACK_REBASED=$SHA3 run 7); code=$?
check "a dangling symlink at tmp/ws-merge-<N> stops the PR, nothing rebased or merged" \
  '[[ $code -eq 2 && "$out" == *"$ROOT/tmp/ws-merge-7 exists but does not hold"* ]] && ! calls | grep -q "workspace add" && untouched'

reset
workspace Root-abc-7 "$ROOT" "$SHA1" "$SHA3"
pr 7 "3 $SHA1" "2 $SHA3"
out=$(run 7); code=$?
check "CI failing after the rebase stops, nothing merged" '[[ $code -eq 2 && -z "$(merges)" && "$out" == *"1 CI check(s) failing"* ]]'

reset
workspace Root-abc-7 "$ROOT" "$SHA1" "$SHA3"
pr 7 "3 $SHA1" "0 $SHA2"
out=$(run 7); code=$?
check "a head that moved after the push is not merged" '[[ $code -eq 2 && -z "$(merges)" && "$out" == *"head moved to $SHA2"* ]]'

reset
pr 7 "4 $SHA1" "4 $SHA1" "0 $SHA1"
out=$(run 7); code=$?
check "CI still running at the first read: waited out within --wait, then merged" \
  '[[ $code -eq 0 && "$(merges)" == *"--match-head-commit $SHA1" && "$out" == *"Waiting: 1 CI check(s) still running"* ]] &&
   [[ "$(calls | grep ^pr-ready)" == "pr-ready -R o/root --interval 0 --wait 30 7" ]]'

reset
pr 7 "4 $SHA1" "4 $SHA1"
pr 8 "0 $SHA2"
out=$(run --wait 1 7 8); code=$?
check "CI still running past --wait stops NOT READY, nothing merged" \
  '[[ $code -eq 2 && -z "$(merges)" && "$out" == *"Stopped: #7: NOT READY — 1 CI check(s) still running"* && "$out" == *"Left:    #7 #8"* ]]'

reset
workspace Root-abc-7 "$ROOT" "$SHA1" "$SHA3"
pr 7 "3 $SHA1" "0 $SHA3"
printf '%s\n' "$SHA1" "$SHA1" "$SHA3" >"$STATE/heads.7"
out=$(run 7); code=$?
check "a pushed head GitHub does not show yet is waited for, then merged" \
  '[[ $code -eq 0 && "$(merges)" == *"--match-head-commit $SHA3" && "$(grep -c "Waiting: GitHub shows head $SHA1, not the pushed $SHA3" <<<"$out")" == 2 ]]'
check "pr-ready runs again only once GitHub shows the pushed head" \
  '[[ "$(calls | grep -E "^(gh pr view|pr-ready)" | head -n 5 | cut -c1-8 | tr "\n" " ")" == "pr-ready gh pr vi gh pr vi gh pr vi pr-ready " ]]'

reset
workspace Root-abc-7 "$ROOT" "$SHA1" "$SHA3"
pr 7 "3 $SHA1" "0 $SHA3"
printf '%s\n' "$SHA1" >"$STATE/heads.7"
out=$(MERGE_QUEUE_HEAD_TRIES=3 run 7); code=$?
check "a pushed head GitHub never shows stops after the bounded poll, nothing merged" \
  '[[ $code -eq 2 && -z "$(merges)" && "$out" == *"Stopped: #7: GitHub still shows head $SHA1, not the pushed $SHA3"* ]] &&
   [[ "$(calls | grep -c "^gh pr view")" == 3 && "$(calls | grep -c ^pr-ready)" == 1 ]]'

reset
workspace Root-abc-7 "$ROOT" "$SHA1" "$SHA3"
: >"$JJS/Root-abc-7.signfail"
pr 7 "3 $SHA1" "0 $SHA3"
out=$(run 7); code=$?
check "a signing error is retried" '[[ $code -eq 0 && "$(calls | grep -c " rebase ")" == 2 && "$out" == *"retrying"* ]]'

reset
pr 7 "1 x"
jq -n --arg h "$SHA1" '{state: "open", draft: false, title: "ABC-7: Thing", mergeable_state: "clean",
  head: {sha: $h, ref: "abc-7-thing", repo: {full_name: "o/root"}}, base: {ref: "main", repo: {full_name: "o/root"}}}' >"$STATE/rest.7"
out=$(FAKE_GRAPHQL_DOWN=1 run 7); code=$?
check "GraphQL down: READY is read through REST" '[[ "$out" == *"READY #7 — READY through REST at $SHA1"* ]]'
check "GraphQL down: merged through REST, pinned to the head" \
  '[[ $code -eq 0 && "$(merges)" == *"gh api -X PUT repos/o/root/pulls/7/merge -f merge_method=squash -f sha=$SHA1" ]]'
rm "$STATE/merged.7"
out=$(FAKE_GRAPHQL_DOWN=1 FAKE_CHECKS=fail run 7); code=$?
check "GraphQL down: failing checks through REST stop" '[[ $code -eq 2 && -z "$(merges)" && "$out" == *"CI is failing"* ]]'
out=$(FAKE_GRAPHQL_DOWN=1 FAKE_CHECKS=pending run --wait 0 7); code=$?
check "GraphQL down: pending checks past --wait are NOT READY" '[[ $code -eq 2 && -z "$(merges)" && "$out" == *"CI pending"* ]]'
jq '.mergeable_state = "dirty"' "$STATE/rest.7" >"$STATE/rest.tmp" && mv "$STATE/rest.tmp" "$STATE/rest.7"
out=$(FAKE_GRAPHQL_DOWN=1 run 7); code=$?
check "GraphQL down: a conflict through REST stops" '[[ $code -eq 2 && -z "$(merges)" && "$out" == *"conflicts with main"* ]]'

reset
pr 7 "0 $SHA1"
out=$(FAKE_MERGE_RC=1 FAKE_PUT_RC=1 run 7); code=$?
check "a merge GitHub does not confirm stops, no cleanup" \
  '[[ $code -eq 2 && "$out" == *"does not show it merged at $SHA1"* ]] && ! calls | grep -q ^cleanup-merged'

reset
pr 7 "0 $SHA1"
out=$(FAKE_MAIN_RC=3 run 7); code=$?
check "refresh-main held back: exit 3 and the user's jj new line" "[[ \$code -eq 3 && \"\$out\" == *\"! jj -R /p new 'commit_id(abc)'\"* ]]"

reset
pr 7 "0 $SHA1"
out=$(FAKE_CLEANUP_RC=3 run 7); code=$?
check "what cleanup-merged keeps is reported, not fatal" '[[ $code -eq 0 && "$out" == *"Kept:    #7: /ws/x"* ]]'

reset
pr 5 "0 $SHA1"
out=$(run o/other#5); code=$?
check "a project's queue runs refresh-main -C on its checkout" \
  '[[ $code -eq 0 && "$(calls | grep ^refresh-main)" == "refresh-main -C $OTHER" ]]'

# config_fails NAME JSON MESSAGE: the queue exits 1 naming MESSAGE, before any write.
config_fails() {
  reset
  config "$2"
  want=$3
  pr 7 "0 $SHA1"
  out=$(run 7); code=$?
  check "$1" '[[ $code -eq 1 && "$out" == *"$want"* ]] && untouched'
}
config_fails "config: scripts.dir missing is an error" '{"workspaces_dir": "agents", "scripts": {}}' "scripts.dir is required"
config_fails "config: an absolute scripts.dir is an error" '{"scripts": {"dir": "/usr/bin"}}' "scripts.dir \"/usr/bin\" must be a relative path"
config_fails "config: scripts.dir with .. is an error" '{"scripts": {"dir": "usr/../bin"}}' "must be a relative path without empty, . or .. segments"
config_fails "config: workspaces_dir with / is an error" '{"workspaces_dir": "a/b", "scripts": {"dir": "usr/bin"}}' "workspaces_dir must be one folder name"
config_fails "config: a non-string workspaces_dir is an error" '{"workspaces_dir": 3, "scripts": {"dir": "usr/bin"}}' "workspaces_dir 3 must be a relative path"
config_fails "config: checkout_dirs not an array is an error" '{"scripts": {"dir": "usr/bin", "checkout_dirs": "repos"}}' "scripts.checkout_dirs must be an array of strings"
config_fails "config: malformed JSON is an error" '{"scripts": ' "not valid JSON"

reset
rm "$CONFIG"
pr 7 "0 $SHA1"
out=$(run 7); code=$?
check "config: a missing file is an error" '[[ $code -eq 1 && "$out" == *"the file is missing"* ]] && untouched'

reset
rm -rf "$WSDIR"
mkdir -p "$TMP/elsewhere"
ln -s "$TMP/elsewhere" "$WSDIR"
pr 7 "0 $SHA1"
out=$(run 7); code=$?
check "config: a symlinked workspaces_dir is an error" '[[ $code -eq 1 && "$out" == *"(workspaces_dir) is a symlink"* ]] && untouched'
rm "$WSDIR"

reset
mv "$BINDIR/pr-ready" "$TMP/pr-ready.aside"
pr 7 "0 $SHA1"
out=$(run 7); code=$?
check "a missing child dies before any write, naming it and its package" \
  '[[ $code -eq 1 && "$out" == *"$BINDIR/pr-ready is missing"*"render 3dm4n/pr-ready"* ]] && untouched'
mv "$TMP/pr-ready.aside" "$BINDIR/pr-ready"

reset
chmod -x "$BINDIR/cleanup-merged"
pr 7 "0 $SHA1"
out=$(run 7); code=$?
check "a non-executable child dies before any write" \
  '[[ $code -eq 1 && "$out" == *"$BINDIR/cleanup-merged is missing, a symlink or not executable"* ]] && untouched'
chmod +x "$BINDIR/cleanup-merged"

reset
mv "$BINDIR/refresh-main" "$TMP/refresh-main.real"
ln -s "$TMP/refresh-main.real" "$BINDIR/refresh-main"
pr 7 "0 $SHA1"
out=$(run 7); code=$?
check "a symlinked child dies before any write" '[[ $code -eq 1 && "$out" == *"$BINDIR/refresh-main is missing, a symlink"* ]] && untouched'
rm "$BINDIR/refresh-main"
mv "$TMP/refresh-main.real" "$BINDIR/refresh-main"

reset
ln -s "$ROOT/usr" "$ROOT/lnk"
config '{"workspaces_dir": "agents", "scripts": {"dir": "lnk/bin", "checkout_dirs": ["repos"]}}'
pr 7 "0 $SHA1"
out=$(run 7); code=$?
check "a symlinked scripts.dir dies before any write" '[[ $code -eq 1 && "$out" == *"$ROOT/lnk (in scripts.dir) is a symlink"* ]] && untouched'
rm "$ROOT/lnk"

reset
out=$(run 7 o/other#5); code=$?
check "one repo per queue" '[[ $code -eq 1 && "$out" == *"one repo per queue"* ]]'
out=$(run 7 '#7'); code=$?
check "a PR named twice is an error" '[[ $code -eq 1 && "$out" == *"named twice"* ]]'
out=$(run not-a-pr); code=$?
check "a bad reference is an error" '[[ $code -eq 1 && "$out" == *"not a PR reference"* ]]'
out=$(run); code=$?
check "no PR prints usage and fails" '[[ $code -eq 1 && "$out" == usage:* ]]'
out=$(run --help); code=$?
check "--help prints usage" '[[ $code -eq 0 && "$out" == usage:* ]]'

check "every merge is pinned to a head" \
  'grep -qE "^ *(if ! )?gh pr merge" "$SCRIPT" && ! grep -E "^ *(if ! )?gh pr merge|-X PUT" "$SCRIPT" | grep -qvE -- "--match-head-commit|sha=\\\$HEAD"'
check "never --admin, --auto, --delete-branch or another merge method" '! grep -qE -- "--admin|--auto|--delete-branch|--rebase|--merge\b|merge_method=(merge|rebase)" "$SCRIPT"'

((FAILURES == 0)) || { printf '%d failed\n' "$FAILURES" >&2; exit 1; }
printf 'all passed\n'
