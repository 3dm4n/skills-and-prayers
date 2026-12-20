---
name: jj-gh-args
description: |
  The jj-gh-args PreToolUse hook checks every jj and gh call, and the claude and scripts a repo's config names, before they run outside Claude Code's sandbox; this skill says what it refuses, how to rewrite a refused call, and how to set the hook up.
  TRIGGER when: a Bash call was denied with a "jj-gh-args:" reason; setting up, configuring or checking the jj-gh-args hook or its jj-gh-args.json.
  SKIP when: ordinary jj or gh work that was not denied (the jj and gh skills cover it).
---

# jj-gh-args

`.claude/hooks/jj-gh-args.sh` runs before every Bash call. jj and gh usually
run outside the sandbox (`sandbox.excludedCommands`), so whatever they are
told to do, they do with the user's full rights. The hook parses the command
the way bash would, finds each jj, gh and configured call (chained, wrapped in
`env`/`timeout`/`nice`/..., quoted or brace-split), and denies one that:

- uses a jj or gh subcommand off its allowlist, such as `jj util exec`,
  `jj config set`, `jj config path` (it creates config files and folders),
  `jj unsign`, `gh alias`, `gh extension`, `gh auth token`, or a user alias
  (it can expand to anything);
- passes `--config*` or `--tool` to jj, or `--key` or `--ignore-immutable`
  to `jj sign` (`jj sign -r <revs>` is allowed everywhere, after the
  protected-file check on the main checkout);
- names a path outside the root (`-R`, `workspace add`, gh file flags,
  `@file` fields), or a gh host other than github.com;
- carries a `VAR=value` prefix, env options, a `$` expansion, an unquoted glob
  or brace, a `$(...)`, or sits next to a function, alias or variable
  definition, or after a `cd`;
- on the main checkout (the root itself) would load another revision's files:
  only reads, `describe`/`commit`, `sign -r <revs>`, bookmarks and tags,
  `git fetch`/`push` and `workspace add|forget|rename`, `new` on `@` and
  `squash` into `@` run there,
  and `new <rev>` / `rebase -r @ -o <rev>` need `<rev>` as a full
  `commit_id(<hex>)` whose protected files (`.claude/settings.json`,
  hooks, skills, ...) match. Every call there first checks that those files on
  disk match `@`.

A command that names none of the tools skips Ruby entirely.

## Rewriting a denied call

The reason says what to change. The usual fixes:

- One plain call per Bash command; no `VAR=` prefix, no `cd` first.
- `-R <path>` as its own word, with the path written out in full.
- Message and body text inline in single quotes (`-m '...'`, an apostrophe is
  `'\''`), or a file under the repo's `tmp/` passed with `--body-file`;
  never `$(cat ...)`.
- On the main checkout, run the `jj ... 'commit_id(<hex>)'` command the reason
  prints, or do the work in a workspace. When the reason says the user runs
  it, ask the user to run it with `! jj ...`.
- A subcommand that is not allowed at all: ask the user to run it.

## Config

The hook reads `jj-gh-args.json` next to itself (`.claude/hooks/`). Every key
is optional; `{}` keeps all defaults. A missing, malformed or invalid file
blocks every Bash call, with the file and the reason in the message, until
the user fixes it.

| Key | Type | Meaning | Default |
|---|---|---|---|
| `name` | string | The root's name in deny texts | basename of the root |
| `workspace_hint` | string | Where to work instead, in deny texts | `tmp/` |
| `workspaces_dir` | string | A project dir whose parent has this name counts as a workspace of the parent's parent | none |
| `claude_agents` | bool | Check `claude`: `claude agents` takes only `--json` | `false` |
| `scripts.dir` | string | Folder, relative to the root, of scripts that run outside the sandbox | none |
| `scripts.names` | array | Those scripts; only `<dir>/<name>` in the root runs, with no env prefix and paths inside the root | `[]` |
| `scripts.checkout_flag` | array | Scripts whose `-C` must be the root or a folder directly under `checkout_dirs` | `[]` |
| `scripts.checkout_dirs` | array | Folders, relative to the root, whose children `-C` may name | `[]` |
| `scripts.permission_mode_flag` | array | Scripts whose `--permission-mode` is checked | `[]` |
| `scripts.permission_modes` | array | Allowed modes; `bypassPermissions` is always refused | `[]` |

Names match `[A-Za-z0-9][A-Za-z0-9._-]*`; folders are relative, without `.`
or `..`; the two flag lists name only scripts in `names`.

## Setup

Register the hook in `.claude/settings.json`:

```json
{
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Bash",
        "hooks": [
          {
            "type": "command",
            "command": "bash \"$CLAUDE_PROJECT_DIR\"/.claude/hooks/jj-gh-args.sh",
            "timeout": 10
          }
        ]
      }
    ]
  }
}
```

The direct form, `"$CLAUDE_PROJECT_DIR"/.claude/hooks/jj-gh-args.sh`, works
when the file is committed executable (`100755`).

The hook runs `skills/jj-gh-args/hooks/jj-gh-args.rb` (and its
`main-protected.rb`) from this skill folder, and falls back to a
`jj-gh-args.rb` next to itself only when the skill folder has none.

Requirements: `ruby` on PATH (standard library only, run with
`--disable-gems`), `jq`, and optionally `timeout`. Without ruby, or when it
fails or takes over 5 seconds, every call that names a tool is blocked.

Tests: `bash .claude/skills/jj-gh-args/hooks/jj-gh-args.test.sh` and
`main-protected.test.sh`, with fakes only.
