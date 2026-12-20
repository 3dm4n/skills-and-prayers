---
name: merge-pr
description: |
  Squash-merge the named pull requests into their repo's default branch with usr/bin/merge-queue, one or many in one run: each in turn is rebased when behind, waited on, merged pinned to the head pr-ready checked and cleaned up; the main checkout is updated once per batch. Then the Linear tickets go to Done.
  TRIGGER when: the user runs /merge-pr <PR> [...].
  SKIP when: opening or updating a PR (gh skill); checking one PR's state without merging (run usr/bin/pr-ready).
argument-hint: "<N | owner/repo#N | PR URL> [...]"
disable-model-invocation: true
allowed-tools: Bash(usr/bin/merge-queue *), Bash(usr/bin/pr-ready *), Bash(usr/bin/cleanup-merged *), Bash(usr/bin/refresh-main*), Bash(gh pr view *), Bash(jj *), mcp__((pray:linear_mcp_server))__GetCurrentUser, mcp__((pray:linear_mcp_server))__RetrieveEntities, mcp__((pray:linear_mcp_server))__UpdateIssue
---

# Merge pull requests: $ARGUMENTS

If `.claude/skill-notes/merge-pr.md` exists in this repository, read it first: its rules add to this skill and win where they differ.

Merge the PRs in `$ARGUMENTS` into their repo's default branch with one
`usr/bin/merge-queue` run, whether one PR or many. A bare `N` is in this
repository's own repo; `owner/repo#N` or a URL names another repo's PR, merged
only when its checkout is this one or a folder directly under a
`scripts.checkout_dirs` entry of `.claude/hooks/jj-gh-args.json` (else no
rebase and no refresh). One queue holds one repo's PRs: PRs in several repos
are one run per repo. Run every script from this repository's root.

## Core rules

1. **Only the main session merges, and only the PRs the user named.** Typing
   `/merge-pr` with the PRs names them. A PR found on the way (a stacked
   child, a companion PR) is not named: ASK. Subagents, teammates and other
   sessions never run `merge-queue` or `gh pr merge`; they stop at READY and
   hand back.
2. **`merge-queue` does the merging.** It merges only the PRs on its command
   line, each only on `pr-ready`'s `READY`, pinned to the head pr-ready
   checked (`--match-head-commit`, or the REST merge's `sha` when GraphQL
   fails), and confirms `MERGED` from GitHub. Do not merge by hand around it.
3. **Never merge on stale CI.** A PR behind the default branch is rebased,
   pushed and waited on by the queue before it merges.
4. **Mechanical work proceeds, judgement stops.** A clean rebase is the
   queue's. A conflict, failing CI, `BLOCKED` or a widened scope stops the
   queue at that PR: ASK.
5. **The main checkout moves once per batch**, after the queue, never per PR.

## 1. Gather and order

For each PR, `usr/bin/pr-ready <ref>` (read-only) to see the batch. Its exit:
`0` READY, `3` BEHIND, `2` NOT READY with the reasons on the last line, `1`
error.

| pr-ready says | Before the queue |
|---|---|
| `the PR is MERGED/CLOSED`, `draft` | Drop it from the batch, say so |
| `stacked on <branch>` | Its parent goes first, then retarget it (`gh api -X PATCH repos/<r>/pulls/<N> -f base=<default branch>`); if the parent is not in the batch, ASK |
| `CI check(s) failing`, `BLOCKED`, `no CI workflows` | ASK; leave it out unless the user says otherwise |
| `conflicts with <default branch> (DIRTY)` | Rebase it by hand first (step 3); the queue stops on DIRTY |
| `still running`, `no CI has run`, `BEHIND`, `READY` | Into the queue |

Order: a stacked PR after its parent; a PR that adds a CI job (a change in
`.github/workflows/`) last, so the rest land on known CI; otherwise as typed.
State the order and why; do not ask to approve it.

**Who rebases.** If another live session works in a PR's workspace, leave
that PR out of the queue and ask that session to rebase the branch onto the
default branch and push, and to reply when pushed; queue it after the reply.

## 2. Run the queue

```bash
usr/bin/merge-queue <ref> [<ref>...]
```

Run it as **one background command** and act on its exit notification: it
waits for CI after each rebase (`--wait MINUTES`, default 30). For each PR in
order it runs `pr-ready`; on `BEHIND` it fetches, rebases the PR's bookmark
onto the default branch in its jj workspace (searched in the jj-gh-args
`workspaces_dir`, if set, and the checkout's `tmp/ws-*`), or a new one there
when none holds the bookmark, checks for conflicts, pushes and waits; then
merges, confirms and runs `cleanup-merged`. After the queue, if anything
merged, it runs `refresh-main` once and shows its output. It runs
`pr-ready`, `cleanup-merged` and `refresh-main` from the main checkout's
`scripts.dir`, never from a workspace copy.

A rebase makes signed commits, which may raise signing prompts the user
approves; the queue retries a signing error twice, 60 s apart.

| Exit | Meaning |
|---|---|
| `0` | Every PR merged; the main checkout is on the new default branch |
| `2` | Stopped at the PR its `Stopped:` line names; `Left:` lists that PR and the rest, unmerged |
| `3` | Every PR merged, but `refresh-main` held back: give the user its `! jj -R … new 'commit_id(…)'` line as printed; do not run it for them |
| `1` | Error: show it |

The queue stops, naming the PR, at: `NOT READY` (failing CI, DIRTY,
BLOCKED, draft, stacked, CI not done within the wait), a rebase that
conflicts (undone), a local bookmark that is not the PR's head, two
workspaces holding the branch, a symlinked workspace folder, a head that
moved after its push, or a merge GitHub does not confirm. What merged before
the stop stays merged and still gets the one `refresh-main`.

## 3. After a stop

Name the PR, what stopped it and the options (see Stop and ask). A conflict
is resolved in the PR's workspace by the PR's author or with the user, never
silently:

```bash
jj -R <ws> git fetch
jj -R <ws> rebase -b <branch> -d main@origin
jj -R <ws> log -r 'main@origin..<branch> & conflicts()'   # must print nothing
jj -R <ws> git push --bookmark <branch>
```

Use the repo's real default branch for `main@origin`. Once fixed, run the
queue again with the PRs from `Left:`.

## 4. Tickets

The summary prints `Ticket: <id>` for each merged PR. First
`mcp__((pray:linear_mcp_server))__GetCurrentUser` (`organization.url`) must
return `((pray:linear_workspace_url))` (the ((pray:linear_workspace))
workspace); else stop and tell the user. Then, for each id,
`RetrieveEntities` (`{type: "Issue", id}`): found, and its status is not
already Done or Canceled, `UpdateIssue` with the issue's `id` and
`state: {type: "completed"}`; not found, it belongs to another tracker: leave
it to that project and say so. Ids with keys other than
`((pray:ticket_key))` that resolve in the workspace (older keys) are handled
the same way. No ticket: say so.

## 5. Report

```
★ Merged ─────────────────────────────────────
<owner/repo>#<N> <title> → <merge-commit-sha>

Linear: <id> → Done
Stopped: <owner/repo>#<N> — <reason>; left: <the rest>
Skipped: <owner/repo>#<N> — <reason>
Kept: <what cleanup-merged kept and why>
Main checkout: <moved | held back: the user runs ! jj -R … new 'commit_id(…)'>
─────────────────────────────────────────────────
```

Leave out the lines that do not apply. If the user said merge anyway over a
finding, say so plainly in the report.

## Stop and ask

Name the PR, what blocks it and the options:

- CI failing, before or after a rebase
- A rebase conflict, or a rebased range wider than the PR
- `BLOCKED`, or a repo with no CI
- A stacked PR whose parent is not in the batch
- The head moved and the new commits widen the PR's scope
- Any PR the user did not name

## Anti-patterns

| Don't | Because |
|---|---|
| Rebase every PR up front | Each merge makes the next one `BEHIND` again; the queue rebases each in turn |
| `gh pr merge` by hand next to the queue | The queue pins the head pr-ready checked and confirms it |
| `refresh-main` after each PR | Protected-file changes then ask the user for `jj new` once per merge; the queue runs it once |
| Run the queue from a subagent or teammate | The main session merges; agents hand back at READY |
| `rm -rf` a workspace by hand | `cleanup-merged` checks it holds nothing beyond the merged head |
