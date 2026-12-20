# 3dm4n/cleanup-merged

A script, `usr/bin/cleanup-merged`, that cleans up after a merged pull
request: deletes its remote branch, forgets and deletes its jj workspace when
that holds nothing beyond the merged head, and prints its ticket id, plus a
skill that says when to run it and what its refusals and kept cases mean.

| Export | Type | Destination |
|---|---|---|
| `skill` | folder | `tree ".claude/skills"` |
| `script` | file | `file: "usr/bin/cleanup-merged"` |

```prayfile
source "3dm4n", git: "https://github.com/3dm4n/skills-and-prayers.git"

tree ".claude/skills" do
  pray "3dm4n/jj-gh-args", "~> 1.0"
  pray "3dm4n/cleanup-merged", "~> 1.0"
end

pray "3dm4n/jj-gh-args", "~> 1.0", file: ".claude/hooks/jj-gh-args.sh"
pray "3dm4n/cleanup-merged", "~> 1.0", file: "usr/bin/cleanup-merged"
```

No symbols. Depends on `3dm4n/jj-gh-args` (its config); pray renders only
the packages the `Prayfile` names, so list it too.

## What it does

`cleanup-merged [-R owner/repo] [-C <checkout>] [--dry-run] <PR>`, where
`<PR>` is `N`, `owner/repo#N` or a github.com PR URL:

1. Refuses (exit 2) unless GitHub says MERGED, and while an open PR is based
   on its branch.
2. Deletes the remote branch; keeps a fork's, the default branch, and one
   that moved past the merged head.
3. Forgets and deletes each jj workspace of the checkout, in `workspaces_dir`
   or in the checkout's own `tmp/ws-*`, that holds the PR's head or bookmark,
   only when its `@` is the merged head or an empty change on it and the
   PR's local bookmark is at the head. Symlinked entries and a symlinked
   `tmp/` are skipped; the current folder is kept.
4. Prints `Ticket: <id>` from the PR's title or branch.

Exit codes: 0 done, 1 error, 2 refused, 3 something was kept. Output lines
start with `Remote:`, `Workspace:`, `Ticket:`, `Kept:` (and `DRY RUN:`).

## Config

It reads two keys of the jj-gh-args config, `.claude/hooks/jj-gh-args.json`
of the main checkout. A missing or malformed file, a wrong type, a path that
is absolute or has an empty, `.` or `..` segment, or a symlinked
`workspaces_dir` is an error.

| Key | Effect |
|---|---|
| `workspaces_dir` | Scanned for the PR's workspaces; unset, only `tmp/ws-*` is |
| `scripts.checkout_dirs` | `-C` may name the own checkout or a folder directly under one of these; the checkout of another repo is looked for there, by its `origin` |

A jj-gh-args major release that renames these keys bumps this package's
major too.

## The consumer's part

- After the first render, `chmod +x usr/bin/cleanup-merged` and commit it
  `100755`; pray keeps the mode on later renders. Run it as the literal
  `usr/bin/cleanup-merged`: that is the form the sandbox exemption and the
  hook match.
- In `.claude/hooks/jj-gh-args.json`, add `cleanup-merged` to
  `scripts.names`, with `scripts.dir` set to `usr/bin`.
- In `.claude/settings.json`, `sandbox.excludedCommands` gets
  `"usr/bin/cleanup-merged *"`.
- Deny sandboxed writes to the checkout's `usr` folder
  (`sandbox.filesystem.denyWrite`, by absolute path), so nothing sandboxed
  can change or plant the script that runs outside the sandbox. Create
  `usr/bin` and add the deny before the first render reaches the main
  checkout: a deny on a missing path does nothing.
- `gh`, `jj`, `jq` and `ruby` on PATH.

Tests ship in the skill folder: `bash .claude/skills/cleanup-merged/bin/cleanup-merged.test.sh`
(needs `ruby` and `jq`). The skill folder's `bin/cleanup-merged.sh` is the
same file as the rendered script and is never run in place.

## Without pray

Copy `skills/cleanup-merged/` into `.claude/skills/`, copy
`skills/cleanup-merged/bin/cleanup-merged.sh` to `usr/bin/cleanup-merged` and
make it executable, and add the jj-gh-args config.
