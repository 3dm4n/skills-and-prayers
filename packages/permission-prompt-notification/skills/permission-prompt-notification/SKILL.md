---
name: permission-prompt-notification
description: |
  Set up, or check, a desktop notification that fires when Claude Code stops for a permission prompt or waits for input, so a session in a background terminal is not left waiting unseen.
  TRIGGER when: the user asks for a notification when Claude needs permission or input; asks to set up or check the notify-permission-prompt hook; a repo has `.claude/hooks/notify-permission-prompt.sh` but no notification ever appears.
  SKIP when: the user wants notifications for other events (task done, errors); the session runs in the cloud, where no desktop exists.
---

# Permission-prompt notification

A `Notification` hook that raises a desktop notification whenever Claude Code
shows a permission prompt or waits for input. The title names the folder, the
session name and the agent, so you can tell which of several sessions is
waiting.

- macOS: `osascript` (built in).
- Linux: `notify-send` (from `libnotify`, e.g. the `libnotify-bin` package).
- Neither present: the hook does nothing. It always exits 0 and never blocks
  Claude Code.
- Needs `jq` to read the hook input; without it the notification still
  appears with a generic title.

## Files

The hook goes to `.claude/hooks/notify-permission-prompt.sh`. The settings
entry runs it with `bash`, so it needs no executable bit. Its test,
`hooks/notify-permission-prompt.test.sh`, stays in this skill folder and
tests the copy of the hook next to it.

**With pray**, add to the repo's `Prayfile`, then `pray plan`, `pray apply`,
`pray verify`:

```prayfile
source "3dm4n", git: "https://github.com/3dm4n/skills-and-prayers.git"

tree ".claude/skills" do
  pray "3dm4n/permission-prompt-notification", "~> 1.0"
end

pray "3dm4n/permission-prompt-notification", "~> 1.0", file: ".claude/hooks/notify-permission-prompt.sh"
```

**Without pray**, copy this skill folder to `.claude/skills/`, then copy
`hooks/notify-permission-prompt.sh` to `.claude/hooks/`.

## The settings entry

Neither pray nor an agent should edit `.claude/settings.json`: Claude Code
treats it as protected, and a hook entry decides what runs on your machine.
Add this entry under `"hooks"` yourself, or merge it into an existing
`"Notification"` list:

```json
"Notification": [
  {
    "matcher": "permission_prompt|agent_needs_input",
    "hooks": [
      {
        "type": "command",
        "command": "bash \"$CLAUDE_PROJECT_DIR\"/.claude/hooks/notify-permission-prompt.sh",
        "timeout": 10
      }
    ]
  }
]
```

Claude Code reads hook settings at session start: restart open sessions, or
review the change in `/hooks`.

## Check that it is wired up

Run each step from the repo root and report what fails, with the fix. Do not
edit `.claude/settings.json`; give the user the entry above instead.

1. **Script present.**
   `test -f .claude/hooks/notify-permission-prompt.sh`. Then
   `cmp .claude/hooks/notify-permission-prompt.sh .claude/skills/permission-prompt-notification/hooks/notify-permission-prompt.sh`
   (use the skill's actual folder): a difference means the two copies are
   out of step, so step 4 tests the wrong script.
2. **Settings entry present.**
   `jq '.hooks.Notification' .claude/settings.json` must list an entry with
   matcher `permission_prompt|agent_needs_input` whose command is exactly
   `bash "$CLAUDE_PROJECT_DIR"/.claude/hooks/notify-permission-prompt.sh`
   and timeout 10. A command without the leading `bash` fails, since the
   hook file has no executable bit. Also check
   `.claude/settings.local.json` and `~/.claude/settings.json` when the
   project file has none: an entry in any of them works.
3. **Tools.** `command -v jq`, and `command -v osascript` (macOS) or
   `command -v notify-send` (Linux). No notifier means no notification.
4. **Tests.**
   `bash .claude/skills/permission-prompt-notification/hooks/notify-permission-prompt.test.sh`.
   It uses fakes and shows nothing on screen.
5. **Live check.** Ask the user before running it, since it raises a real
   notification:
   `printf '{"cwd":"%s","message":"Test notification"}' "$PWD" | bash .claude/hooks/notify-permission-prompt.sh`
   On Linux with no notification daemon (a headless box, some SSH sessions)
   the command succeeds and nothing shows.

Report one line per step: ok, or what is missing and the fix.
