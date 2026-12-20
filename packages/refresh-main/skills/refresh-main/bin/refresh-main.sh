#!/usr/bin/env bash
# Fetches and puts a main checkout's working copy on a fresh change on top of
# the latest default branch, holding back when that would lose work.
# Usage: see usage().
set -euo pipefail

PROG=refresh-main

usage() {
  cat <<'USAGE'
usage: refresh-main [-C <checkout>]

Fetches the remote and puts the working copy of this checkout (the one the
script lives in), or of the checkout -C names, on a fresh empty change on top
of the latest default branch. -C takes this checkout or a folder directly
under one of the scripts.checkout_dirs of .claude/hooks/jj-gh-args.json. A jj
workspace or git worktree stands for its main checkout; agents' workspaces
(the workspaces_dir of jj-gh-args.json) are never moved.

VCS is the VCS= key of the checkout's .project-tooling(.local); without one,
jj when the checkout has .jj, else git. This checkout always moves through jj.

  jj   `jj git fetch`, then `jj new` on trunk()'s commit id. A working copy
       with changes but no description and no bookmark is held back: fetched
       only. In this checkout, protected files (.claude/settings.json,
       hooks, skills, ...) that differ on disk from @, or that trunk() would
       change, hold it back too; the user then runs the printed jj command.
       A stale working copy (another workspace's fetch moved @ and left
       the files) holds back before anything else, with the user's
       `jj workspace update-stale` line.
  git  `git fetch origin`, then `checkout <default>` and `pull --ff-only`.
       Uncommitted changes are held back: fetched only.

Exit codes: 0 on the default branch, 1 error, 3 held back (fetched only).
USAGE
}

die() {
  printf '%s: %s\n' "$PROG" "$*" >&2
  exit 1
}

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

BIN=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
ROOT=$(own_root "$BIN") || exit 1
PROTECTED_RB="$ROOT/.claude/skills/jj-gh-args/hooks/main-protected.rb"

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

# Runs outside the sandbox, so the config comes from the main checkout only and is checked here.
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

allowed_target() {
  local d
  [[ "$TARGET" == "$ROOT" ]] && return 0
  for d in ${CHECKOUT_DIRS[@]+"${CHECKOUT_DIRS[@]}"}; do
    [[ "$(dirname "$TARGET")" == "$ROOT/$d" ]] && return 0
  done
  return 1
}

tooling_vcs() {
  local dir=$1 file line vcs=""
  for file in "$dir/.project-tooling" "$dir/.project-tooling.local"; do
    [[ -f "$file" ]] || continue
    while IFS= read -r line; do
      [[ "$line" =~ ^VCS=[\"\']?([a-z]+) ]] && vcs=${BASH_REMATCH[1]}
    done <"$file"
  done
  if [[ -z "$vcs" ]]; then
    if [[ -d "$dir/.jj" ]]; then vcs=jj; else vcs=git; fi
  fi
  printf '%s\n' "$vcs"
}

jj_at() { jj -R "$TARGET" log --no-graph -r "$1" -T "$2"; }

is_own() { [[ "$TARGET" == "$ROOT" ]]; }

# This checkout only: the helper sits in the sandbox-protected .claude/skills.
protected_check() {
  local out
  is_own || return 0
  if ! out=$(env -u RUBYOPT -u RUBYLIB ruby --disable-gems "$PROTECTED_RB" "$@" 2>&1); then
    printf '%s\n' "$out"
    return 1
  fi
}

# Read-only, so it can run before the protected check: stale means @ moved (another
# workspace's fetch rebased it) since the operation the files on disk were written at.
jj_stale() {
  local line op was now
  while IFS= read -r line; do
    [[ ! "$line" =~ ^Current\ operation:\ OperationId\(\"([0-9a-f]+)\"\) ]] || op=${BASH_REMATCH[1]}
  done < <(jj -R "$TARGET" --ignore-working-copy debug working-copy 2>/dev/null || true)
  [[ -n "${op:-}" ]] || return 1
  was=$(jj -R "$TARGET" --ignore-working-copy --at-op "$op" log --no-graph -r @ -T commit_id 2>/dev/null) || return 1
  now=$(jj -R "$TARGET" --ignore-working-copy log --no-graph -r @ -T commit_id 2>/dev/null) || return 1
  [[ -n "$was" && -n "$now" && "$was" != "$now" ]]
}

checkout_jj() {
  local branch state tip prev empty described bookmarked parents hex
  if is_own && [[ ! -f "$PROTECTED_RB" ]]; then
    die "$PROTECTED_RB is missing; render the 3dm4n/jj-gh-args package's skill"
  fi
  if jj_stale; then
    printf 'Held back: the working copy is stale (@ moved, its files did not); nothing fetched or moved. The user runs:\n'
    printf '  ! jj -R %s workspace update-stale\n' "$TARGET"
    printf 'then runs refresh-main again.\n'
    exit 3
  fi
  if ! protected_check check-at "$TARGET"; then
    printf 'Held back: the protected files on disk do not match @; nothing fetched or moved.\n'
    exit 3
  fi
  jj -R "$TARGET" git fetch || die "jj git fetch failed in $TARGET"
  branch=$(jj_at 'trunk()' 'remote_bookmarks.filter(|b| b.remote() != "git").map(|b| b.name() ++ "@" ++ b.remote()).join(" ")')
  branch=${branch%% *}
  [[ -n "$branch" ]] || die "no default branch: trunk() has no remote bookmark in $TARGET"
  tip=$(jj_at "$branch" 'commit_id.short(8) ++ " " ++ description.first_line()')
  # Fields: change id, empty, described, bookmarked, parent commit ids.
  state=$(jj_at @ 'separate(" ", change_id.short(8), if(empty, "empty", "changed"), if(description, "described", "undescribed"), if(bookmarks, "bookmarked", "unbookmarked"), parents.map(|c| c.commit_id().short(8)).join(","))')
  read -r prev empty described bookmarked parents <<<"$state"
  printf '%s: jj, default branch %s\n' "$TARGET" "$branch"
  if [[ "$empty $described $bookmarked" == "changed undescribed unbookmarked" ]]; then
    printf 'Held back: @ (%s) has changes but no description and no bookmark; fetched only.\n' "$prev"
    printf 'Describe it (jj describe) or bookmark it, then run again.\n'
    printf 'Latest %s: %s\n' "$branch" "$tip"
    exit 3
  fi
  if [[ "$empty $described $bookmarked" == "empty undescribed unbookmarked" && "$parents" == "${tip%% *}" ]]; then
    printf 'Up to date: @ is an empty change on %s: %s\n' "$branch" "$tip"
    return
  fi
  hex=$(jj_at "$branch" 'commit_id')
  [[ "$hex" =~ ^[0-9a-f]{40}$ ]] || die "cannot resolve $branch to a commit id in $TARGET"
  if ! protected_check check-new "$TARGET" "$hex"; then
    printf 'Held back: %s changes protected files; fetched only. The user runs:\n' "$branch"
    printf "  ! jj -R %s new 'commit_id(%s)'\n" "$TARGET" "$hex"
    exit 3
  fi
  # By commit id: a bookmark or tag named like the branch or the id cannot redirect it.
  jj -R "$TARGET" new "commit_id($hex)" || die "jj new $branch failed in $TARGET"
  printf 'Moved: @ is a new empty change on %s: %s\n' "$branch" "$tip"
  if [[ "$empty $described $bookmarked" != "empty undescribed unbookmarked" ]]; then
    printf 'Previous @ kept: %s (jj log -r %s)\n' "$prev" "$prev"
  fi
}

checkout_git() {
  local branch head tip top
  # git skips an invalid .git and would act on the checkout above it.
  top=$(git -C "$TARGET" rev-parse --show-toplevel 2>/dev/null) || die "not a git checkout: $TARGET"
  [[ "$(resolve_dir "$top")" == "$TARGET" ]] || die "$TARGET is not its own git checkout (git finds $top); refusing"
  git -C "$TARGET" fetch origin || die "git fetch origin failed in $TARGET"
  branch=$(git -C "$TARGET" symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null || true)
  branch=${branch#origin/}
  if [[ -z "$branch" ]]; then
    branch=$(git -C "$TARGET" remote show origin 2>/dev/null | sed -n 's/^.*HEAD branch: //p' || true)
  fi
  [[ -n "$branch" && "$branch" != "(unknown)" ]] || die "no default branch: origin/HEAD is not set in $TARGET"
  printf '%s: git, default branch %s\n' "$TARGET" "$branch"
  if [[ -n "$(git -C "$TARGET" status --porcelain)" ]]; then
    head=$(git -C "$TARGET" rev-parse --abbrev-ref HEAD 2>/dev/null || echo '?')
    printf 'Held back: uncommitted changes on %s; fetched only.\n' "$head"
    printf 'Commit, stash or discard them, then run again.\n'
    printf 'Latest origin/%s: %s\n' "$branch" "$(git -C "$TARGET" log -1 --format='%h %s' "origin/$branch")"
    exit 3
  fi
  git -C "$TARGET" checkout "$branch" || die "git checkout $branch failed in $TARGET"
  git -C "$TARGET" pull --ff-only origin "$branch" ||
    die "$branch has diverged from origin/$branch in $TARGET; resolve it by hand"
  tip=$(git -C "$TARGET" log -1 --format='%h %s')
  printf 'Moved: on %s: %s\n' "$branch" "$tip"
}

main() {
  local dir=""
  while (($#)); do
    case "$1" in
      -C)
        [[ $# -ge 2 && -n "$2" ]] || { usage >&2; exit 1; }
        dir=$2
        shift 2
        ;;
      -h | --help) usage; exit 0 ;;
      *) usage >&2; exit 1 ;;
    esac
  done
  read_config
  [[ -z "$dir" || -d "$dir" ]] || die "no such folder: $dir"
  TARGET=$(main_checkout "${dir:-$ROOT}")
  if [[ -n "$WORKSPACES_DIR" && "$TARGET/" == "$ROOT/$WORKSPACES_DIR/"* ]]; then
    die "$TARGET is an agent workspace, not a main checkout; refusing"
  fi
  allowed_target ||
    die "$TARGET is neither this checkout nor a folder directly under one of its scripts.checkout_dirs; refusing"
  [[ -e "$TARGET/.jj" || -e "$TARGET/.git" ]] || die "not a checkout root: $TARGET"
  if is_own; then
    # A sandbox-writable VCS=git in .project-tooling.local must not skip the protected check.
    [[ -d "$TARGET/.jj" ]] || die "$TARGET has no .jj; this checkout moves only through jj"
    checkout_jj
    return
  fi
  case "$(tooling_vcs "$TARGET")" in
    jj) checkout_jj ;;
    git) checkout_git ;;
    *) die "unknown VCS in $TARGET/.project-tooling" ;;
  esac
}

main "$@"
