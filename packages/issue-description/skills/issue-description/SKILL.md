---
name: issue-description
description: |
  The issue title, body and comments format: a one-sentence title, a body of What needs to be done and Why only, technical detail and design options in comments.
  TRIGGER when: writing or editing an issue's title, body or detail comments.
  SKIP when: PR bodies (the pr-description skill); implementation plans.
---

# issue-description

If `.claude/skill-notes/issue-description.md` exists in this repository, read it first: its rules add to this skill and win where they differ.

## Rules

1. **Never fabricate intent.** If the why is unclear, ASK.
2. **The body is two sections only**: What needs to be done, and Why. No file
   paths, stack traces, repro steps or options in it.
3. **Technical detail goes in comments**, one per topic, after the ticket exists.

## Title

One sentence stating the problem or the change, naming the tool, skill, repo or
flow it concerns. No `Bug:` prefix — the label carries that.

## Body

```markdown
### What needs to be done

[The outcome, in 1–3 sentences. What is true once this ticket is done.]

### Why

[The problem or need, in 1–3 sentences — from the user's explanation, not invented.]
```

## Comments

One per topic, only for what the session actually established:
technical detail (repo, paths, root cause, repro) and, when there is a real
design fork, options with a recommendation. Skip when there is nothing beyond
the body.

## Anti-patterns

| Don't | Why |
|-------|-----|
| Put paths, traces or options in the body | The body is for triage; detail belongs in comments |
