# 3dm4n/gh

A skill for pull requests and CI with the GitHub CLI: a PR from a jj bookmark
with a `### Why?` / `### How?` body and the ticket plan, safe body updates
over REST, bounded CI waits, failing-job logs, and `-R` from jj workspaces.
Plus a Claude Code `PreToolUse` hook, `pr-body-format.sh`, that blocks
`gh pr create`, `gh pr edit --body*` and `gh api .../pulls` writes whose body
lacks `### Why?` and `### How?` or carries a Summary or Test plan section.

| Export | Type | Destination |
|---|---|---|
| `skill` | folder | `tree ".claude/skills"` |
| `hook` | file | `file: ".claude/hooks/pr-body-format.sh"` |

The hook's test ships inside the skill folder, next to a copy of the hook:
`bash .claude/skills/gh/hooks/pr-body-format.test.sh`. The hook needs `jq`.

Goes with `3dm4n/jj`, and with `3dm4n/linear-start`, whose plan the PR body
folds in.

## Symbols

Declare every symbol in the consumer's `Prayfile`; pray fails the render on
an unknown one.

| Symbol | Meaning | Example |
|---|---|---|
| `ticket_plan_path` | Where a ticket's plan lives | `docs/tasks/<TICKET-ID>/plan.md` |

```prayfile
source "3dm4n", git: "https://github.com/3dm4n/skills-and-prayers.git"

pray do
  ticket_plan_path "docs/tasks/<TICKET-ID>/plan.md"
end

tree ".claude/skills" do
  pray "3dm4n/gh", "~> 1.0"
end

pray "3dm4n/gh", "~> 1.0", file: ".claude/hooks/pr-body-format.sh"
```

pray writes the hook without the executable bit, so run it through bash in
`.claude/settings.json`:

```json
{
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Bash",
        "hooks": [
          {
            "type": "command",
            "command": "bash \"$CLAUDE_PROJECT_DIR\"/.claude/hooks/pr-body-format.sh",
            "timeout": 10
          }
        ]
      }
    ]
  }
}
```

## Project notes

The skill tells the agent to read `.claude/skill-notes/gh.md` first when the
repo has one. Put repository-specific rules there; they win over the skill.

## Without pray

Copy `skills/gh/` into `.claude/skills/`, replace each `((pray:<symbol>))` in
`SKILL.md` by hand, and copy `skills/gh/hooks/pr-body-format.sh` to
`.claude/hooks/`.
