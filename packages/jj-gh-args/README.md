# 3dm4n/jj-gh-args

A Claude Code `PreToolUse` hook, `jj-gh-args.sh`, that checks jj and gh calls
before they run outside the sandbox: subcommand allowlists, no config, tool,
alias or extension escapes, paths inside the repo, gh hosts on github.com,
no env prefixes, expansions, globs or `$(...)`, and a main checkout whose
protected files (`.claude/settings.json`, hooks, skills, ...) jj never
rewrites. A per-repo config can add `claude agents` and repo scripts that also
run outside the sandbox. Plus a skill that says how to rewrite a denied call
and how to set the hook up.

| Export | Type | Destination |
|---|---|---|
| `skill` | folder | `tree ".claude/skills"` |
| `hook` | file | `file: ".claude/hooks/jj-gh-args.sh"` |

```prayfile
source "3dm4n", git: "https://github.com/3dm4n/skills-and-prayers.git"

tree ".claude/skills" do
  pray "3dm4n/jj-gh-args", "~> 1.0"
end

pray "3dm4n/jj-gh-args", "~> 1.0", file: ".claude/hooks/jj-gh-args.sh"
```

No symbols.

## How it runs

The rendered `.claude/hooks/jj-gh-args.sh` runs the Ruby files in the skill
folder, `.claude/skills/jj-gh-args/hooks/jj-gh-args.rb` and
`main-protected.rb`, which pray verifies. A `jj-gh-args.rb` next to the `.sh`
is used only when the skill folder has none. It needs `ruby` (standard
library only), `jq`, and optionally `timeout`; without a working ruby it
blocks every call that names a tool.

Tests ship in the skill folder:
`bash .claude/skills/jj-gh-args/hooks/jj-gh-args.test.sh` and
`main-protected.test.sh`.

## Config

Each repo adds `.claude/hooks/jj-gh-args.json`, next to the hook. It is
required: a missing, malformed or invalid file blocks every Bash call, with
the file and the reason in the message. `{}` keeps every default. The keys
are in the skill's `SKILL.md`. An example for a repo with agent workspaces in
`Workspaces/`, checkouts in `Projects/` and two exempt scripts in `usr/bin`:

```json
{
  "name": "Home",
  "workspace_hint": "Workspaces/",
  "workspaces_dir": "Workspaces",
  "claude_agents": true,
  "scripts": {
    "dir": "usr/bin",
    "names": ["ready", "launch"],
    "checkout_flag": ["launch"],
    "checkout_dirs": ["Projects"],
    "permission_mode_flag": ["launch"],
    "permission_modes": ["auto", "acceptEdits", "default", "plan", "dontAsk"]
  }
}
```

## The consumer's part

- Register the hook in `.claude/settings.json` (the skill shows the entry).
  pray writes it without the executable bit, so run it as
  `bash "$CLAUDE_PROJECT_DIR"/.claude/hooks/jj-gh-args.sh`, or `chmod +x` it
  and commit it `100755` for the direct form.
- Exclude jj and gh (and any configured scripts) from the sandbox with
  `sandbox.excludedCommands`; the hook is what keeps them in bounds.
- Deny sandboxed writes to the checkout's `.git` and `.jj`
  (`sandbox.filesystem.denyWrite`), so a sandboxed command cannot race the
  hook's main-checkout checks.

## Without pray

Copy `skills/jj-gh-args/` into `.claude/skills/`, copy
`skills/jj-gh-args/hooks/jj-gh-args.sh` to `.claude/hooks/`, and add the
config there.
