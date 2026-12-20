# skills-and-prayers

Shared agent skills and prayers: packages for [pray](https://github.com/kiskolabs/pray),
each also usable as a plain skill folder without pray.

## Use a package with pray

```prayfile
source "3dm4n", git: "https://github.com/3dm4n/skills-and-prayers.git"

tree ".claude/skills" do
  pray "3dm4n/permission-prompt-notification", "~> 1.0"
end

pray "3dm4n/permission-prompt-notification", "~> 1.0", file: ".claude/hooks/notify-permission-prompt.sh"
```

Then `pray plan`, `pray apply`, `pray verify`. Export selection follows the
destination: skill folders in `tree`, whole files with `file:`. A package with
more than one export of a kind needs `export:`. pray locks a package's
dependencies but renders only the packages the `Prayfile` names, so list
each one (gh and its `3dm4n/pr-description`, for example).

## Use a package without pray

Every package keeps its skill under
`packages/<name>/skills/<skill>/`. Copy that folder into your repo's
`.claude/skills/` (or `.agents/skills/`); its `SKILL.md` says what else to
copy or set up by hand.

## Package catalog

| Package | Exports | Summary |
|---|---|---|
| `3dm4n/permission-prompt-notification` | skill, file | Desktop notification when Claude Code waits on a permission prompt or for input |
| `3dm4n/jj` | skill | Jujutsu (jj) version control: commits, bookmarks, push, signing retries, a workspace per agent; goes with `3dm4n/commit-message` |
| `3dm4n/commit-message` | skill | Commit message conventions for any VCS |
| `3dm4n/gh` | skill | GitHub CLI for pull requests and CI; goes with `3dm4n/pr-description` |
| `3dm4n/pr-description` | skill, file | Pull request title and body format, plus a hook that enforces it |
| `3dm4n/file-ticket` | skill | File a Linear ticket with a What/Why body, an assessed priority and existing labels; goes with `3dm4n/issue-description` |
| `3dm4n/issue-description` | skill | Issue title, What/Why body and detail comments format |
| `3dm4n/linear-start` | skill | Start a Linear ticket: fetch it with comments, mark it In Progress, write the plan |
| `3dm4n/jj-gh-args` | skill, file | Hook that checks jj and gh arguments before they run outside the sandbox, plus a skill for it |
| `3dm4n/refresh-main` | skill, file | Put the main checkout on a fresh change on the latest default branch without losing work; goes with `3dm4n/jj-gh-args` |
| `3dm4n/cleanup-merged` | skill, file | After a merge, delete the PR's remote branch and its clean jj workspace; goes with `3dm4n/jj-gh-args` |
| `3dm4n/pr-ready` | skill, file | Read-only verdict on whether a PR can be squash-merged now: READY, BEHIND or NOT READY |
| `3dm4n/merge-queue` | skill, file | `/merge-pr`: squash-merge the named PRs in order, rebasing when behind, pinned to the checked head; goes with `3dm4n/jj-gh-args`, `3dm4n/pr-ready`, `3dm4n/cleanup-merged` and `3dm4n/refresh-main` |

Some packages take per-project values as pray symbols (`((pray:<name>))`):
declare each in the consumer's `Prayfile` `pray do` block, or pray fails the
render. Each package README lists its symbols. Without pray, replace them by
hand after copying the skill folder.

## Layout

```text
packages/<name>/          package source: <ns>-<name>.prayspec, README.md, skills/, exports
prayers/v1/               published catalog (index, metadata, .praypkg artifacts)
Prayfile                  publisher manifest: publish remote and the packages it publishes
Makefile                  check, publish, release
```

## Maintaining

Every published change bumps `spec.version` in the package's `.prayspec`.
`make check` runs the package tests, shellcheck, `ruby -wc` and a scan for home paths and
email addresses; `make release` also publishes the catalog. Commit
`prayers/v1/` with the change. Packages stay generic: no project, company or
personal names, credentials, or repository-specific paths.

## License

[MIT](LICENSE)
