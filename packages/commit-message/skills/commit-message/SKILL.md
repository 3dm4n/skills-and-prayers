---
name: commit-message
description: |
  Commit message conventions: a conventional type prefix or the ticket id, imperative mood, a body that says why, one concern per commit, no attribution. Any VCS.
  TRIGGER when: writing or rewording a commit message (jj describe/commit, git commit).
  SKIP when: PR titles and bodies (the pr-description skill).
---

# commit-message

If `.claude/skill-notes/commit-message.md` exists in this repository, read it first: its rules add to this skill and win where they differ.

- Conventional type prefix, or the Linear ticket id when there is one:
  `feat:`, `fix:`, `docs:`, `build:`, `ci:`, `refactor:`, `style:`, `perf:`,
  `test:`, `chore:`, `remove:` — or `<TICKET-ID>: Add …`.
- Imperative mood ("Add", not "Added"). Body explains **why**; the diff shows what.
- One concern per commit. No emojis. No exhaustive change lists.
- **Never** Claude attribution (`Co-Authored-By: Claude`, "Generated with Claude Code").
