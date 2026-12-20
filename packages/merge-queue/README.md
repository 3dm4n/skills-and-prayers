# 3dm4n/merge-queue

A script, `usr/bin/merge-queue`, that squash-merges the named pull requests
of one repo in order, plus the `/merge-pr` skill that orders the batch, runs
the queue, handles its stops and moves the Linear tickets to Done.

| Export | Type | Destination |
|---|---|---|
| `skill` | folder | `tree ".claude/skills"` (renders `.claude/skills/merge-pr/`) |
| `script` | file | `file: "usr/bin/merge-queue"` |

```prayfile
source "3dm4n", git: "https://github.com/3dm4n/skills-and-prayers.git"

pray do
  linear_mcp_server "linear"
  linear_workspace "Example"
  linear_workspace_url "https://linear.app/example"
  ticket_key "ABC"
end

tree ".claude/skills" do
  pray "3dm4n/jj-gh-args", "~> 1.0"
  pray "3dm4n/pr-ready", "~> 1.0"
  pray "3dm4n/cleanup-merged", "~> 1.0"
  pray "3dm4n/refresh-main", "~> 1.0"
  pray "3dm4n/merge-queue", "~> 1.0"
end

pray "3dm4n/jj-gh-args", "~> 1.0", file: ".claude/hooks/jj-gh-args.sh"
pray "3dm4n/pr-ready", "~> 1.0", file: "usr/bin/pr-ready"
pray "3dm4n/cleanup-merged", "~> 1.0", file: "usr/bin/cleanup-merged"
pray "3dm4n/refresh-main", "~> 1.0", file: "usr/bin/refresh-main"
pray "3dm4n/merge-queue", "~> 1.0", file: "usr/bin/merge-queue"
```

Depends on `3dm4n/jj-gh-args` (its config), `3dm4n/pr-ready`,
`3dm4n/cleanup-merged` and `3dm4n/refresh-main` (the scripts it runs). pray
renders only the packages the `Prayfile` names, so list all five. A change
to the output lines or exit codes of pr-ready or cleanup-merged bumps this
package too.

## Symbols

Used by the skill's ticket step. Declare every symbol in the consumer's
`Prayfile`; pray fails the render on an unknown one.

| Symbol | Meaning | Example |
|---|---|---|
| `linear_mcp_server` | MCP server name; its tools are `mcp__<name>__*` | `linear` |
| `linear_workspace` | Workspace display name | `Example` |
| `linear_workspace_url` | URL the workspace check must return (`organization.url`) | `https://linear.app/example` |
| `ticket_key` | The team's ticket key | `ABC` |

## What it does

`merge-queue [-R owner/repo] [--wait MINUTES] [--interval SECONDS] <PR>...`,
where each `<PR>` is `N`, `owner/repo#N` or a github.com PR URL, all in one
repo; a bare `N` is in `-R`, else `$GH_REPO`, else the repo of the checkout
the script lives in. For each PR in turn:

1. `pr-ready --wait MINUTES` (default 30) gives the verdict.
2. `BEHIND`: rebase the PR's bookmark onto the default branch in its jj
   workspace, push, wait until GitHub shows the pushed head (every 5 s, at
   most 2 minutes), then `pr-ready --wait` again. A signing error is retried
   twice, 60 s apart.
3. `READY`: `gh pr merge --squash --match-head-commit <head>` (REST merge
   pinned to `sha` when GraphQL fails), confirmed `MERGED`.
4. `cleanup-merged`; what it keeps is reported.

It stops at the first PR that is NOT READY, whose rebase conflicts (undone),
whose local bookmark is not the PR's head, or that does not merge, and
leaves the rest. After the queue, if anything merged, `refresh-main` runs
once, with `-C <checkout>` for another repo's checkout.

Exit codes: 0 all merged, 1 error, 2 stopped at a PR, 3 all merged but the
main checkout was held back. Summary lines start with `Merged:`, `Ticket:`,
`Kept:`, `Stopped:` and `Left:`.

### Workspaces

The PR's workspace is the one jj workspace of its checkout, in
`<root>/<workspaces_dir>/*` (when set) or in `<checkout>/tmp/ws-*`, whose `@`
holds the PR's bookmark; two holders stop the queue. With none, it makes
`<root>/<workspaces_dir>/<checkout name>-merge-<N>`, or without
`workspaces_dir` `<checkout>/tmp/ws-merge-<N>` (creating `tmp/`): the places
`cleanup-merged` cleans after the merge. A symlinked folder there, or an
existing entry at the new workspace's path, stops the PR, and a new
workspace must check out as the checkout's before anything is rebased.

## Config

It reads the jj-gh-args config, `.claude/hooks/jj-gh-args.json` of the main
checkout the script belongs to, never a workspace's copy. A missing or
malformed file, a wrong type, a path that is absolute or has an empty, `.`
or `..` segment, or a symlinked `workspaces_dir` is an error.

| Key | Effect |
|---|---|
| `scripts.dir` | Required. `pr-ready`, `cleanup-merged` and `refresh-main` run from `<root>/<scripts.dir>/`; each must be a regular executable file, and no segment of the folder a symlink |
| `workspaces_dir` | Searched for the PR's workspace, and where a new one goes; unset, only `<checkout>/tmp/ws-*` |
| `scripts.checkout_dirs` | The checkout of another repo is looked for in the folders directly under these, by its `origin`; without it, only this checkout's own repo is rebased and refreshed |

A jj-gh-args major release that renames these keys bumps this package's
major too.

## The consumer's part

- After the first render, `chmod +x` all four scripts (`usr/bin/merge-queue`,
  `usr/bin/pr-ready`, `usr/bin/cleanup-merged`, `usr/bin/refresh-main`) and
  commit them `100755`; pray keeps the mode on later renders. Run it as the
  literal `usr/bin/merge-queue`.
- In `.claude/hooks/jj-gh-args.json`, `scripts.names` lists all four, with
  `scripts.dir` set to `usr/bin`.
- In `.claude/settings.json`, `sandbox.excludedCommands` gets
  `"usr/bin/merge-queue *"` and the other three scripts' entries.
- Deny sandboxed writes to the checkout's `usr` folder
  (`sandbox.filesystem.denyWrite`, by absolute path) before the first render
  reaches the main checkout, so nothing sandboxed can change or plant a
  script that runs outside the sandbox.
- `gh`, `jj`, `jq` and `ruby` on PATH.

Tests ship in the skill folder: `bash .claude/skills/merge-pr/bin/merge-queue.test.sh`
(needs `ruby` and `jq`). The skill folder's `bin/merge-queue.sh` is the same
file as the rendered script and is never run in place.

## Project notes

The skill tells the agent to read `.claude/skill-notes/merge-pr.md` first
when the repo has one: who rebases a PR another session works on, which
repos a bare `N` and `owner/repo#N` mean there, old ticket keys.

## Without pray

Copy `skills/merge-pr/` into `.claude/skills/`, replace each
`((pray:<symbol>))` in `SKILL.md` by hand, copy
`skills/merge-pr/bin/merge-queue.sh` to `usr/bin/merge-queue` and make it
executable, set up the other three packages' scripts the same way, and add
the jj-gh-args config.
