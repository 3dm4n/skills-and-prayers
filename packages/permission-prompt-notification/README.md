# 3dm4n/permission-prompt-notification

A Claude Code `Notification` hook that raises a desktop notification
(`osascript` on macOS, `notify-send` on Linux) when a session stops for a
permission prompt or waits for input, plus a skill that gives the
`.claude/settings.json` entry and checks the setup.

| Export | Type | Destination |
|---|---|---|
| `skill` | folder | `tree ".claude/skills"` |
| `hook` | file | `file: ".claude/hooks/notify-permission-prompt.sh"` |

The hook's test ships inside the skill folder, next to a copy of the hook.

The skill folder `skills/permission-prompt-notification/` also works without
pray: copy it into `.claude/skills/`. Its `SKILL.md` has the Prayfile lines,
the manual steps and the settings entry, which you add by hand.
