# 3dm4n/gh

A skill for pull requests and CI with the GitHub CLI: a PR from a jj bookmark,
safe body updates over REST, bounded CI waits, failing-job logs, and `-R` from
jj workspaces.

| Export | Type | Destination |
|---|---|---|
| `skill` | folder | `tree ".claude/skills"` |

The PR title and body format, and the `pr-body-format.sh` hook that enforces
it, are in `3dm4n/pr-description`. gh depends on it, but pray renders only
the packages a `Prayfile` names: list it next to gh. Goes with `3dm4n/jj`,
and with `3dm4n/linear-start`, whose plan the PR body folds in.

```prayfile
source "3dm4n", git: "https://github.com/3dm4n/skills-and-prayers.git"

tree ".claude/skills" do
  pray "3dm4n/gh", "~> 2.0"
  pray "3dm4n/pr-description", "~> 1.0"
end

pray "3dm4n/pr-description", "~> 1.0", file: ".claude/hooks/pr-body-format.sh"
```

gh has no symbols; `3dm4n/pr-description`'s README lists its own.

## Upgrading from 1.x

gh 1.x carried the body format and the hook. In the `Prayfile`, add
`3dm4n/pr-description` to the tree, and move a
`pray "3dm4n/gh", file: ".claude/hooks/pr-body-format.sh"` line to
`3dm4n/pr-description`. The hook keeps its path, so `.claude/settings.json`
does not change.

## Project notes

The skill tells the agent to read `.claude/skill-notes/gh.md` first when the
repo has one. Put repository-specific rules there; they win over the skill.

## Without pray

Copy `skills/gh/` into `.claude/skills/`, and copy `3dm4n/pr-description`'s
skill folder as well, per its README.
