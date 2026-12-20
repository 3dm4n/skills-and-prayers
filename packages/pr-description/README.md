# 3dm4n/pr-description

The pull request title and body format: a `### Why?` / `### How?` body with
the ticket plan folded into a details block, and no Summary or Test plan
section. Plus a Claude Code `PreToolUse` hook, `pr-body-format.sh`, that
blocks `gh pr create`, `gh pr edit --body*` and `gh api .../pulls` writes
whose body lacks `### Why?` and `### How?` or carries a Summary or Test plan
section.

| Export | Type | Destination |
|---|---|---|
| `skill` | folder | `tree ".claude/skills"` |
| `hook` | file | `file: ".claude/hooks/pr-body-format.sh"` |

The hook's test ships inside the skill folder, next to a copy of the hook:
`bash .claude/skills/pr-description/hooks/pr-body-format.test.sh`. The hook
needs `jq`.

Goes with `3dm4n/gh`, which opens and updates the PR and depends on this
package, and with `3dm4n/linear-start`, whose plan the body folds in. pray
locks a dependency but renders only the packages a `Prayfile` names, so list
this package next to gh.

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
  pray "3dm4n/gh", "~> 2.0"
  pray "3dm4n/pr-description", "~> 1.0"
end

pray "3dm4n/pr-description", "~> 1.0", file: ".claude/hooks/pr-body-format.sh"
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

The skill tells the agent to read `.claude/skill-notes/pr-description.md`
first when the repo has one. Put repository-specific rules there; they win
over the skill.

## Without pray

Copy `skills/pr-description/` into `.claude/skills/`, replace each
`((pray:<symbol>))` in `SKILL.md` by hand, and copy
`skills/pr-description/hooks/pr-body-format.sh` to `.claude/hooks/`.
