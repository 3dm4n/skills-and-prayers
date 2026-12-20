# 3dm4n/linear-start

A skill that starts work on a Linear ticket through a Linear MCP server:
confirm the workspace, fetch the ticket with its comments, mark it In
Progress, write the plan, then work through it.

| Export | Type | Destination |
|---|---|---|
| `skill` | folder | `tree ".claude/skills"` |

Goes with `3dm4n/file-ticket`, and with `3dm4n/jj` and `3dm4n/gh`, which the
skill hands version control and the PR to, and `3dm4n/pr-description`, whose
PR body folds the plan in. Tool names (`RetrieveEntities`,
`UpdateIssue`, ...) are those of Linear's hosted MCP server,
`https://mcp.linear.app/mcp`.

## Symbols

Declare every symbol in the consumer's `Prayfile`; pray fails the render on
an unknown one.

| Symbol | Meaning | Example |
|---|---|---|
| `linear_mcp_server` | MCP server name; its tools are `mcp__<name>__*` | `linear` |
| `linear_workspace` | Workspace display name | `Example` |
| `linear_workspace_url` | URL the workspace check must return (`organization.url`) | `https://linear.app/example` |
| `ticket_plan_path` | Where a ticket's plan is written | `docs/tasks/<TICKET-ID>/plan.md` |

```prayfile
source "3dm4n", git: "https://github.com/3dm4n/skills-and-prayers.git"

pray do
  linear_mcp_server "linear"
  linear_workspace "Example"
  linear_workspace_url "https://linear.app/example"
  ticket_plan_path "docs/tasks/<TICKET-ID>/plan.md"
end

tree ".claude/skills" do
  pray "3dm4n/linear-start", "~> 1.0"
end
```

## Project notes

The skill tells the agent to read `.claude/skill-notes/linear-start.md` first
when the repo has one. Put repository-specific rules there; they win over the
skill.

## Without pray

Copy `skills/linear-start/` into `.claude/skills/` and replace each
`((pray:<symbol>))` in `SKILL.md` by hand.
