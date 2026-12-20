#!/usr/bin/env bash
# Squash-merges the named pull requests in order, then updates the main checkout once.
# Usage: see usage().
set -euo pipefail

PROG=merge-queue

usage() {
  cat <<'USAGE'
usage: merge-queue [-R owner/repo] [--wait MINUTES] [--interval SECONDS] <PR>...

Each <PR> is N, owner/repo#N or a github.com PR URL, all in one repo. A bare
N is in -R, else $GH_REPO, else the repo of this checkout (the one the
script lives in). Only the PRs named here are ever merged, in the order given.

pr-ready, cleanup-merged and refresh-main run from the scripts.dir of
.claude/hooks/jj-gh-args.json in this checkout, never from a workspace copy.

For each PR in turn:

  1. pr-ready --wait MINUTES (default 30) gives the verdict, after waiting
     out CI that is still running or has not started.
  2. BEHIND: rebase its bookmark onto the default branch in its jj workspace
     (the workspaces_dir of jj-gh-args.json, or the checkout's tmp/ws-*;
     made when there is none), push, wait until GitHub shows the pushed head
     (every 5 s, at most 2 minutes), then wait for CI with pr-ready --wait
     MINUTES.
  3. READY: gh pr merge --squash --match-head-commit <the head pr-ready
     checked>, confirmed MERGED from GitHub.
  4. cleanup-merged; what it keeps is reported, not forced.

It stops at the first PR that is NOT READY (failing CI, a conflict, draft,
stacked, BLOCKED, ...), whose rebase conflicts, whose local bookmark is not
the PR's head, or that does not merge, names it and leaves the rest. When
GitHub's GraphQL API fails, it reads the PR and merges through REST, still
pinned to the head SHA.

After the queue, if anything merged, refresh-main runs once for the repo's
checkout and its output is shown, including the jj new line the user runs
when protected files change.

Exit codes: 0 all merged, 1 error, 2 stopped at a PR, 3 all merged but the
main checkout was held back.
USAGE
}

CLEANUP_PATHS=()

die() {
  printf '%s: %s\n' "$PROG" "$*" >&2
  exit 1
}

cleanup() {
  local path
  for path in ${CLEANUP_PATHS[@]+"${CLEANUP_PATHS[@]}"}; do
    rm -rf "$path"
  done
}
trap cleanup EXIT

cleanup_add() { CLEANUP_PATHS+=("$1"); }

# The physical path of a folder, or the path unchanged when it does not exist.
resolve_dir() {
  (cd "$1" 2>/dev/null && pwd -P) || printf '%s\n' "$1"
}

# The main checkout a jj workspace or git worktree belongs to, else the folder itself.
main_checkout() {
  local root target folder common
  root=$(resolve_dir "$1")
  if [[ -f "$root/.jj/repo" ]]; then
    target=$(<"$root/.jj/repo")
    [[ "$target" == /* ]] || target="$root/.jj/$target"
    resolve_dir "$(dirname "$(dirname "$target")")"
    return
  fi
  if [[ -f "$root/.git" ]]; then
    target=$(sed -n 's/^gitdir:[[:space:]]*//p' "$root/.git")
    if folder=$(cd "$root" 2>/dev/null && cd "$target" 2>/dev/null && pwd -P) &&
      [[ -f "$folder/commondir" ]] &&
      common=$(cd "$folder" && cd "$(<commondir)" 2>/dev/null && pwd -P); then
      dirname "$common"
      return
    fi
  fi
  printf '%s\n' "$root"
}

# The main checkout of the nearest folder above the script that holds .jj or .git.
own_root() {
  local dir=$1
  while [[ "$dir" != / ]]; do
    if [[ -e "$dir/.jj" || -e "$dir/.git" ]]; then
      main_checkout "$dir"
      return
    fi
    dir=$(dirname "$dir")
  done
  die "no checkout holds $1"
}

# Sets PR_REPO and PR_NUM from N, #N, owner/repo#N or a github.com PR URL.
# A bare number takes the repo in $2.
pr_parse() {
  local ref=$1 default_repo=${2:-}
  PR_REPO=""
  PR_NUM=""
  if [[ "$ref" =~ ^#?([0-9]+)$ ]]; then
    PR_REPO=$default_repo
    PR_NUM=${BASH_REMATCH[1]}
  elif [[ "$ref" =~ ^([A-Za-z0-9._-]+/[A-Za-z0-9._-]+)#([0-9]+)$ ]]; then
    PR_REPO=${BASH_REMATCH[1]}
    PR_NUM=${BASH_REMATCH[2]}
  elif [[ "$ref" =~ ^https://github\.com/([A-Za-z0-9._-]+/[A-Za-z0-9._-]+)/pull/([0-9]+)([/?#].*)?$ ]]; then
    PR_REPO=${BASH_REMATCH[1]}
    PR_NUM=${BASH_REMATCH[2]}
  else
    return 1
  fi
  [[ -n "$PR_REPO" ]]
}

# owner/repo of a checkout. gh runs in the main checkout: a jj workspace has no .git.
repo_of_checkout() {
  local dir
  dir=$(main_checkout "$1")
  (cd "$dir" && gh repo view --json nameWithOwner --jq .nameWithOwner)
}

# owner/repo from a remote URL (ssh or https), lower-cased.
repo_of_url() {
  local url=${1%.git}
  url=${url%/}
  [[ "$url" =~ [:/]([^/:]+/[^/:]+)$ ]] || return 1
  printf '%s\n' "${BASH_REMATCH[1],,}"
}

# This checkout, or the folder directly under one of its checkout_dirs, whose origin is a repo.
checkout_of_repo() {
  local want=${1,,} dir url d candidates=("$ROOT")
  for d in ${CHECKOUT_DIRS[@]+"${CHECKOUT_DIRS[@]}"}; do
    candidates+=("$ROOT/$d"/*/)
  done
  for dir in "${candidates[@]}"; do
    dir=${dir%/}
    [[ -e "$dir/.git" ]] || continue
    url=$(git -C "$dir" remote get-url origin 2>/dev/null) || continue
    if [[ "$(repo_of_url "$url" || true)" == "$want" ]]; then
      printf '%s\n' "$dir"
      return 0
    fi
  done
  return 1
}

BIN=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
ROOT=$(own_root "$BIN") || exit 1
SIGN_WAIT=${MERGE_QUEUE_SIGN_WAIT:-60}
HEAD_POLL=${MERGE_QUEUE_HEAD_POLL:-5}
HEAD_TRIES=${MERGE_QUEUE_HEAD_TRIES:-24}

# Prints `scripts_dir X`, `workspaces_dir X` and `checkout_dir X` lines; any bad value fails.
CONFIG_RB='
path = ARGV[0]
begin
  text = File.read(path, encoding: "UTF-8")
  abort "#{path}: not valid UTF-8" unless text.valid_encoding?
  data = JSON.parse(text)
rescue Errno::ENOENT
  abort "#{path}: the file is missing"
rescue JSON::ParserError
  abort "#{path}: not valid JSON"
rescue SystemCallError, IOError => e
  abort "#{path}: cannot be read (#{e.message})"
end
abort "#{path}: the top level must be a JSON object" unless data.is_a?(Hash)
rel = lambda do |v, what|
  ok = v.is_a?(String) && !v.empty? && !v.match?(/[[:cntrl:]]/) && !v.start_with?("/") &&
       v.split("/", -1).none? { |s| s.empty? || s == "." || s == ".." }
  abort "#{path}: #{what} #{v.inspect} must be a relative path without empty, . or .. segments" unless ok
  v
end
scripts = data.fetch("scripts", {})
abort "#{path}: scripts must be an object" unless scripts.is_a?(Hash)
abort "#{path}: scripts.dir is required" unless scripts.key?("dir")
puts "scripts_dir #{rel.call(scripts["dir"], "scripts.dir")}"
if data.key?("workspaces_dir")
  w = rel.call(data["workspaces_dir"], "workspaces_dir")
  abort "#{path}: workspaces_dir must be one folder name" if w.include?("/")
  puts "workspaces_dir #{w}"
end
dirs = scripts.fetch("checkout_dirs", [])
abort "#{path}: scripts.checkout_dirs must be an array of strings" unless dirs.is_a?(Array) && dirs.all?(String)
dirs.each { |d| puts "checkout_dir #{rel.call(d, "scripts.checkout_dirs entry")}" }
'

SCRIPTS_DIR=""
WORKSPACES_DIR=""
CHECKOUT_DIRS=()

# Runs outside the sandbox and picks the scripts it runs, so the config comes from the
# main checkout only and is checked here.
read_config() {
  local out line
  command -v ruby >/dev/null || die "ruby is required"
  out=$(env -u RUBYOPT -u RUBYLIB ruby --disable-gems -rjson -e "$CONFIG_RB" "$ROOT/.claude/hooks/jj-gh-args.json" 2>&1) ||
    die "bad jj-gh-args config: $out"
  while IFS= read -r line; do
    case "$line" in
      "scripts_dir "*) SCRIPTS_DIR=${line#scripts_dir } ;;
      "workspaces_dir "*) WORKSPACES_DIR=${line#workspaces_dir } ;;
      "checkout_dir "*) CHECKOUT_DIRS+=("${line#checkout_dir }") ;;
    esac
  done <<<"$out"
  [[ -n "$SCRIPTS_DIR" ]] || die "bad jj-gh-args config: no scripts.dir"
  if [[ -n "$WORKSPACES_DIR" && -L "$ROOT/$WORKSPACES_DIR" ]]; then
    die "$ROOT/$WORKSPACES_DIR (workspaces_dir) is a symlink; refusing"
  fi
}

# Sets CHILDREN to the main checkout's scripts.dir, after checking each child script there.
check_children() {
  local path=$ROOT seg name package
  local -a segs
  IFS=/ read -ra segs <<<"$SCRIPTS_DIR"
  for seg in "${segs[@]}"; do
    path="$path/$seg"
    [[ ! -L "$path" ]] || die "$path (in scripts.dir) is a symlink; refusing"
  done
  CHILDREN=$path
  for name in pr-ready cleanup-merged refresh-main; do
    package="3dm4n/$name"
    [[ -f "$CHILDREN/$name" && ! -L "$CHILDREN/$name" && -x "$CHILDREN/$name" ]] ||
      die "$CHILDREN/$name is missing, a symlink or not executable: render $package to $SCRIPTS_DIR/$name and chmod +x it"
  done
}

wait_min=30
interval=20
repo=${GH_REPO:-}
refs=()

while (($#)); do
  case "$1" in
    -R | --repo)
      [[ $# -ge 2 && -n "$2" ]] || { usage >&2; exit 1; }
      repo=$2; shift 2 ;;
    --wait)
      [[ "${2:-}" =~ ^[0-9]+$ ]] || die "--wait takes whole minutes"
      wait_min=$2; shift 2 ;;
    --interval)
      [[ "${2:-}" =~ ^[0-9]+$ ]] || die "--interval takes whole seconds"
      interval=$2; shift 2 ;;
    -h | --help) usage; exit 0 ;;
    -*) usage >&2; exit 1 ;;
    *) refs+=("$1"); shift ;;
  esac
done
((${#refs[@]})) || { usage >&2; exit 1; }
command -v jq >/dev/null || die "jq is required"
read_config
check_children

needs_default=0
for ref in "${refs[@]}"; do [[ ! "$ref" =~ ^#?[0-9]+$ ]] || needs_default=1; done
if [[ -z "$repo" ]] && ((needs_default)); then
  repo=$(repo_of_checkout "$ROOT") || die "cannot tell the repo of $ROOT; pass -R owner/repo"
fi

REPO=""
NUMS=()
for ref in "${refs[@]}"; do
  pr_parse "$ref" "$repo" || die "not a PR reference: $ref"
  [[ -z "$REPO" || "${PR_REPO,,}" == "${REPO,,}" ]] || die "one repo per queue: $ref is not in $REPO"
  REPO=$PR_REPO
  for n in ${NUMS[@]+"${NUMS[@]}"}; do [[ "$n" != "$PR_NUM" ]] || die "#$PR_NUM is named twice"; done
  NUMS+=("$PR_NUM")
done

DEFAULT_BRANCH=$(gh api "repos/$REPO" --jq .default_branch) || die "cannot read the default branch of $REPO"
[[ "$DEFAULT_BRANCH" =~ ^[A-Za-z0-9._/-]+$ ]] || die "unexpected default branch: $DEFAULT_BRANCH"
CHECKOUT=$(checkout_of_repo "$REPO" || true)
[[ -z "$CHECKOUT" ]] || CHECKOUT=$(main_checkout "$CHECKOUT")
TRUNK="remote_bookmarks(exact:\"$DEFAULT_BRANCH\", exact:\"origin\")"

OUT=$(mktemp)
cleanup_add "$OUT"
MERGED=()
KEPT=()
TICKETS=()
STOPPED=""

stop() {
  STOPPED="#$NUM: $*"
  printf 'Stopped at #%s: %s\n' "$NUM" "$*"
}

# Sets VERDICT (READY, BEHIND, NOT READY or ERROR), HEAD, BRANCH, TITLE and REASON.
verdict() {
  local code=0 line
  "$CHILDREN/pr-ready" -R "$REPO" --interval "$interval" "$@" "$NUM" >"$OUT" 2>&1 || code=$?
  cat "$OUT"
  HEAD="" BRANCH="" TITLE="" REASON=$(tail -n 1 "$OUT")
  while IFS= read -r line; do
    if [[ "$line" =~ ^Head:\ +([0-9a-f]{40})\ \((.+)\ -\>\ (.+)\)$ ]]; then
      HEAD=${BASH_REMATCH[1]}
      BRANCH=${BASH_REMATCH[2]}
    elif [[ "$line" =~ ^PR\ \#[0-9]+\ \([^\)]*\):\ (.*)$ ]]; then
      TITLE=${BASH_REMATCH[1]}
    fi
  done <"$OUT"
  case "$code" in
    0)
      [[ -n "$HEAD" && "$REASON" == "READY — #$NUM can merge at $HEAD" ]] || { VERDICT=ERROR; return; }
      VERDICT=READY ;;
    2) VERDICT="NOT READY" ;;
    3) VERDICT=BEHIND ;;
    *)
      printf 'pr-ready failed; reading #%s through the REST API\n' "$NUM"
      rest_verdict "$@" ;;
  esac
}

# The REST read of the same verdict, for when GraphQL fails.
rest_verdict() {
  local waiting=0 deadline=$(($(date +%s) + 60)) pr fields state draft base ms cross checks behind
  if [[ "${1:-}" == --wait ]]; then
    waiting=1
    deadline=$(($(date +%s) + ${2:-0} * 60))
  fi
  while :; do
    VERDICT=ERROR REASON="cannot read #$NUM through REST either"
    pr=$(gh api "repos/$REPO/pulls/$NUM") || return 0
    fields=$(jq -r '[.state, (.draft | tostring), .head.sha, .head.ref, .base.ref, (.mergeable_state // "unknown"),
      ((.head.repo.full_name // "") != .base.repo.full_name | tostring)] | join(" ")' <<<"$pr") || return 0
    read -r state draft HEAD BRANCH base ms cross <<<"$fields"
    TITLE=$(jq -r .title <<<"$pr")
    [[ "$HEAD" =~ ^[0-9a-f]{40}$ ]] || return 0
    VERDICT="NOT READY"
    if [[ "$state" != open ]]; then REASON="the PR is $state"; break; fi
    if [[ "$draft" == true ]]; then REASON="it is a draft"; break; fi
    if [[ "$base" != "$DEFAULT_BRANCH" ]]; then REASON="it is stacked on $base"; break; fi
    if [[ "$cross" == true ]]; then REASON="its branch is in a fork"; break; fi
    checks=$(gh api "repos/$REPO/commits/$HEAD/check-runs?per_page=100" --jq \
      'if .total_count == 0 then "none"
       elif any(.check_runs[]; .status != "completed") then "pending"
       elif all(.check_runs[]; .conclusion | IN("success", "neutral", "skipped")) then "pass"
       else "fail" end') || return 0
    case "$ms" in
      dirty) REASON="it conflicts with $DEFAULT_BRANCH (dirty)"; break ;;
      blocked) REASON="BLOCKED: a required check or approval is missing"; break ;;
    esac
    if [[ "$checks" == fail ]]; then REASON="CI is failing at $HEAD"; break; fi
    behind=$(gh api "repos/$REPO/compare/$DEFAULT_BRANCH...$HEAD" --jq .behind_by) || return 0
    if [[ "$behind" =~ ^[1-9][0-9]*$ ]]; then
      VERDICT=BEHIND REASON="$behind commit(s) behind $DEFAULT_BRANCH"
      break
    fi
    if [[ "$checks" == pass && "$ms" =~ ^(clean|has_hooks)$ ]]; then
      VERDICT=READY REASON="READY through REST at $HEAD"
      break
    fi
    REASON="CI $checks, merge state $ms"
    # Without --wait only an uncomputed merge state is re-read, as pr-ready does.
    [[ $waiting == 1 || ("$checks" == pass && "$ms" == unknown) ]] || break
    (($(date +%s) < deadline)) || break
    printf 'Waiting (REST): %s\n' "$REASON"
    sleep "$interval"
  done
  printf '%s %s — %s\n' "$VERDICT" "#$NUM" "$REASON"
}

# Runs a command; on a signing or SSH-agent error waits and retries, at most 3 tries.
retry_signing() {
  local try code
  for try in 1 2 3; do
    code=0
    "$@" >"$OUT" 2>&1 || code=$?
    cat "$OUT"
    ((code)) || return 0
    grep -qiE 'sign|1password|agent|ssh' "$OUT" && ((try < 3)) || return "$code"
    printf 'Signing or SSH-agent error; retrying in %ss\n' "$SIGN_WAIT"
    sleep "$SIGN_WAIT"
  done
}

jj_ids() { jj -R "$1" --ignore-working-copy log --no-graph -r "$2" -T 'commit_id ++ "\n"'; }

# A folder directly in PARENT that is a jj workspace of the checkout: true or false.
own_workspace() {
  local ws=$1 parent=$2
  [[ "$(dirname "$ws")" == "$(resolve_dir "$parent")" ]] || return 1
  [[ -e "$ws/.jj/repo" && "$(main_checkout "$ws")" == "$CHECKOUT" ]]
}

# Adds to FOUND the workspaces of the checkout directly in PARENT, named PREFIX*, that hold MARK.
holders_in() {
  local parent=$1 prefix=$2 mark=$3 ws
  # A symlinked parent could point jj at any folder.
  if [[ -L "$parent" ]]; then
    printf 'Workspace: skipped %s/%s*: %s is a symlink\n' "$parent" "$prefix" "$parent"
    return
  fi
  for ws in "$parent/$prefix"*/; do
    [[ -d "$ws" ]] || continue
    ws=$(resolve_dir "${ws%/}")
    own_workspace "$ws" "$parent" || continue
    [[ -z "$(jj_ids "$ws" "$mark & ::@" 2>/dev/null || true)" ]] || FOUND+=("$ws")
  done
}

# Sets WS to the PR's workspace, in the workspaces_dir or the checkout's tmp/ws-*, making
# one when there is none.
find_workspace() {
  local mark parent name
  FOUND=()
  mark="bookmarks(exact:\"$BRANCH\")"
  [[ -z "$WORKSPACES_DIR" ]] || holders_in "$ROOT/$WORKSPACES_DIR" "" "$mark"
  holders_in "$CHECKOUT/tmp" ws- "$mark"
  if ((${#FOUND[@]} > 1)); then
    stop "several workspaces hold $BRANCH: ${FOUND[*]}"
    return 1
  fi
  if ((${#FOUND[@]} == 1)); then
    WS=${FOUND[0]}
    printf 'Workspace: %s\n' "$WS"
    return 0
  fi
  if [[ -n "$WORKSPACES_DIR" ]]; then
    parent="$ROOT/$WORKSPACES_DIR"
    name="$(basename "$CHECKOUT")-merge-$NUM"
  else
    parent="$CHECKOUT/tmp"
    name="ws-merge-$NUM"
  fi
  WS="$parent/$name"
  if [[ -L "$parent" ]]; then
    stop "$parent is a symlink; not making a workspace in it"
    return 1
  fi
  if [[ -e "$WS" || -L "$WS" ]]; then
    stop "$WS exists but does not hold $BRANCH"
    return 1
  fi
  printf 'Workspace: none holds %s; making %s\n' "$BRANCH" "$WS"
  { [[ -d "$parent" ]] || mkdir "$parent"; } &&
    jj -R "$CHECKOUT" git fetch &&
    jj -R "$CHECKOUT" bookmark track "exact:$BRANCH" --remote exact:origin &&
    jj -R "$CHECKOUT" workspace add --revision "$mark" "$WS" || {
    stop "cannot make a workspace for $BRANCH"
    return 1
  }
  # The parent is sandbox-writable while jj runs outside: check what jj made.
  if [[ -L "$parent" || -L "$WS" ]] || ! own_workspace "$(resolve_dir "$WS")" "$parent"; then
    stop "the new $WS is not a workspace of $CHECKOUT directly in $parent"
    return 1
  fi
  WS=$(resolve_dir "$WS")
}

rebase() {
  local mark at conflicts
  if [[ -z "$CHECKOUT" ]]; then
    stop "no checkout of $REPO under $ROOT to rebase it in"
    return 1
  fi
  if [[ ! "$BRANCH" =~ ^[A-Za-z0-9._/-]+$ || "$BRANCH" == *..* ]]; then
    stop "branch name $BRANCH is not one this script rebases"
    return 1
  fi
  find_workspace || return 1
  mark="bookmarks(exact:\"$BRANCH\")"
  jj -R "$WS" git fetch || { stop "jj git fetch failed in $WS"; return 1; }
  at=$(jj_ids "$WS" "$mark") || { stop "jj cannot read $BRANCH in $WS"; return 1; }
  if [[ "$at" != "$HEAD" ]]; then
    stop "local bookmark $BRANCH is at ${at:-nothing}, not the PR's head $HEAD"
    return 1
  fi
  retry_signing jj -R "$WS" rebase -b "$mark" -d "$TRUNK" || { stop "jj rebase failed in $WS"; return 1; }
  conflicts=$(jj_ids "$WS" "($TRUNK)..$mark & conflicts()") || { stop "jj cannot read $WS"; return 1; }
  if [[ -n "$conflicts" ]]; then
    jj -R "$WS" undo || true
    stop "rebasing $BRANCH onto $DEFAULT_BRANCH conflicts; undone in $WS, resolve it by hand"
    return 1
  fi
  retry_signing jj -R "$WS" git push --bookmark "exact:$BRANCH" || { stop "jj git push failed in $WS"; return 1; }
  REBASED=$(jj_ids "$WS" "$mark")
  printf 'Pushed:  %s at %s\n' "$BRANCH" "$REBASED"
  await_head "$HEAD"
}

# Sets SEEN to the PR's head as GitHub shows it: GraphQL, as pr-ready reads it, else REST.
seen_head() {
  local json
  SEEN=""
  if json=$(gh pr view "$NUM" --repo "$REPO" --json headRefOid 2>/dev/null); then
    SEEN=$(jq -r '.headRefOid // ""' <<<"$json") || SEEN=""
  elif json=$(gh api "repos/$REPO/pulls/$NUM"); then
    SEEN=$(jq -r '.head.sha // ""' <<<"$json") || SEEN=""
  fi
}

# GitHub can show the old head for a while after a push; pr-ready would then see it BEHIND.
await_head() {
  local old=$1 try
  for ((try = 1; try <= HEAD_TRIES; try++)); do
    seen_head
    [[ "$SEEN" != "$REBASED" ]] || return 0
    if [[ -n "$SEEN" && "$SEEN" != "$old" ]]; then
      stop "the head moved to $SEEN after the push of $REBASED"
      return 1
    fi
    ((try < HEAD_TRIES)) || break
    printf 'Waiting: GitHub shows head %s, not the pushed %s\n' "${SEEN:-(unreadable)}" "$REBASED"
    sleep "$HEAD_POLL"
  done
  stop "GitHub still shows head ${SEEN:-(unreadable)}, not the pushed $REBASED, after $((HEAD_TRIES * HEAD_POLL))s"
  return 1
}

# Confirms from GitHub that the PR merged at HEAD; sets MERGE_SHA.
confirmed() {
  local try json state head
  for try in 1 2 3; do
    if json=$(gh pr view "$NUM" --repo "$REPO" --json state,headRefOid,mergeCommit 2>/dev/null); then
      state=$(jq -r .state <<<"$json")
      head=$(jq -r .headRefOid <<<"$json")
      MERGE_SHA=$(jq -r '.mergeCommit.oid // ""' <<<"$json")
    elif json=$(gh api "repos/$REPO/pulls/$NUM"); then
      state=$(jq -r 'if .merged then "MERGED" else .state end' <<<"$json")
      head=$(jq -r .head.sha <<<"$json")
      MERGE_SHA=$(jq -r '.merge_commit_sha // ""' <<<"$json")
    else
      state=UNREAD head="" MERGE_SHA=""
    fi
    [[ "$state" != MERGED || -z "$MERGE_SHA" ]] || { [[ "$head" == "$HEAD" ]]; return; }
    ((try == 3)) || sleep "$interval"
  done
  return 1
}

merge() {
  printf 'Merging #%s at %s\n' "$NUM" "$HEAD"
  if ! gh pr merge "$NUM" --repo "$REPO" --squash --match-head-commit "$HEAD"; then
    printf 'gh pr merge failed; trying the REST merge, pinned to %s\n' "$HEAD"
    gh api -X PUT "repos/$REPO/pulls/$NUM/merge" -f merge_method=squash -f "sha=$HEAD" >/dev/null || true
  fi
  if ! confirmed; then
    stop "GitHub does not show it merged at $HEAD"
    return 1
  fi
  printf 'Merged:  #%s at %s -> %s\n' "$NUM" "$HEAD" "$MERGE_SHA"
  MERGED+=("$REPO#$NUM $TITLE -> $MERGE_SHA")
}

cleanup_pr() {
  local code=0 line
  "$CHILDREN/cleanup-merged" -R "$REPO" "$NUM" >"$OUT" 2>&1 || code=$?
  cat "$OUT"
  while IFS= read -r line; do
    [[ ! "$line" =~ ^Ticket:\ +(.+)$ ]] || TICKETS+=("${BASH_REMATCH[1]}")
  done <"$OUT"
  case "$code" in
    0) ;;
    3) KEPT+=("#$NUM: $(sed -n 's/^Kept: *//p' "$OUT")") ;;
    *) KEPT+=("#$NUM: cleanup-merged exit $code") ;;
  esac
}

# One PR from verdict to cleanup; returns 1 when the queue stops here.
run_pr() {
  local _
  printf '\n== #%s (%s) ==\n' "$NUM" "$REPO"
  verdict --wait "$wait_min"
  for _ in 1 2 3; do
    case "$VERDICT" in
      READY) break ;;
      BEHIND)
        rebase || return 1
        verdict --wait "$wait_min"
        if [[ "$VERDICT" == READY && "$HEAD" != "$REBASED" ]]; then
          stop "the head moved to $HEAD after the push of $REBASED"
          return 1
        fi
        ;;
      ERROR) stop "cannot read its state: $REASON"; return 1 ;;
      *) stop "$REASON"; return 1 ;;
    esac
  done
  [[ "$VERDICT" == READY ]] || { stop "still $VERDICT after 3 rebases"; return 1; }
  merge || return 1
  cleanup_pr
}

for NUM in "${NUMS[@]}"; do
  run_pr || break
done

code=0
[[ -z "$STOPPED" ]] || code=2
printf '\n== Main checkout ==\n'
if ((${#MERGED[@]} == 0)); then
  printf 'Nothing merged; refresh-main not run.\n'
elif [[ -z "$CHECKOUT" ]]; then
  printf 'No checkout of %s under %s; refresh-main not run.\n' "$REPO" "$ROOT"
else
  main_code=0
  if [[ "$CHECKOUT" == "$ROOT" ]]; then
    "$CHILDREN/refresh-main" || main_code=$?
  else
    "$CHILDREN/refresh-main" -C "$CHECKOUT" || main_code=$?
  fi
  case "$main_code" in
    0) ;;
    3) printf 'refresh-main held back (exit 3): see above.\n'; ((code)) || code=3 ;;
    *) printf 'refresh-main failed (exit %s).\n' "$main_code"; ((code)) || code=1 ;;
  esac
fi

printf '\n== Summary ==\n'
for line in ${MERGED[@]+"${MERGED[@]}"}; do printf 'Merged:  %s\n' "$line"; done
for line in ${TICKETS[@]+"${TICKETS[@]}"}; do printf 'Ticket:  %s\n' "$line"; done
for line in ${KEPT[@]+"${KEPT[@]}"}; do printf 'Kept:    %s\n' "$line"; done
if [[ -n "$STOPPED" ]]; then
  printf 'Stopped: %s\n' "$STOPPED"
  left=()
  seen=0
  for n in "${NUMS[@]}"; do
    [[ "#$n:" != "${STOPPED%% *}" ]] || seen=1
    if ((seen)); then left+=("#$n"); fi
  done
  printf 'Left:    %s\n' "${left[*]}"
fi
exit "$code"
