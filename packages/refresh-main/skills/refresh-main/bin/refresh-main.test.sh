#!/usr/bin/env bash
# shellcheck disable=SC2034 # variables are read inside the check strings
# Tests for refresh-main with fake jj, git and main-protected.rb. No real repository.
set -uo pipefail

SCRIPT="$(cd "$(dirname "$0")" && pwd)/refresh-main.sh"
REAL_RUBY=$(command -v ruby) || { echo "ruby is required" >&2; exit 1; }
TMP=$(mktemp -d "${TMPDIR:-/tmp}/refresh-main-test.XXXXXX")
TMP=$(cd "$TMP" && pwd -P)
trap 'rm -rf "$TMP"' EXIT
FAILURES=0

ok() { printf 'ok - %s\n' "$1"; }
not_ok() { FAILURES=$((FAILURES + 1)); printf 'not ok - %s\n' "$1" >&2; }
check() { if eval "$2"; then ok "$1"; else not_ok "$1"; fi; }

FAKES="$TMP/fakes"
ROOT="$TMP/Root"
CALLS="$TMP/calls"
CONFIG="$ROOT/.claude/hooks/jj-gh-args.json"
GOOD_CONFIG='{"workspaces_dir": "agents", "scripts": {"dir": "usr/bin", "checkout_dirs": ["repos"]}}'
mkdir -p "$FAKES" "$ROOT/.jj/repo" "$ROOT/.git" "$ROOT/usr/bin" "$ROOT/.claude/hooks" \
  "$ROOT/.claude/skills/jj-gh-args/hooks" "$ROOT/repos/shop/.git" \
  "$ROOT/repos/mixed/.jj" "$ROOT/repos/mixed/.git" "$ROOT/repos/plain" "$ROOT/repos/jjp/.jj" \
  "$ROOT/agents/Root-x/.jj" "$ROOT/agents/broken/.jj"
cp "$SCRIPT" "$ROOT/usr/bin/refresh-main"
chmod +x "$ROOT/usr/bin/refresh-main"
printf '%s\n' "$GOOD_CONFIG" >"$CONFIG"
: >"$ROOT/.claude/skills/jj-gh-args/hooks/main-protected.rb"
printf '# comment\nVCS=git\n' >"$ROOT/.project-tooling"
printf 'VCS=jj\n' >"$ROOT/.project-tooling.local"
printf 'VCS="git"\n' >"$ROOT/repos/mixed/.project-tooling.local"
printf '%s\n' "$ROOT/.jj/repo" >"$ROOT/agents/Root-x/.jj/repo"

# jj: logs each call; `log -r trunk()|@|<rev>` print $FAKE_TRUNK, $FAKE_STATE, $FAKE_TIP.
# $FAKE_STALE_AT is @'s commit id at the working copy's operation (--at-op): a stale one.
cat >"$FAKES/jj" <<'FAKE'
#!/usr/bin/env bash
printf 'jj %s\n' "$*" >>"$CALLS"
[[ "$1" == -R ]] && shift 2
[[ "$1" == --ignore-working-copy ]] && shift
at_op=""
[[ "$1" == --at-op ]] && { at_op=$2; shift 2; }
case "$1" in
  git) [[ -z "${FAKE_FETCH_FAIL:-}" ]] || exit 1 ;;
  new) ;;
  debug) printf 'Type: "local"\nCurrent operation: OperationId("%s")\nCurrent tree: x\n' "${FAKE_WC_OP-0abc}" ;;
  log)
    shift
    while (($#)); do [[ "$1" == -r ]] && rev=$2; [[ "$1" == -T ]] && tpl=$2; shift; done
    if [[ -n "$at_op" && -n "${FAKE_STALE_AT:-}" ]]; then printf '%s' "$FAKE_STALE_AT"; exit 0; fi
    [[ "$tpl" == commit_id ]] && { printf '%s' "${FAKE_HEX-$(printf 'f%.0s' {1..40})}"; exit 0; }
    case "$rev" in
      'trunk()') printf '%s' "${FAKE_TRUNK-main@origin}" ;;
      @) printf '%s' "${FAKE_STATE:-wc000001 changed described unbookmarked old00001}" ;;
      *) printf 'tip00001 Merge the last PR' ;;
    esac
    ;;
  *) exit 2 ;;
esac
FAKE
# git: logs each call; $FAKE_ORIGIN_HEAD, $FAKE_DIRTY and $FAKE_PULL_FAIL steer it.
cat >"$FAKES/git" <<'FAKE'
#!/usr/bin/env bash
printf 'git %s\n' "$*" >>"$CALLS"
[[ "$1" == -C ]] && { dir=$2; shift 2; }
[[ "$*" == *--show-toplevel* ]] && { printf '%s\n' "${FAKE_TOPLEVEL:-$dir}"; exit 0; }
case "$1" in
  fetch | checkout) ;;
  symbolic-ref) [[ -n "${FAKE_ORIGIN_HEAD-origin/main}" ]] || exit 1; printf '%s\n' "${FAKE_ORIGIN_HEAD-origin/main}" ;;
  remote) printf '  HEAD branch: %s\n' "${FAKE_REMOTE_HEAD:-(unknown)}" ;;
  status) [[ -z "${FAKE_DIRTY:-}" ]] || printf ' M file\n' ;;
  rev-parse) printf 'feature\n' ;;
  log) printf 'tip00001 Merge the last PR\n' ;;
  pull) [[ -z "${FAKE_PULL_FAIL:-}" ]] || exit 1 ;;
  *) exit 2 ;;
esac
FAKE
# ruby: the config read (-rjson) goes to the real ruby; otherwise it stands in for
# main-protected.rb, with $FAKE_AT and $FAKE_NEW as its exit codes.
cat >"$FAKES/ruby" <<'FAKE'
#!/usr/bin/env bash
[[ " $* " == *" -rjson "* ]] && exec "$REAL_RUBY" "$@"
printf 'ruby %s\n' "$*" >>"$CALLS"
[[ -z "${RUBYOPT:-}" ]] || exit 9
case "$3" in
  check-at) echo "at says no"; exit "${FAKE_AT:-0}" ;;
  check-new) echo "new says no"; exit "${FAKE_NEW:-0}" ;;
esac
exit 2
FAKE
chmod +x "$FAKES/jj" "$FAKES/git" "$FAKES/ruby"
HEX=$(printf 'f%.0s' {1..40})
NEW="new commit_id($HEX)"

run() {
  : >"$CALLS"
  CALLS="$CALLS" REAL_RUBY="$REAL_RUBY" PATH="$FAKES:$PATH" "$ROOT/usr/bin/refresh-main" "$@" 2>&1
}
calls() { cat "$CALLS"; }

out=$(run); code=$?
check "jj: local VCS=jj overrides the committed git" '[[ "$out" == "$ROOT: jj, default branch main@origin"* ]]'
check "jj: fetches, then a new change on the default branch" \
  '[[ $code -eq 0 && "$(calls | grep -E "^jj .*(git fetch| new )")" == "jj -R $ROOT git fetch"$'"'"'\n'"'"'"jj -R $ROOT $NEW" ]]'
check "jj: the protected files are checked before the fetch and before the move" \
  '[[ "$(calls | grep -oE "check-at|git fetch|check-new [^ ]+ [0-9a-f]+|jj -R [^ ]+ new" | tr "\n" " ")" == "check-at git fetch check-new $ROOT $HEX jj -R $ROOT new " ]]'
check "jj: a described @ is kept and named" \
  '[[ "$out" == *"Moved: @ is a new empty change on main@origin: tip00001 Merge the last PR"* && "$out" == *"Previous @ kept: wc000001"* ]]'

out=$(FAKE_STATE="wc000001 changed undescribed bookmarked old00001" run); code=$?
check "jj: a bookmarked @ with changes moves on, merged or not" '[[ $code -eq 0 && "$(calls)" == *" $NEW"* ]]'

out=$(FAKE_STATE="wc000001 changed undescribed unbookmarked old00001" run); code=$?
check "jj: changes with no description and no bookmark hold back, fetch only" \
  '[[ $code -eq 3 && "$out" == *"Held back: @ (wc000001)"* && "$(calls)" == *"git fetch"* && "$(calls)" != *" new "* ]]'

out=$(FAKE_STATE="wc000001 empty undescribed unbookmarked old00001" run); code=$?
check "jj: an empty @ elsewhere is left behind silently" \
  '[[ $code -eq 0 && "$(calls)" == *" $NEW"* && "$out" != *"Previous @"* ]]'

out=$(FAKE_STATE="wc000001 empty undescribed unbookmarked tip00001" run); code=$?
check "jj: an empty @ on the tip is up to date, no new change" \
  '[[ $code -eq 0 && "$out" == *"Up to date: @ is an empty change on main@origin"* && "$(calls)" != *" new "* ]]'

out=$(FAKE_TRUNK="" run); code=$?
check "jj: no default branch is an error" '[[ $code -eq 1 && "$out" == *"no default branch"* && "$(calls)" != *" new "* ]]'

out=$(FAKE_FETCH_FAIL=1 run); code=$?
check "jj: a failed fetch stops before anything moves" '[[ $code -eq 1 && "$out" == *"jj git fetch failed"* && "$(calls)" != *" new "* ]]'

out=$(cd "$ROOT/agents/Root-x" && run -C .); code=$?
check "a jj workspace stands for its main checkout" '[[ $code -eq 0 && "$(calls)" == *"jj -R $ROOT $NEW"* ]]'

out=$(FAKE_AT=1 run); code=$?
check "jj: protected files on disk unlike @ hold back before the fetch" \
  '[[ $code -eq 3 && "$out" == *"at says no"* && "$(calls)" != *"git fetch"* && "$(calls)" != *" new "* ]]'

STALE=$(printf 'e%.0s' {1..40})
out=$(FAKE_STALE_AT=$STALE run); code=$?
check "jj: a stale working copy holds back first, with the user's update-stale line" \
  '[[ $code -eq 3 && "$out" == *"working copy is stale"* && "$out" == *"! jj -R $ROOT workspace update-stale"* ]] &&
   [[ "$(calls)" != *"git fetch"* && "$(calls)" != *" new "* && "$(calls)" != *ruby* && "$(calls)" != *update-stale* ]]'
check "jj: the stale probe reads the working copy's operation without snapshotting" \
  '[[ "$(calls | grep -c -- "--ignore-working-copy")" == "$(calls | grep -c ^jj)" ]] &&
   calls | grep -qF "jj -R $ROOT --ignore-working-copy --at-op 0abc log --no-graph -r @ -T commit_id"'

out=$(FAKE_STALE_AT=$STALE run -C "$ROOT/repos/jjp"); code=$?
check "jj: a stale project checkout holds back with its update-stale line" \
  '[[ $code -eq 3 && "$out" == *"! jj -R $ROOT/repos/jjp workspace update-stale"* && "$(calls)" != *"git fetch"* ]]'

out=$(FAKE_STALE_AT=$STALE FAKE_WC_OP="" run); code=$?
check "jj: an unreadable working-copy operation is not taken as stale" '[[ $code -eq 0 && "$(calls)" == *" $NEW"* ]]'

out=$(FAKE_NEW=1 run); code=$?
check "jj: trunk changing protected files holds back with the user's command" \
  '[[ $code -eq 3 && "$out" == *"new says no"* && "$out" == *"! jj -R $ROOT new '"'"'commit_id($HEX)'"'"'"* && "$(calls)" != *"jj -R $ROOT new"* ]]'

out=$(FAKE_NEW=2 run); code=$?
check "jj: a failing check holds back too" '[[ $code -eq 3 && "$(calls)" != *"jj -R $ROOT new"* ]]'

out=$(RUBYOPT=-rbad run); code=$?
check "jj: RUBYOPT does not reach the check" '[[ $code -eq 0 && "$(calls)" == *" $NEW"* ]]'

out=$(FAKE_HEX=main run); code=$?
check "jj: a branch that resolves to no commit id is an error" '[[ $code -eq 1 && "$(calls)" != *"jj -R $ROOT new"* ]]'

printf 'VCS=git\n' >"$ROOT/.project-tooling.local"
out=$(run); code=$?
check "jj: VCS=git in the own checkout's local tooling still moves it through jj and the check" \
  '[[ $code -eq 0 && "$(calls)" == *"check-new"* && "$(calls)" == *"jj -R $ROOT $NEW"* && "$(calls)" != git\ * ]]'
printf 'VCS=jj\n' >"$ROOT/.project-tooling.local"

out=$(FAKE_TOPLEVEL="$ROOT" run -C "$ROOT/repos/shop"); code=$?
check "git: a folder whose git toplevel is another checkout is refused" \
  '[[ $code -eq 1 && "$out" == *"not its own git checkout"* && "$(calls)" != *fetch* ]]'

mkdir -p "$ROOT/.claude/.jj" "$ROOT/repos/jjp/sub/.jj"
out=$(run -C "$ROOT/.claude"); code=$?
check "a planted checkout in a protected folder is refused" \
  '[[ $code -eq 1 && "$out" == *"neither this checkout"* && -z "$(calls)" ]]'
out=$(run -C "$ROOT/repos/jjp/sub"); code=$?
check "a checkout deeper than a checkout_dirs folder is refused" '[[ $code -eq 1 && "$out" == *"neither this checkout"* ]]'

out=$(FAKE_AT=1 FAKE_NEW=1 run -C "$ROOT/repos/jjp"); code=$?
check "jj: a project checkout moves without the own checkout's check" \
  '[[ $code -eq 0 && "$(calls)" != *ruby* && "$(calls)" == *"jj -R $ROOT/repos/jjp $NEW"* ]]'

out=$(run -C "$ROOT/agents/broken"); code=$?
check "a folder under the workspaces_dir that is no workspace is refused" '[[ $code -eq 1 && "$out" == *"agent workspace"* && -z "$(calls)" ]]'

out=$(run -C "$ROOT/repos/plain"); code=$?
check "a folder that is no checkout is refused" '[[ $code -eq 1 && "$out" == *"not a checkout root"* && -z "$(calls)" ]]'

out=$(run -C "$ROOT/nope"); code=$?
check "a missing folder is an error" '[[ $code -eq 1 && "$out" == *"no such folder"* ]]'

out=$(run -C "$ROOT/repos/shop"); code=$?
SHOP="$ROOT/repos/shop"
check "git: no tooling and no .jj means git; fetch, checkout, pull --ff-only" \
  '[[ $code -eq 0 && "$(calls | grep -E "fetch|checkout|pull")" == "git -C $SHOP fetch origin"$'"'"'\n'"'"'"git -C $SHOP checkout main"$'"'"'\n'"'"'"git -C $SHOP pull --ff-only origin main" ]]'
check "git: the summary names the branch and tip" '[[ "$out" == *"git, default branch main"* && "$out" == *"Moved: on main: tip00001"* ]]'

out=$(run -C "$ROOT/repos/mixed"); code=$?
check "git: a quoted VCS in the local tooling wins over .jj" '[[ $code -eq 0 && "$(calls)" == git\ * && "$(calls)" != *jj* ]]'

out=$(FAKE_DIRTY=1 run -C "$SHOP"); code=$?
check "git: uncommitted changes hold back, fetch only" \
  '[[ $code -eq 3 && "$out" == *"Held back: uncommitted changes on feature"* && "$(calls)" == *"fetch origin"* && "$(calls)" != *checkout* ]]'

out=$(FAKE_PULL_FAIL=1 run -C "$SHOP"); code=$?
check "git: a diverged branch is an error" '[[ $code -eq 1 && "$out" == *"has diverged"* ]]'

out=$(FAKE_ORIGIN_HEAD="" FAKE_REMOTE_HEAD=trunk run -C "$SHOP"); code=$?
check "git: falls back to the remote's HEAD branch" '[[ $code -eq 0 && "$(calls)" == *"checkout trunk"* ]]'

out=$(FAKE_ORIGIN_HEAD="" run -C "$SHOP"); code=$?
check "git: no default branch is an error" '[[ $code -eq 1 && "$out" == *"no default branch"* && "$(calls)" != *checkout* ]]'

check "no git or jj call forces, resets or abandons" \
  '! grep -E "(git|jj) -[CR] " "$SCRIPT" | grep -qE -- "( -f|--force| reset| abandon)( |$)"'

out=$(run extra); code=$?
check "an unknown argument prints usage and fails" '[[ $code -eq 1 && "$out" == usage:* ]]'
out=$(run -C); code=$?
check "-C without a folder fails" '[[ $code -eq 1 && "$out" == usage:* ]]'
out=$(run --help); code=$?
check "--help prints usage" '[[ $code -eq 0 && "$out" == usage:* ]]'

out=$(run); code=$?
check "jj: the protected check runs the jj-gh-args skill's main-protected.rb" \
  '[[ $code -eq 0 && "$(calls)" == *"$ROOT/.claude/skills/jj-gh-args/hooks/main-protected.rb check-at "* &&
     "$(calls)" == *"$ROOT/.claude/skills/jj-gh-args/hooks/main-protected.rb check-new "* ]]'

# The root comes from where the script lives.
COPY="$ROOT/agents/Root-x"
mkdir -p "$COPY/usr/bin" "$COPY/.claude/hooks"
cp "$SCRIPT" "$COPY/usr/bin/refresh-main"
chmod +x "$COPY/usr/bin/refresh-main"
printf '{"scripts": {"checkout_dirs": [".."]}}\n' >"$COPY/.claude/hooks/jj-gh-args.json"
: >"$CALLS"
out=$(CALLS="$CALLS" REAL_RUBY="$REAL_RUBY" PATH="$FAKES:$PATH" "$COPY/usr/bin/refresh-main" 2>&1); code=$?
check "a copy in a jj workspace acts on the main checkout, with the main checkout's config and helper" \
  '[[ $code -eq 0 && "$(calls)" == *"jj -R $ROOT $NEW"* && "$(calls)" == *"$ROOT/.claude/skills/jj-gh-args/hooks/main-protected.rb check-at"* ]]'
rm -rf "${COPY:?}/usr" "${COPY:?}/.claude"

mkdir -p "$TMP/Other/.jj/repo"
out=$(REPO_ROOT="$TMP/Other" CHECKOUT_ROOT="$TMP/Other" run); code=$?
check "no env variable moves the root" '[[ $code -eq 0 && "$(calls)" == *"jj -R $ROOT $NEW"* && "$(calls)" != *Other* ]]'

mv "$ROOT/.claude/skills/jj-gh-args/hooks/main-protected.rb" "$TMP/main-protected.rb"
out=$(run); code=$?
check "a missing main-protected.rb on the own checkout dies and moves nothing" \
  '[[ $code -eq 1 && "$out" == *"3dm4n/jj-gh-args"* && "$(calls)" != *"git fetch"* && "$(calls)" != *" new "* ]]'
out=$(run -C "$ROOT/repos/jjp"); code=$?
check "a missing main-protected.rb does not stop a project checkout" '[[ $code -eq 0 && "$(calls)" == *"jj -R $ROOT/repos/jjp $NEW"* ]]'
mv "$TMP/main-protected.rb" "$ROOT/.claude/skills/jj-gh-args/hooks/main-protected.rb"

# config_case NAME JSON PATTERN: the config fails with PATTERN and nothing runs.
config_case() {
  pattern=$3
  printf '%s\n' "$2" >"$CONFIG"
  out=$(run); code=$?
  check "config: $1 is an error" '[[ $code -eq 1 && "$out" == *"$pattern"* && -z "$(calls)" ]]'
}
config_case "malformed JSON" '{"workspaces_dir": ' "not valid JSON"
config_case "a top level that is no object" '[]' "must be a JSON object"
config_case "a .. workspaces_dir" '{"workspaces_dir": ".."}' "without empty, . or .. segments"
config_case "an absolute workspaces_dir" '{"workspaces_dir": "/tmp"}' "without empty, . or .. segments"
config_case "a nested workspaces_dir" '{"workspaces_dir": "a/b"}' "one folder name"
config_case "a non-string workspaces_dir" '{"workspaces_dir": 3}' "without empty, . or .. segments"
config_case "a scripts that is no object" '{"scripts": []}' "scripts must be an object"
config_case "a checkout_dirs that is no array" '{"scripts": {"checkout_dirs": "repos"}}' "must be an array of strings"
config_case "a non-string checkout_dirs entry" '{"scripts": {"checkout_dirs": [1]}}' "must be an array of strings"
config_case "a .. checkout_dirs entry" '{"scripts": {"checkout_dirs": ["a/../b"]}}' "without empty, . or .. segments"
config_case "an absolute checkout_dirs entry" '{"scripts": {"checkout_dirs": ["/srv"]}}' "without empty, . or .. segments"
config_case "an empty checkout_dirs segment" '{"scripts": {"checkout_dirs": ["a//b"]}}' "without empty, . or .. segments"

rm -f "$CONFIG"
out=$(run); code=$?
check "config: a missing file is an error" '[[ $code -eq 1 && "$out" == *"the file is missing"* && -z "$(calls)" ]]'

printf '%s\n' "$GOOD_CONFIG" >"$CONFIG"
mv "$ROOT/agents" "$TMP/agents"
ln -s "$TMP/agents" "$ROOT/agents"
out=$(run); code=$?
check "config: a symlinked workspaces_dir is an error" '[[ $code -eq 1 && "$out" == *"is a symlink"* && -z "$(calls)" ]]'
rm "$ROOT/agents"
mv "$TMP/agents" "$ROOT/agents"

printf '{"unknown": true}\n' >"$CONFIG"
out=$(run); code=$?
check "config: no workspaces_dir and unknown keys still move the own checkout" '[[ $code -eq 0 && "$(calls)" == *"jj -R $ROOT $NEW"* ]]'
out=$(run -C "$ROOT/repos/jjp"); code=$?
check "config: no checkout_dirs refuses any -C but the own root" '[[ $code -eq 1 && "$out" == *"neither this checkout"* && -z "$(calls)" ]]'
out=$(run -C "$ROOT"); code=$?
check "config: -C on the own root is allowed without checkout_dirs" '[[ $code -eq 0 && "$(calls)" == *"jj -R $ROOT $NEW"* ]]'
printf '%s\n' "$GOOD_CONFIG" >"$CONFIG"

((FAILURES == 0)) || { printf '%d failed\n' "$FAILURES" >&2; exit 1; }
printf 'all passed\n'
