---
name: refresh-main
description: |
  Fetch and put this repository's main checkout (or another checkout with -C) on a fresh empty change on top of the latest default branch, without losing work in progress.
  TRIGGER when: the user runs /refresh-main, or the main checkout should be on the latest default branch, such as after PRs merged or before work that needs them. Run it without asking.
  SKIP when: updating an agent's jj workspace (rebase it instead).
argument-hint: "[-C <checkout>]  (default: this repository's main checkout)"
allowed-tools: Bash(usr/bin/refresh-main*)
---

# Refresh main: $ARGUMENTS

If `.claude/skill-notes/refresh-main.md` exists in this repository, read it first: its rules add to this skill and win where they differ.

1. Run `usr/bin/refresh-main $ARGUMENTS` from the repository root, as
   written: the literal `usr/bin/refresh-main` form is the one that runs
   outside the sandbox, where the fetch needs the user's SSH agent. From a jj
   workspace it acts on the main checkout, never on the workspace.
   `-C <folder>` refreshes a folder directly under one that the repository's
   `.claude/hooks/jj-gh-args.json` lists in `scripts.checkout_dirs`.
2. Show the result in a box, the script's lines as-is:

   ```
   ★ Refresh Main ──────────────────────────────
   <the script's output>
   ─────────────────────────────────────────────────
   ```

3. By exit code:
   - `0`: on the default branch. `Previous @ kept: <id>` names a described
     or bookmarked change left where it was; it is not lost.
   - `3`: held back. Tell the user what to do, and do not do it for them:
     - jj `@` has changes but no description and no bookmark, or git has
       uncommitted changes (fetched only): describe or bookmark it; commit
       or stash.
     - The protected files on disk do not match `@` (nothing fetched): the
       user finds out why `.claude/settings.json`, hooks or skills differ
       on disk before anything moves.
     - The default branch changes protected files (fetched only): the user
       runs the printed `! jj -R <checkout> new 'commit_id(<hex>)'`.
     - The working copy is stale (nothing fetched): the user runs the
       printed `! jj -R <checkout> workspace update-stale`, then
       `/refresh-main` again.
   - `1`: relay the error. A diverged git branch is resolved by hand; a bad
     or missing `jj-gh-args.json`, or a missing jj-gh-args skill, is the
     user's to fix.

Never `jj abandon`, `git checkout -f` or `git reset --hard` to get past a
hold-back.

## What it reads

- `.claude/hooks/jj-gh-args.json` of the main checkout: `workspaces_dir`
  (a target under it is refused) and `scripts.checkout_dirs` (where `-C`
  may point). A missing or invalid file is an error.
- `.claude/skills/jj-gh-args/hooks/main-protected.rb` (the
  `3dm4n/jj-gh-args` package): the protected-file check on the own checkout.
- A checkout's `.project-tooling(.local)` `VCS=` key, for `-C` targets
  only; the own checkout always moves through jj.

The script finds its checkout from where it lives, never from the current
folder or an environment variable.
