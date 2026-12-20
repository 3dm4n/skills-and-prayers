---
name: pr-description
description: |
  The pull request title and body format: Why/How sections, the ticket plan in a details block, no Summary or Test plan section.
  TRIGGER when: writing or editing a PR title or body; the pr-body-format hook blocked a PR body.
  SKIP when: commit messages (the commit-message skill); review comments.
---

# pr-description

If `.claude/skill-notes/pr-description.md` exists in this repository, read it first: its rules add to this skill and win where they differ.

## Rules

1. **Never fabricate intent.** When the why is unclear from the session, ASK.
2. **Never list files** or narrate code changes. GitHub shows the diff.
3. **No risks** unless the user named them. **No "Test plan" section.**
4. No Claude attribution in the title or body.
5. Do not write `#<number>` in prose unless the link is intended; it auto-links.

## The plan

Ticket id from the session or the bookmark →
`((pray:ticket_plan_path))`. None → omit the plan section.

## Body format

```markdown
### Why?

[The problem being solved — from the user's explanation, not invented.]

### How?

[High-level approach in 1–2 sentences.]

<details>
<summary>Implementation Plan</summary>

[Contents of ((pray:ticket_plan_path)). Omit the whole block if there is no plan.]

</details>
```

Optional, only when the user discussed them: `### Decisions`, `### Risks`.

## The hook

`.claude/hooks/pr-body-format.sh` blocks `gh pr create`, `gh pr edit --body*`
and `gh api .../pulls` writes whose body lacks `### Why?` and `### How?` or
carries a Summary or Test plan section. Its test sits next to a copy in
`hooks/`; the package README says how to wire it in.
