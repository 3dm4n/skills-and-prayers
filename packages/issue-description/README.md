# 3dm4n/issue-description

The issue title, body and comments format: a one-sentence title, a body of
"What needs to be done" and "Why" only, and technical detail and design
options in comments, one per topic.

| Export | Type | Destination |
|---|---|---|
| `skill` | folder | `tree ".claude/skills"` |

Goes with `3dm4n/file-ticket`, which files the ticket and depends on this
package for its format. pray locks a dependency but renders only the
packages a `Prayfile` names, so list this package next to file-ticket.

No symbols.

```prayfile
source "3dm4n", git: "https://github.com/3dm4n/skills-and-prayers.git"

tree ".claude/skills" do
  pray "3dm4n/file-ticket", "~> 2.0"
  pray "3dm4n/issue-description", "~> 1.0"
end
```

## Project notes

The skill tells the agent to read `.claude/skill-notes/issue-description.md`
first when the repo has one. Put repository-specific rules there; they win
over the skill.

## Without pray

Copy `skills/issue-description/` into `.claude/skills/`.
