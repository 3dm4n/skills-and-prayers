#!/usr/bin/env bash
# Says whether a pull request can be squash-merged now: READY, BEHIND or NOT READY.
# Usage: see usage().
set -euo pipefail

PROG=pr-ready

usage() {
  cat <<'USAGE'
usage: pr-ready [-R owner/repo] [--wait MINUTES] [--interval SECONDS] [--allow-no-ci] <PR>

<PR> is N, owner/repo#N or a github.com PR URL. A bare N is in -R, else
$GH_REPO, else the repo of this checkout (the one the script lives in).

Read-only: it never merges, pushes or edits. The last line is the verdict:

  READY       open, not a draft, based on the default branch, CI green at the
              head, not behind the default branch, merge state CLEAN or
              HAS_HOOKS. The line before it is the merge command, pinned to
              the full head SHA.
  BEHIND      only behind the default branch: its CI tested an older tree.
              Rebase onto the default branch, push, then run this again.
  NOT READY   with the reasons: closed, draft, stacked on another branch,
              failing CI, conflicts (DIRTY), BLOCKED, CI pending or not run,
              no CI configured.

CI is the head's check rollup; a re-run check keeps only its newest row,
skipped and neutral ones pass. Zero rows is not green. --allow-no-ci accepts a
repo with no workflows at all, only on the user's say-so.

--wait MINUTES re-reads while CI is pending or has not started, or GitHub has
not computed the merge state, every --interval seconds (default 20), for at
most MINUTES; it stops at once on a failure, a conflict or BEHIND. Without
it, an unknown merge state is still re-read for up to 60 seconds.

Exit codes: 0 READY, 1 error, 2 NOT READY, 3 BEHIND.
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

BIN=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
ROOT=$(own_root "$BIN") || exit 1

wait_min=0
interval=20
allow_no_ci=0
repo=${GH_REPO:-}
ref=""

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
    --allow-no-ci) allow_no_ci=1; shift ;;
    -h | --help) usage; exit 0 ;;
    -*) usage >&2; exit 1 ;;
    *)
      [[ -z "$ref" ]] || die "one PR at a time"
      ref=$1; shift ;;
  esac
done
[[ -n "$ref" ]] || { usage >&2; exit 1; }
command -v jq >/dev/null || die "jq is required"

if [[ -z "$repo" && "$ref" =~ ^#?[0-9]+$ ]]; then
  repo=$(repo_of_checkout "$ROOT") || die "cannot tell the repo of $ROOT; pass -R owner/repo"
fi
pr_parse "$ref" "$repo" || die "not a PR reference: $ref"

DEFAULT_BRANCH=$(gh api "repos/$PR_REPO" --jq .default_branch) ||
  die "cannot read the default branch of $PR_REPO"

# Sets the fields, CI rows and counts, and the HARD and SOFT reasons, from one read.
evaluate() {
  PR_JSON=$(gh pr view "$PR_NUM" --repo "$PR_REPO" \
    --json title,state,isDraft,headRefOid,headRefName,baseRefName,mergeStateStatus,statusCheckRollup) ||
    die "cannot read PR #$PR_NUM in $PR_REPO"
  local fields
  fields=$(jq -r '[.state, (.isDraft | tostring), .headRefOid, .baseRefName, .mergeStateStatus] | join(" ")' <<<"$PR_JSON")
  read -r STATE DRAFT HEAD BASE MERGE_STATE <<<"$fields"
  TITLE=$(jq -r .title <<<"$PR_JSON")
  BRANCH=$(jq -r .headRefName <<<"$PR_JSON")
  HARD=()
  SOFT=()
  BEHIND_BY=0
  NO_CI_NOTE=""

  # Tab-separated: bucket, conclusion, label. No field is empty, so read never shifts them.
  CI_ROWS=$(jq -r '
    [.statusCheckRollup[]?
     | if .__typename == "StatusContext" then
         {label: .context, at: (.createdAt // ""),
          done: (.state | IN("PENDING", "EXPECTED") | not), concl: (.state // "")}
       else
         {label: (if (.workflowName // "") != "" then "\(.workflowName) / \(.name)" else .name end),
          at: (.startedAt // ""), done: (.status == "COMPLETED"), concl: (.conclusion // "")}
       end]
    | group_by(.label) | map(max_by(.at))[]
    | [(if .done | not then "pending"
        elif (.concl | IN("SUCCESS", "NEUTRAL")) then "pass"
        elif .concl == "SKIPPED" then "skip"
        else "fail" end),
       (if .concl == "" then "-" else (.concl | ascii_downcase) end),
       .label]
    | @tsv' <<<"$PR_JSON") || die "cannot parse the check rollup of #$PR_NUM"
  CI_PASS=$(count_rows pass)
  CI_FAIL=$(count_rows fail)
  CI_PENDING=$(count_rows pending)
  CI_SKIP=$(count_rows skip)

  if [[ "$STATE" != OPEN ]]; then
    HARD+=("the PR is $STATE")
    return
  fi
  [[ "$DRAFT" != true ]] || HARD+=("it is a draft")
  [[ "$BASE" == "$DEFAULT_BRANCH" ]] ||
    HARD+=("it is stacked on $BASE, not $DEFAULT_BRANCH: merge the parent first, then retarget it")

  if ((CI_PASS + CI_FAIL + CI_PENDING + CI_SKIP == 0)); then
    local workflows
    workflows=$(gh api "repos/$PR_REPO/actions/workflows" --jq .total_count) ||
      die "cannot list the workflows of $PR_REPO"
    if [[ "$workflows" != 0 ]]; then
      SOFT+=("no CI has run for the head yet")
    elif ((allow_no_ci)); then
      NO_CI_NOTE="$PR_REPO has no CI workflows; accepted with --allow-no-ci"
    else
      HARD+=("$PR_REPO has no CI workflows: merge only on the user's say-so (--allow-no-ci)")
    fi
  fi
  ((CI_FAIL == 0)) || HARD+=("$CI_FAIL CI check(s) failing")
  ((CI_PENDING == 0)) || SOFT+=("$CI_PENDING CI check(s) still running")

  case "$MERGE_STATE" in
    CLEAN | HAS_HOOKS | BEHIND) ;;
    UNSTABLE) ((CI_FAIL + CI_PENDING > 0)) || HARD+=("merge state UNSTABLE") ;;
    DIRTY) HARD+=("it conflicts with $DEFAULT_BRANCH (DIRTY)") ;;
    BLOCKED) HARD+=("BLOCKED: a required check or approval is missing") ;;
    UNKNOWN) SOFT+=("GitHub has not computed the merge state yet") ;;
    DRAFT) ;;
    *) HARD+=("merge state $MERGE_STATE") ;;
  esac

  if [[ "$MERGE_STATE" != DIRTY ]]; then
    BEHIND_BY=$(gh api "repos/$PR_REPO/compare/$DEFAULT_BRANCH...$HEAD" --jq .behind_by) ||
      die "cannot compare $HEAD with $DEFAULT_BRANCH"
    [[ "$BEHIND_BY" =~ ^[0-9]+$ ]] || die "unexpected compare result: $BEHIND_BY"
  fi
}

count_rows() { awk -F'\t' -v b="$1" '$1 == b' <<<"$CI_ROWS" | grep -c . || true; }

start=$(date +%s)
deadline=$((start + wait_min * 60))
unknown_until=$((start + 60))
evaluate
first_head=$HEAD
while ((${#HARD[@]} == 0 && BEHIND_BY == 0 && ${#SOFT[@]} > 0)); do
  now=$(date +%s)
  if ((now >= deadline)); then
    [[ "${SOFT[*]}" == "GitHub has not computed the merge state yet" && now -lt unknown_until ]] || break
  fi
  printf 'Waiting: %s\n' "$(IFS=';'; echo "${SOFT[*]}")"
  sleep "$interval"
  evaluate
done

printf 'PR #%s (%s): %s\n' "$PR_NUM" "$PR_REPO" "$TITLE"
printf 'Head:    %s (%s -> %s)\n' "$HEAD" "$BRANCH" "$BASE"
[[ "$HEAD" == "$first_head" ]] || printf '         moved from %s while waiting\n' "$first_head"
printf 'State:   %s%s\n' "$STATE" "$([[ "$DRAFT" == true ]] && echo ', draft' || true)"
skipped=""
((CI_SKIP == 0)) || skipped=", $CI_SKIP skipped"
printf 'CI:      %s pass, %s fail, %s pending%s\n' "$CI_PASS" "$CI_FAIL" "$CI_PENDING" "$skipped"
awk -F'\t' '$1 == "fail" {printf "         FAIL     %s (%s)\n", $3, $2}
            $1 == "pending" {printf "         PENDING  %s\n", $3}' <<<"$CI_ROWS"
[[ -z "$NO_CI_NOTE" ]] || printf '         %s\n' "$NO_CI_NOTE"
if [[ "$STATE" == OPEN ]]; then
  if [[ "$MERGE_STATE" == DIRTY ]]; then
    printf 'Base:    conflicts with %s\n' "$DEFAULT_BRANCH"
  elif ((BEHIND_BY > 0)); then
    printf 'Base:    %s commit(s) behind %s\n' "$BEHIND_BY" "$DEFAULT_BRANCH"
  else
    printf 'Base:    up to date with %s\n' "$DEFAULT_BRANCH"
  fi
  printf 'Merge:   %s\n' "$MERGE_STATE"
fi
echo

if ((${#HARD[@]} > 0 || (BEHIND_BY == 0 && ${#SOFT[@]} > 0))); then
  reasons=("${HARD[@]+"${HARD[@]}"}" "${SOFT[@]+"${SOFT[@]}"}")
  ((BEHIND_BY == 0)) || reasons+=("$BEHIND_BY commit(s) behind $DEFAULT_BRANCH")
  printf 'NOT READY — %s\n' "$(printf '%s\n' "${reasons[@]}" | paste -sd ';' | sed 's/;/; /g')"
  exit 2
fi
if ((BEHIND_BY > 0)); then
  printf 'BEHIND — #%s is %s commit(s) behind %s: rebase onto %s, push, wait for CI, then run this again\n' \
    "$PR_NUM" "$BEHIND_BY" "$DEFAULT_BRANCH" "$DEFAULT_BRANCH"
  exit 3
fi
printf 'Command: gh pr merge %s --repo %s --squash --match-head-commit %s\n' "$PR_NUM" "$PR_REPO" "$HEAD"
printf 'READY — #%s can merge at %s\n' "$PR_NUM" "$HEAD"
