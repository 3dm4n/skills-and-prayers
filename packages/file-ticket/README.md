# 3dm4n/file-ticket

A skill that files a Linear ticket through a Linear MCP server: confirm the
workspace, check for a duplicate, write a What/Why body, assess the priority,
pick only labels the team has, and put technical detail in comments.

| Export | Type | Destination |
|---|---|---|
| `skill` | folder | `tree ".claude/skills"` |

The title, body and comments format is in `3dm4n/issue-description`.
file-ticket depends on it, but pray renders only the packages a `Prayfile`
names: list it next to file-ticket.

Goes with `3dm4n/linear-start`, which starts work on a ticket. Tool names
(`SearchEntities`, `CreateIssue`, ...) are those of Linear's hosted MCP server,
`https://mcp.linear.app/mcp`.

## Symbols

Declare every symbol in the consumer's `Prayfile`; pray fails the render on
an unknown one.

| Symbol | Meaning | Example |
|---|---|---|
| `linear_mcp_server` | MCP server name; its tools are `mcp__<name>__*` | `linear` |
| `linear_workspace` | Workspace display name | `Example` |
| `linear_workspace_url` | URL the workspace check must return (`organization.url`) | `https://linear.app/example` |
| `linear_team` | Default team | `Platform` |
| `linear_team_key` | Its key | `ABC` |
| `linear_project` | Default project, by name | `Platform` |

```prayfile
source "3dm4n", git: "https://github.com/3dm4n/skills-and-prayers.git"

pray do
  linear_mcp_server "linear"
  linear_workspace "Example"
  linear_workspace_url "https://linear.app/example"
  linear_team "Platform"
  linear_team_key "ABC"
  linear_project "Platform"
end

tree ".claude/skills" do
  pray "3dm4n/file-ticket", "~> 2.0"
  pray "3dm4n/issue-description", "~> 1.0"
end
```

## Upgrading from 1.x

file-ticket 1.x carried the title, body and comments format. Add
`3dm4n/issue-description` to the `Prayfile`'s tree.

## Project notes

The skill tells the agent to read `.claude/skill-notes/file-ticket.md` first
when the repo has one. Put repository-specific rules there; they win over the
skill.

## Without pray

Copy `skills/file-ticket/` into `.claude/skills/` and replace each
`((pray:<symbol>))` in `SKILL.md` by hand. Copy `3dm4n/issue-description`'s
skill folder as well.
