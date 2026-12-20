# 3dm4n/pr-ready

A script, `usr/bin/pr-ready`, that says whether one pull request can be
squash-merged now, read-only, plus a skill that says when to run it and what
its verdicts mean. `3dm4n/merge-queue` runs it before every merge.

| Export | Type | Destination |
|---|---|---|
| `skill` | folder | `tree ".claude/skills"` |
| `script` | file | `file: "usr/bin/pr-ready"` |

```prayfile
source "3dm4n", git: "https://github.com/3dm4n/skills-and-prayers.git"

tree ".claude/skills" do
  pray "3dm4n/pr-ready", "~> 1.0"
end

pray "3dm4n/pr-ready", "~> 1.0", file: "usr/bin/pr-ready"
```

No symbols, no config, no dependencies.

## What it does

`pr-ready [-R owner/repo] [--wait MINUTES] [--interval SECONDS] [--allow-no-ci] <PR>`,
where `<PR>` is `N` (in `-R`, else `$GH_REPO`, else the repo of the checkout
the script lives in), `owner/repo#N` or a github.com PR URL. It never
merges, pushes or edits. The last line is the verdict:

| Verdict | Exit | Meaning |
|---|---|---|
| `READY — #N can merge at <sha>` | 0 | Open, not a draft, on the default branch, CI green at the head, up to date, merge state CLEAN or HAS_HOOKS; the line before is `Command: gh pr merge N --repo R --squash --match-head-commit <sha>` |
| `BEHIND — …` | 3 | Only behind the default branch: rebase, push, run it again |
| `NOT READY — <reasons>` | 2 | Closed, draft, stacked, failing CI, DIRTY, BLOCKED, CI pending or not run, no CI configured |
| (error) | 1 | |

CI is the head's check rollup; a re-run check keeps only its newest row,
skipped and neutral ones pass, zero rows is not green. `--allow-no-ci`
accepts a repo with no workflows at all. `--wait MINUTES` re-reads while CI
is pending or not started, or the merge state is not computed, every
`--interval` seconds (default 20).

The lines `PR #N (owner/repo): <title>`, `Head:    <sha> (<branch> -> <base>)`
and the verdict lines are read by `3dm4n/merge-queue`: a change to them bumps
that package too.

## The consumer's part

- After the first render, `chmod +x usr/bin/pr-ready` and commit it
  `100755`; pray keeps the mode on later renders. Run it as the literal
  `usr/bin/pr-ready`: `gh` needs the user's credentials, outside the sandbox.
- With `3dm4n/jj-gh-args`, add `pr-ready` to `scripts.names` in
  `.claude/hooks/jj-gh-args.json`, with `scripts.dir` set to `usr/bin`.
- In `.claude/settings.json`, `sandbox.excludedCommands` gets
  `"usr/bin/pr-ready *"`.
- Deny sandboxed writes to the checkout's `usr` folder
  (`sandbox.filesystem.denyWrite`, by absolute path), so nothing sandboxed
  can change or plant the script that runs outside the sandbox.
- `gh` and `jq` on PATH.

Tests ship in the skill folder: `bash .claude/skills/pr-ready/bin/pr-ready.test.sh`
(needs `jq`). The skill folder's `bin/pr-ready.sh` is the same file as the
rendered script and is never run in place.

## Without pray

Copy `skills/pr-ready/` into `.claude/skills/`, copy
`skills/pr-ready/bin/pr-ready.sh` to `usr/bin/pr-ready` and make it
executable.
