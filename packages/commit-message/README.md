# 3dm4n/commit-message

Commit message conventions for any VCS: a conventional type prefix or the
ticket id, imperative mood, a body that says why, one concern per commit, no
emojis and no attribution.

| Export | Type | Destination |
|---|---|---|
| `skill` | folder | `tree ".claude/skills"` |

Goes with `3dm4n/jj`, which depends on it for the message format. pray locks
a dependency but renders only the packages a `Prayfile` names, so list this
package next to jj. A repo on plain git can take it alone.

No symbols.

```prayfile
source "3dm4n", git: "https://github.com/3dm4n/skills-and-prayers.git"

tree ".claude/skills" do
  pray "3dm4n/jj", "~> 2.0"
  pray "3dm4n/commit-message", "~> 1.0"
end
```

## Project notes

The skill tells the agent to read `.claude/skill-notes/commit-message.md`
first when the repo has one. Put repository-specific rules there; they win
over the skill.

## Without pray

Copy `skills/commit-message/` into `.claude/skills/`.
