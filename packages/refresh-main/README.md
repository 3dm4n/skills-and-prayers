# 3dm4n/refresh-main

A script, `usr/bin/refresh-main`, that fetches and puts a repository's main
checkout on a fresh empty change on top of the latest default branch, without
losing work in progress, plus a skill that says when to run it and what each
hold-back asks of the user. jj and git checkouts; `-C` refreshes another
checkout the repository manages.

| Export | Type | Destination |
|---|---|---|
| `skill` | folder | `tree ".claude/skills"` |
| `script` | file | `file: "usr/bin/refresh-main"` |

```prayfile
source "3dm4n", git: "https://github.com/3dm4n/skills-and-prayers.git"

tree ".claude/skills" do
  pray "3dm4n/jj-gh-args", "~> 1.0"
  pray "3dm4n/refresh-main", "~> 1.0"
end

pray "3dm4n/jj-gh-args", "~> 1.0", file: ".claude/hooks/jj-gh-args.sh"
pray "3dm4n/refresh-main", "~> 1.0", file: "usr/bin/refresh-main"
```

No symbols. Depends on `3dm4n/jj-gh-args`; pray renders only the packages
the `Prayfile` names, so list it too.

## What it does

- **jj**: `jj git fetch`, then `jj new` on `trunk()`'s commit id (by id, so
  no bookmark or tag can redirect it). A working copy with changes but no
  description and no bookmark is held back, fetched only.
- **git**: `git fetch origin`, `git checkout <default>`,
  `git pull --ff-only`. Uncommitted changes are held back, fetched only.
- **The own checkout** (the one the script lives in) always moves through
  jj. Before anything it holds back on a stale working copy (with the
  user's `jj workspace update-stale` line) and on protected files that
  differ on disk from `@`; before the move, on a default branch that
  changes protected files (with the user's `jj new 'commit_id(…)'` line).
  The check is jj-gh-args' `main-protected.rb`; without it the script stops.
- **Other checkouts** (`-C`) take their VCS from `VCS=` in
  `.project-tooling(.local)`, else `.jj`, and skip the protected check.

Exit codes: 0 on the default branch, 1 error, 3 held back.

## Config

It reads two keys of the jj-gh-args config, `.claude/hooks/jj-gh-args.json`
of the main checkout. A missing or malformed file, a wrong type, or a path
that is absolute or has an empty, `.` or `..` segment is an error.

| Key | Effect |
|---|---|
| `workspaces_dir` | A target under it is refused; it must not be a symlink |
| `scripts.checkout_dirs` | `-C` may name the own checkout or a folder directly under one of these |

The hook checks `-C` against the same `scripts.checkout_dirs`, given
`"checkout_flag": ["refresh-main"]`. A jj-gh-args major release that
renames these keys bumps this package's major too.

## The consumer's part

- After the first render, `chmod +x usr/bin/refresh-main` and commit it
  `100755`; pray keeps the mode on later renders. Run it as the literal
  `usr/bin/refresh-main`: that is the form the sandbox exemption and the
  hook match.
- In `.claude/hooks/jj-gh-args.json`, add `refresh-main` to `scripts.names`
  and `scripts.checkout_flag`, with `scripts.dir` set to `usr/bin`.
- In `.claude/settings.json`, `sandbox.excludedCommands` gets
  `"usr/bin/refresh-main"` and `"usr/bin/refresh-main *"`.
- Deny sandboxed writes to the checkout's `usr` folder
  (`sandbox.filesystem.denyWrite`, by absolute path), so nothing sandboxed
  can change or plant the script that runs outside the sandbox. Create
  `usr/bin` and add the deny before the first render reaches the main
  checkout: a deny on a missing path does nothing.

Tests ship in the skill folder: `bash .claude/skills/refresh-main/bin/refresh-main.test.sh`
(needs `ruby`). The skill folder's `bin/refresh-main.sh` is the same file as
the rendered script and is never run in place.

## Without pray

Copy `skills/refresh-main/` into `.claude/skills/`, copy
`skills/refresh-main/bin/refresh-main.sh` to `usr/bin/refresh-main` and make
it executable, and set up `3dm4n/jj-gh-args` the same way.
