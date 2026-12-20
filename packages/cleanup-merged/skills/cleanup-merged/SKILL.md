---
name: cleanup-merged
description: |
  After a pull request is merged, delete its remote branch and forget and delete its clean jj workspace, then name its ticket; anything that may still hold work is kept and named.
  TRIGGER when: the user runs /cleanup-merged, or a PR of this repository (or of a checkout it manages) was just merged and its branch and workspace should go.
  SKIP when: the PR is not merged yet; deleting a branch or workspace that belongs to no PR.
argument-hint: "[-R owner/repo] [-C <checkout>] [--dry-run] <PR>"
allowed-tools: Bash(usr/bin/cleanup-merged*)
---

# Cleanup merged: $ARGUMENTS

If `.claude/skill-notes/cleanup-merged.md` exists in this repository, read it first: its rules add to this skill and win where they differ.

1. Run `usr/bin/cleanup-merged $ARGUMENTS` from the repository root, as
   written: the literal `usr/bin/cleanup-merged` form is the one that runs
   outside the sandbox, where `gh` and `jj` have the user's credentials.
   `<PR>` is `N`, `owner/repo#N` or a github.com PR URL. Add `--dry-run`
   first when unsure: it says what would go and changes nothing.
2. Show the script's lines as-is: `Remote:`, `Workspace:`, `Ticket:`,
   `Kept:`.
3. By exit code:
   - `0`: done. Pass the `Ticket:` id on when the ticket should be closed.
   - `2`: refused, nothing deleted: the PR is not MERGED, or an open PR is
     based on its branch (retarget that one first, as the message says).
   - `3`: something was kept and named: a remote branch past the merged
     head, or a workspace with changes, with its bookmark elsewhere, with no
     local bookmark for the branch (an agent may have just built on the
     head), or the current folder. Tell the user; do not force it.
   - `1`: relay the error.

Never `rm -rf` a workspace, `jj workspace forget` or delete a branch by hand
to get past a kept one.

## What it reads

- `.claude/hooks/jj-gh-args.json` of the main checkout: `workspaces_dir`
  (scanned for the PR's workspaces) and `scripts.checkout_dirs` (where `-C`
  may point, and where the checkout of another repo is looked for). A
  missing or invalid file, or a symlinked `workspaces_dir`, is an error.
- Each checkout's own `tmp/ws-*` workspaces.

The script finds its checkout from where it lives, never from the current
folder or an environment variable. It needs `gh`, `jj`, `jq` and `ruby`.
