---
name: jj
description: |
  Use jj (Jujutsu 0.40, colocated with git) for version control in this repository and its jj workspaces: status, describe/commit with the commit-message conventions, bookmarks, fetch/rebase, push, 1Password signing retries, and a separate jj workspace per parallel agent.
  TRIGGER when: about to run any jj or git command that changes state (describe, commit, new, squash, rebase, bookmark, push, fetch); writing a commit message; the user runs /commit or asks to commit; about to spawn an agent that will edit files; a jj error appears (stale working copy, signing failure, rejected push).
  SKIP when: `.project-tooling(.local)` sets `VCS=git` — use plain git with the same message conventions; read-only `jj log` / `jj diff` / `jj status`.
allowed-tools:
  - Bash(jj *)
  - Bash(git *)
  - Bash(grep *)
  - Bash(cat .project-tooling*)
  - Read
---

# jj

If `.claude/skill-notes/jj.md` exists in this repository, read it first: its rules add to this skill and win where they differ.

## VCS gate

```bash
grep -E '^VCS=' .project-tooling.local 2>/dev/null || grep -E '^VCS=' .project-tooling
```

`VCS=jj` → this skill. `VCS=git` → git, with the same commit conventions.

## Mental model

- **No staging area.** Every file change in the working copy is part of `@`
  automatically.
- `@` is the working-copy commit. `jj describe -m` sets its message without
  closing it; `jj new` starts a fresh empty `@` on top. `jj commit -m` = describe + new.
- **Bookmarks ≈ git branches**, but they do not move when you `jj new`. Move a
  bookmark explicitly (`jj bookmark set <name> -r @`).
- The repo is colocated: `git` sees jj's commits, but HEAD is detached. Prefer
  jj for every write.

## Everyday commands

| Need | Command |
|---|---|
| State | `jj status`, `jj log --limit 10` |
| Diff of `@` / a revision | `jj diff`, `jj diff -r <rev>` |
| Set message on `@` | `jj describe -m "msg"` |
| Finish `@`, start next | `jj new` (or `jj commit -m "msg"`) |
| Fold `@` into parent | `jj squash` |
| Get latest remote | `jj git fetch` |
| Rebase my work onto main | `jj rebase -d main@origin` |
| New work off main | `jj new main@origin` |
| Undo the last jj operation | `jj undo` (`jj op log` to inspect) |

Default to `jj describe` for iterative work; use `jj commit` / `jj new` only when
the change is finished or the user asks.

## Commit messages

Process: `jj status` + `jj diff` → `jj log --limit 10` for style → write the
message → for multi-line, one single-quoted `-m` whose newlines stay in the
string:

```bash
jj -R <workspace> describe -m '((pray:ticket_key))-1: Add the thing

Why it is needed.'
```

Write an apostrophe as `'\''` (`don'\''t`), or reword around it.

- Conventional type prefix, or the Linear ticket id when there is one:
  `feat:`, `fix:`, `docs:`, `build:`, `ci:`, `refactor:`, `style:`, `perf:`,
  `test:`, `chore:`, `remove:` — or `<TICKET-ID>: Add …`.
- Imperative mood ("Add", not "Added"). Body explains **why**; the diff shows what.
- One concern per commit. No emojis. No exhaustive change lists.
- **Never** Claude attribution (`Co-Authored-By: Claude`, "Generated with Claude Code").

Show the result:

```
* Commit ─────────────────────────────────────
<the full commit message>
─────────────────────────────────────────────────
```

## Push

```bash
jj bookmark create <branch> -r @     # -r @- if @ is empty
jj git push --bookmark <branch>
```

- jj 0.40 has no `--allow-new`: `--bookmark` tracks a new remote bookmark by
  itself. An existing but untracked remote bookmark needs
  `jj bookmark track <branch> --remote=origin` first.
- After more commits on top, move the bookmark before pushing again:
  `jj bookmark set <branch> -r @-`.
- Never pipe `jj git fetch` / `jj git push` through `tail` or `head`: it hides
  the failure.
- Opening the PR: the `gh` skill.

## Signing (1Password)

Commits are signed with an SSH key through `op-ssh-sign`
(`signing.behavior = "own"`), so describe, new, squash, rebase and push can each
raise a 1Password prompt that the user approves by hand.

On a signing or SSH-agent error ("agent refused operation", "signing failed"):
wait 60 seconds, retry the same command, at most 3 tries in total, then stop and
report. Never disable signing, never commit unsigned, never switch the remote to
HTTPS.

## Workspaces for parallel agents

Two agents in one checkout overwrite each other, and jj snapshots one agent's
half-written edit into the other's commit. Every agent that **writes** gets its
own jj workspace; read-only agents do not need one.

Every workspace lives at `((pray:jj_workspace_path))`, `<name>` a short scope.

`<repo-root>` is the repo's main checkout. Spell paths out in full.

```bash
# Create: absolute path, off the remote default branch, no `jj new` first
jj -R <repo-root> git fetch
jj -R <repo-root> workspace add --revision main@origin ((pray:jj_workspace_path))
cp <repo-root>/.project-tooling.local ((pray:jj_workspace_path))/ 2>/dev/null || true

# Work: every jj call names the workspace
jj -R ((pray:jj_workspace_path)) describe -m "..."

# Clean up, after the PR merges or the work is dropped, from outside it
jj -R ((pray:jj_workspace_path)) workspace forget
rm -rf ((pray:jj_workspace_path))
```

Use the repo's real default branch (`master@origin` for some projects).

A workspace has no `.git`, so `gh` there needs `-R <owner>/<repo>` on every call
(see the `gh` skill).

## Stale working copy

"The working copy is stale" / "sibling of the working copy's operation" after
another workspace or process changed the repo: run `jj workspace update-stale`
in that checkout. Never `jj op integrate` without asking.

## Anti-patterns

| Don't | Because |
|-------|---------|
| `jj new` before `workspace add` | Every workspace is parented on that empty commit; cleaning it up with `jj abandon` rebases the other workspaces' work |
| `jj abandon` / `jj rebase` of a commit another workspace sits on | Rewrites a sibling agent's working copy mid-run |
| A relative workspace path | It resolves against the shell's cwd and lands anywhere |
| A workspace anywhere but `((pray:jj_workspace_path))` | Inside a checkout's tracked tree, jj snapshots it into that repo |
| A subagent running jj in the main checkout | The main checkout is the user's; concurrent snapshots leave it stale |
| `git add` / `git commit` in a jj repo | Bypasses jj; the next snapshot fights it |
| Forgetting to move a bookmark before push | Pushes the old commit; the PR misses the new work |
