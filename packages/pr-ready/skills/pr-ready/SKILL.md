---
name: pr-ready
description: |
  Read-only verdict on whether one pull request can be squash-merged now: READY with the pinned merge command, BEHIND the default branch, or NOT READY with the reasons; optionally waits out running CI.
  TRIGGER when: asked whether a PR can merge, is green, or is behind; before handing a PR back as ready; checking a batch before /merge-pr.
  SKIP when: merging (that is /merge-pr); opening or updating a PR (gh skill).
argument-hint: "[-R owner/repo] [--wait MINUTES] [--allow-no-ci] <PR>"
allowed-tools: Bash(usr/bin/pr-ready *)
---

# PR ready: $ARGUMENTS

If `.claude/skill-notes/pr-ready.md` exists in this repository, read it first: its rules add to this skill and win where they differ.

1. Run `usr/bin/pr-ready $ARGUMENTS` from the repository root, as written:
   the literal `usr/bin/pr-ready` form is the one that runs outside the
   sandbox, where `gh` has the user's credentials. `<PR>` is `N` (in `-R`,
   else `$GH_REPO`, else this repository's own repo), `owner/repo#N` or a
   github.com PR URL.
2. Show its lines as-is; the last line is the verdict.
3. By exit code:
   - `0` READY: open, not a draft, on the default branch, CI green at the
     head, up to date, merge state CLEAN or HAS_HOOKS. The line before the
     verdict is the merge command, pinned to the full head SHA.
   - `3` BEHIND: only behind the default branch, so its CI tested an older
     tree. Rebase onto the default branch, push, then run it again.
   - `2` NOT READY, with the reasons: closed, draft, stacked on another
     branch, failing CI, conflicts (DIRTY), BLOCKED, CI pending or not run,
     no CI configured.
   - `1`: relay the error.

`--wait MINUTES` re-reads while CI is pending or has not started, or GitHub
has not computed the merge state, for at most MINUTES, and stops at once on
a failure, a conflict or BEHIND. `--allow-no-ci` accepts a repo with no
workflows at all: pass it only on the user's say-so.

It never merges, pushes or edits. Never merge from its output: merging is
`/merge-pr`, which pins the same head and confirms the merge.
