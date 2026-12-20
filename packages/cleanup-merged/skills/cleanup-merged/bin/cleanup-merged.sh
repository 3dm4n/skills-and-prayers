#!/usr/bin/env bash
# After a squash merge: deletes the PR's remote branch and its clean jj workspace.
# Usage: see usage().
set -euo pipefail

PROG=cleanup-merged

usage() {
  cat <<'USAGE'
usage: cleanup-merged [-R owner/repo] [-C <checkout>] [--dry-run] <PR>

<PR> is N, owner/repo#N or a github.com PR URL. A bare N is in -R, else
$GH_REPO, else the repo of this checkout (the one the script lives in).
-C takes this checkout or a folder directly under one of the
scripts.checkout_dirs of .claude/hooks/jj-gh-args.json.

Cleans up after a merged pull request, in order:

  1. Refuses unless GitHub says MERGED, and while an open PR is based on its
     branch: deleting the branch would close that PR.
  2. Deletes the remote branch. Kept: a fork's, the default branch, and one
     that moved past the merged head. Already gone is fine.
  3. Forgets each jj workspace in the workspaces_dir of jj-gh-args.json or in
     the checkout's own tmp/ws-* that belongs to the checkout (-C, else this
     one or the one under scripts.checkout_dirs whose origin is the repo; a
     symlinked entry, or a symlinked tmp/, is skipped) and holds the PR's
     head or bookmark, and deletes its folder, only when its @ is the merged
     head or an empty change on it, and the PR's local bookmark is at the
     head. Without that bookmark it is kept: an agent may have just built on
     the head. Anything else is kept and named.
  4. Prints the PR's ticket id, from its title or branch, as `Ticket: <id>`.

--dry-run says what it would do and changes nothing.

Exit codes: 0 done, 1 error, 2 refused, 3 something was kept.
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

# The first ticket id (ABC-123) in a PR title, else in its branch, upper-cased.
ticket_of() {
  local title=$1 branch=$2
  if [[ "$title" =~ (^|[^A-Za-z0-9])([A-Z][A-Z0-9]*-[0-9]+) ]]; then
    printf '%s\n' "${BASH_REMATCH[2]}"
  elif [[ "$branch" =~ (^|[^A-Za-z0-9])([A-Za-z][A-Za-z0-9]*-[0-9]+) ]]; then
    printf '%s\n' "${BASH_REMATCH[2]^^}"
  fi
}

BIN=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
ROOT=$(own_root "$BIN") || exit 1

# Prints `workspaces_dir X` and `checkout_dir X` lines; any bad value fails.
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
if data.key?("workspaces_dir")
  w = rel.call(data["workspaces_dir"], "workspaces_dir")
  abort "#{path}: workspaces_dir must be one folder name" if w.include?("/")
  puts "workspaces_dir #{w}"
end
scripts = data.fetch("scripts", {})
abort "#{path}: scripts must be an object" unless scripts.is_a?(Hash)
dirs = scripts.fetch("checkout_dirs", [])
abort "#{path}: scripts.checkout_dirs must be an array of strings" unless dirs.is_a?(Array) && dirs.all?(String)
dirs.each { |d| puts "checkout_dir #{rel.call(d, "scripts.checkout_dirs entry")}" }
'

WORKSPACES_DIR=""
CHECKOUT_DIRS=()

# Runs outside the sandbox and feeds rm -rf, so the config comes from the main checkout only
# and is checked here.
read_config() {
  local out line
  command -v ruby >/dev/null || die "ruby is required"
  out=$(env -u RUBYOPT -u RUBYLIB ruby --disable-gems -rjson -e "$CONFIG_RB" "$ROOT/.claude/hooks/jj-gh-args.json" 2>&1) ||
    die "bad jj-gh-args config: $out"
  while IFS= read -r line; do
    case "$line" in
      "workspaces_dir "*) WORKSPACES_DIR=${line#workspaces_dir } ;;
      "checkout_dir "*) CHECKOUT_DIRS+=("${line#checkout_dir }") ;;
    esac
  done <<<"$out"
  if [[ -n "$WORKSPACES_DIR" && -L "$ROOT/$WORKSPACES_DIR" ]]; then
    die "$ROOT/$WORKSPACES_DIR (workspaces_dir) is a symlink; refusing"
  fi
}

allowed_checkout() {
  local target=$1 d
  [[ "$target" == "$ROOT" ]] && return 0
  for d in ${CHECKOUT_DIRS[@]+"${CHECKOUT_DIRS[@]}"}; do
    [[ "$(dirname "$target")" == "$ROOT/$d" ]] && return 0
  done
  return 1
}

repo=${GH_REPO:-}
checkout=""
dry_run=0
ref=""

while (($#)); do
  case "$1" in
    -R | --repo)
      [[ $# -ge 2 && -n "$2" ]] || { usage >&2; exit 1; }
      repo=$2; shift 2 ;;
    -C)
      [[ $# -ge 2 && -n "$2" ]] || { usage >&2; exit 1; }
      checkout=$2; shift 2 ;;
    --dry-run) dry_run=1; shift ;;
    -h | --help) usage; exit 0 ;;
    -*) usage >&2; exit 1 ;;
    *)
      [[ -z "$ref" ]] || die "one PR at a time"
      ref=$1; shift ;;
  esac
done
[[ -n "$ref" ]] || { usage >&2; exit 1; }
command -v jq >/dev/null || die "jq is required"
read_config
[[ -z "$checkout" || -d "$checkout" ]] || die "no such folder: $checkout"
if [[ -n "$checkout" ]]; then
  checkout=$(main_checkout "$checkout")
  allowed_checkout "$checkout" ||
    die "$checkout is neither this checkout nor a folder directly under one of its scripts.checkout_dirs; refusing"
fi

if [[ -z "$repo" && "$ref" =~ ^#?[0-9]+$ ]]; then
  repo=$(repo_of_checkout "${checkout:-$ROOT}") || die "cannot tell the repo; pass -R owner/repo"
fi
pr_parse "$ref" "$repo" || die "not a PR reference: $ref"

refuse() {
  printf 'Refused: %s\n' "$*" >&2
  exit 2
}

KEPT=()
MATCHED=0
say() { printf '%s%s\n' "$( ((dry_run)) && echo 'DRY RUN: ' || true)" "$*"; }

pr_json=$(gh pr view "$PR_NUM" --repo "$PR_REPO" --json title,state,headRefName,headRefOid,isCrossRepository) ||
  die "cannot read PR #$PR_NUM in $PR_REPO"
title=$(jq -r .title <<<"$pr_json")
state=$(jq -r .state <<<"$pr_json")
branch=$(jq -r .headRefName <<<"$pr_json")
head=$(jq -r .headRefOid <<<"$pr_json")
cross=$(jq -r .isCrossRepository <<<"$pr_json")

printf 'PR #%s (%s): %s\n' "$PR_NUM" "$PR_REPO" "$title"
printf 'Branch:  %s at %s\n' "$branch" "$head"
[[ "$state" == MERGED ]] || refuse "#$PR_NUM is $state, not MERGED"
[[ "$head" =~ ^[0-9a-f]{40}$ ]] || die "unexpected head SHA: $head"

default_branch=$(gh api "repos/$PR_REPO" --jq .default_branch) || die "cannot read the default branch of $PR_REPO"
children=$(gh pr list --repo "$PR_REPO" --state open --base "$branch" --json number,title \
  --jq '.[] | "  #\(.number) \(.title)"') || die "cannot list the PRs based on $branch"
if [[ -n "$children" ]]; then
  printf 'Open PRs are based on %s:\n%s\n' "$branch" "$children" >&2
  refuse "retarget them to $default_branch first (gh api -X PATCH repos/$PR_REPO/pulls/<N> -f base=$default_branch)"
fi

remote_branch() {
  local err sha
  err=$(mktemp)
  cleanup_add "$err"
  if [[ "$cross" == true ]]; then
    say "Remote:  kept $branch (a fork's branch)"
    return
  fi
  if [[ "$branch" == "$default_branch" ]]; then
    say "Remote:  kept $branch (the default branch)"
    return
  fi
  if ! sha=$(gh api "repos/$PR_REPO/git/ref/heads/$branch" --jq .object.sha 2>"$err"); then
    grep -qE 'HTTP 404|Not Found' "$err" || { cat "$err" >&2; die "cannot read the remote branch $branch"; }
    say "Remote:  $branch already gone"
    return
  fi
  if [[ "$sha" != "$head" ]]; then
    say "Remote:  kept $branch: it is at $sha, past the merged head"
    KEPT+=("remote branch $branch")
    return
  fi
  if ((dry_run)); then
    say "Remote:  would delete $branch"
  elif gh api -X DELETE "repos/$PR_REPO/git/refs/heads/$branch" >/dev/null 2>"$err"; then
    say "Remote:  deleted $branch"
  elif grep -qE 'HTTP 404|HTTP 422|Reference does not exist' "$err"; then
    say "Remote:  $branch already gone"
  else
    cat "$err" >&2
    die "cannot delete the remote branch $branch"
  fi
}

jjq() { jj -R "$1" --ignore-working-copy log --no-graph -r "$2" -T "$3"; }

# A workspace whose @ holds the head or the bookmark may be the PR's; it goes only
# when clean and the PR's local bookmark marks the head under @.
workspace() {
  local ws=$1 mine wc at empty described parents bookmark here
  mine=$(jjq "$ws" "(present($head) | bookmarks(exact:\"$branch\")) & ::@" 'commit_id ++ "\n"') ||
    { say "Workspace: kept $ws: jj cannot read it"; KEPT+=("$ws"); return; }
  [[ -n "$mine" ]] || return 0
  MATCHED=1
  # Without --ignore-working-copy, so edits not yet snapshotted count.
  wc=$(jj -R "$ws" log --no-graph -r @ \
    -T 'separate(" ", commit_id, if(empty, "empty", "changed"), if(description, "described", "undescribed"), parents.map(|c| c.commit_id()).join(","))') ||
    die "jj cannot read @ in $ws"
  read -r at empty described parents <<<"$wc"
  bookmark=$(jjq "$ws" "bookmarks(exact:\"$branch\")" 'commit_id') || die "jj cannot read bookmark $branch in $ws"
  here=$(resolve_dir "$PWD")
  if [[ "$here/" == "$ws/"* ]]; then
    say "Workspace: kept $ws: it is the current folder"
  elif [[ -z "$bookmark" ]]; then
    say "Workspace: kept $ws: no local bookmark $branch, so it may not be the PR's own"
  elif [[ "$bookmark" != "$head" ]]; then
    say "Workspace: kept $ws: bookmark $branch is at $bookmark, not the merged head"
  elif [[ "$at" != "$head" && "$empty $described $parents" != "empty undescribed $head" ]]; then
    say "Workspace: kept $ws: @ ($at) has changes beyond the merged head"
  elif ((dry_run)); then
    say "Workspace: would forget and delete $ws"
    return
  else
    jj -R "$ws" workspace forget || die "jj workspace forget failed in $ws"
    rm -rf "$ws"
    say "Workspace: forgot and deleted $ws"
    return
  fi
  KEPT+=("$ws")
}

PROJECT_WS_PARENT=tmp
PROJECT_WS_PREFIX=ws-

# workspaces_in PARENT PREFIX TARGET: the workspaces of TARGET directly in PARENT.
workspaces_in() {
  local parent=$1 prefix=$2 target=$3 ws
  # A symlinked parent or entry could point the rm -rf below at any folder, such as .claude.
  if [[ -L "$parent" ]]; then
    say "Workspace: skipped $parent/$prefix*: $parent is a symlink"
    return
  fi
  for ws in "$parent/$prefix"*/; do
    [[ -d "$ws" ]] || continue
    ws=$(resolve_dir "${ws%/}")
    [[ "$(dirname "$ws")" == "$parent" ]] || continue
    [[ -e "$ws/.jj/repo" && "$(main_checkout "$ws")" == "$target" ]] || continue
    workspace "$ws"
  done
}

workspaces() {
  local target
  if [[ -n "$checkout" ]]; then
    target=$checkout
  elif ! target=$(checkout_of_repo "$PR_REPO"); then
    say "Workspace: no checkout of $PR_REPO under $ROOT; none checked"
    return
  fi
  target=$(main_checkout "$target")
  [[ -z "$WORKSPACES_DIR" ]] || workspaces_in "$ROOT/$WORKSPACES_DIR" "" "$target"
  workspaces_in "$target/$PROJECT_WS_PARENT" "$PROJECT_WS_PREFIX" "$target"
  ((MATCHED)) || say "Workspace: none of $target holds $branch"
}

remote_branch
workspaces
ticket=$(ticket_of "$title" "$branch")
[[ -z "$ticket" ]] || printf 'Ticket:  %s\n' "$ticket"

if ((${#KEPT[@]} > 0)); then
  printf 'Kept:    %s\n' "$(printf '%s\n' "${KEPT[@]}" | paste -sd ',' | sed 's/,/, /g')"
  exit 3
fi
