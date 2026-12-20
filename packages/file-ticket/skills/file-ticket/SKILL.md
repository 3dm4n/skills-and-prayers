---
name: file-ticket
description: |
  File a Linear ticket in the ((pray:linear_workspace)) workspace (project ((pray:linear_project)) by default) with a concise What/Why body, an assessed priority and only labels the team has; technical detail and design options go in comments.
  TRIGGER when: the user asks to file, write, create or open a Linear ticket or issue; runs /file-ticket; or a finding in the session should become a ticket and the user agrees.
  SKIP when: starting work on an existing ticket (use linear-start); the user only wants a draft in chat.
argument-hint: "<what the ticket is about, plus any overrides: team, project, status, assignee, priority, labels>"
---

# File a Linear ticket: $ARGUMENTS

If `.claude/skill-notes/file-ticket.md` exists in this repository, read it first: its rules add to this skill and win where they differ.

All Linear calls go through the **`((pray:linear_mcp_server))`** MCP server
(`mcp__((pray:linear_mcp_server))__*`), never another Linear server, which may
be connected to a different workspace.

## Core rules

1. **Confirm the workspace first.** `GetCurrentUser` (`organization.url`)
   must return `((pray:linear_workspace_url))`. Anything else → stop and tell
   the user.
2. **Check for a duplicate** before writing anything.
3. **Never fabricate intent.** If the why is unclear, ASK.
4. **The body is two sections only**: What needs to be done, and Why. No file
   paths, stack traces, repro steps or options in it.
5. **Technical detail goes in comments**, one per topic, after the ticket exists.
6. **Never invent labels.** Only labels the team's `ListIssueLabels` returns.
7. **No hardcoded IDs.** Teams, statuses and labels are looked up by name.
8. **Explicit instructions win** over every default.

## Defaults

| Field | Default |
|---|---|
| Team | `((pray:linear_team))` (key `((pray:linear_team_key))`); if the request names another team, that one |
| Project | `((pray:linear_project))`, unless the request names another project or none |
| Status | The team's `Backlog` (or first status of type `backlog`) |
| Assignee | `me` |
| Priority | Assessed, see step 5 |

## Workflow

### 1. Confirm workspace and team

`GetCurrentUser` (rule 1); keep its user `id` for the assignee. Then
`ListTeams` with a `query` if the team is not obvious from the request. Find
the project's id with `SearchEntities` (`entityType: "Project"`); if the
project named does not exist, ASK before creating the ticket without one.

### 2. Check for a duplicate

`SearchEntities` with `entityType: "Issue"` and one or two `queries` of the
ticket's key terms; try a second phrasing if the first finds nothing. An open
ticket that covers it → stop and name it. One that covers part of it → ASK
whether to comment there.

### 3. Write the title

One sentence stating the problem or the change, naming the tool, skill, repo or
flow it concerns. No `Bug:` prefix — the label carries that.

### 4. Write the body

```markdown
### What needs to be done

[The outcome, in 1–3 sentences. What is true once this ticket is done.]

### Why

[The problem or need, in 1–3 sentences — from the user's explanation, not invented.]
```

### 5. Assess the priority

Skip when the request gives one. Otherwise the first matching row:

| Priority | When |
|---|---|
| 1 Urgent | Something in production is broken for its users, or data is lost or exposed |
| 2 High | Blocks daily work, or has a deadline within weeks |
| 3 Medium | A planned feature or a defect with a workaround that nobody is blocked on |
| 4 Low | Polish, rare edge cases, nice-to-have ideas |
| 0 No priority | Impact cannot be judged from the request |

State the chosen priority and a one-line reason in the report, not the ticket.

### 6. Pick the labels

`ListIssueLabels` with `view: {type: "Team", team: {key: ...}}` and
`limit: 50` (the default is 25). At most one **type** label (Bug, Feature,
Improvement, Chore — whichever exist) plus area labels that clearly apply;
three at most. Skip a label the team does not have.

### 7. Create

`CreateIssue` with `team` (`{key}`), `project` (`{id}`), `state`
(`{type: "backlog"}`), `assignee` (`{id}`), `priority`, `labels` (`{name}`
each), `title`, `description`. Keep the returned issue id for the comments.

### 8. Add comments

`PostComment` with `target: {type: "Issue", id}`, one per topic, only for what the session actually established:
technical detail (repo, paths, root cause, repro) and, when there is a real
design fork, options with a recommendation. Skip when there is nothing beyond
the body.

### 9. Report

```
★ Ticket ─────────────────────────────────────
<KEY>-<N> <title>
<url>

Project: <project> · Priority: <name> — <reason>
Labels: <labels> · Status: <status> · Comments: <count>
─────────────────────────────────────────────────
```

## Anti-patterns

| Don't | Why |
|-------|-----|
| Use another Linear server than `((pray:linear_mcp_server))` | It may be connected to a different workspace |
| File before searching | Duplicates split the discussion |
| Put paths, traces or options in the body | The body is for triage; detail belongs in comments |
| Two type labels | They are mutually exclusive |
| Invent a label | Only what `ListIssueLabels` returns exists |
