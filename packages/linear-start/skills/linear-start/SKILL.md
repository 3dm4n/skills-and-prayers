---
name: linear-start
description: |
  Start work on a Linear ticket from the ((pray:linear_workspace)) workspace: fetch it with its comments, mark it In Progress, write the plan to ((pray:ticket_plan_path)), then begin implementing.
  TRIGGER when: the user runs /linear-start <TICKET-ID>, or asks to start, pick up or work on a specific Linear ticket.
  SKIP when: filing a new ticket (use file-ticket); only reading or summarising a ticket without starting work.
argument-hint: "<TICKET-ID>"
---

# Start Linear ticket: $ARGUMENTS

If `.claude/skill-notes/linear-start.md` exists in this repository, read it first: its rules add to this skill and win where they differ.

All Linear calls go through the **`((pray:linear_mcp_server))`** MCP server
(`mcp__((pray:linear_mcp_server))__*`), never another Linear server, which may
be connected to a different workspace.

## 1. Fetch the ticket

First `GetCurrentUser`: its `organization.url` must be
`((pray:linear_workspace_url))`; otherwise stop and tell the user.

Then, in parallel:

- `get_issue` with `includeRelations: true` — title, description, priority,
  team, project, linked and blocking issues.
- `list_comments` for the ticket — `get_issue` does not return comments, and
  decisions made after the ticket was written often live only there. Page with
  the cursor while `hasNextPage` is true.

## 2. Mark it In Progress

Statuses are per team: `list_issue_statuses` for the ticket's team, take the one
named `In Progress` (or the first of type `started`), then `save_issue` with
that `state`.

## 3. Summarise

Briefly, for the user:

- What needs to be done
- Acceptance criteria, if any
- Key context from comments
- Priority and blockers

## 4. Write the plan

Write `((pray:ticket_plan_path))`:

```markdown
# <TICKET-ID>: <title>

Linear: <ticket url>

## Goal

<one line>

## Approach

<numbered steps; phased if the work spans repositories>

## Files to change

<file — what changes; grouped by repository when there are several>

## Tests

<what coverage is needed and how it is run>

## Risks

<only real ones; omit the section if none>
```

If the approach has a genuine fork the ticket does not settle, ASK before
writing the plan.

## 5. Start working

Work through the plan step by step. Run the relevant tests before each
commit, not after every edit.
Version control follows the `jj` skill; the PR follows the `gh` skill, which
folds this plan into the PR body.
