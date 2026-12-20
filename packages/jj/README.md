# 3dm4n/jj

A skill for version control with [jj](https://github.com/jj-vcs/jj) (Jujutsu,
colocated with git): the mental model, everyday commands, commit-message
conventions, bookmarks and push, retries for 1Password commit signing, and a
separate jj workspace for every agent that writes.

| Export | Type | Destination |
|---|---|---|
| `skill` | folder | `tree ".claude/skills"` |

Goes with `3dm4n/gh` (pull requests), and with `3dm4n/file-ticket` and
`3dm4n/linear-start` for Linear.

The skill reads `VCS` from `.project-tooling`, then `.project-tooling.local`;
`VCS=git` switches to plain git with the same commit conventions.

## Symbols

Declare every symbol in the consumer's `Prayfile`; pray fails the render on
an unknown one.

| Symbol | Meaning | Example |
|---|---|---|
| `ticket_key` | Ticket prefix used in the commit example | `ABC` |
| `jj_workspace_path` | Absolute path of one jj workspace, with `<name>` (its short scope) in it | `/work/ws/<repo>-<name>` |

```prayfile
source "3dm4n", git: "https://github.com/3dm4n/skills-and-prayers.git"

pray do
  ticket_key "ABC"
  jj_workspace_path "/work/ws/<repo>-<name>"
end

tree ".claude/skills" do
  pray "3dm4n/jj", "~> 1.0"
end
```

## Project notes

The skill tells the agent to read `.claude/skill-notes/jj.md` first when the
repo has one. Put repository-specific rules there; they win over the skill.

## Without pray

Copy `skills/jj/` into `.claude/skills/` and replace each `((pray:<symbol>))`
in `SKILL.md` by hand.
