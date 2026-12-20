---
name: gh
description: |
  Use the GitHub CLI (gh 2.45 here) for pull requests and CI: create a PR from a jj bookmark with the Why/How body and the ticket plan, update a PR body safely, wait on CI without silent-failure loops, fetch failing-job logs, and run gh from jj workspaces with -R.
  TRIGGER when: the user asks to open, create or update a PR, or runs /create-pr; about to run `gh pr create`, `gh pr edit`, `gh pr merge` or a CI wait; fetching CI logs; running gh from a jj workspace.
  SKIP when: plain read-only `gh pr list` / `gh pr view --json` / `gh repo view` calls.
allowed-tools:
  - Bash(gh *)
  - Bash(jq *)
  - Bash(jj *)
  - Bash(git *)
  - Bash(cat *)
  - Read
  - Write
---

# gh

If `.claude/skill-notes/gh.md` exists in this repository, read it first: its rules add to this skill and win where they differ.

The installed gh is the Ubuntu-packaged **2.45.0**. Several flags in current gh
docs do not exist here; check `gh <cmd> --help` before relying on one.

## Creating a PR

### Rules

1. **Never fabricate intent.** When the why is unclear from the session, ASK.
2. **Never list files** or narrate code changes. GitHub shows the diff.
3. **No risks** unless the user named them. **No "Test plan" section.**
4. No Claude attribution in the title or body.
5. Do not write `#<number>` in prose unless the link is intended; it auto-links.

### Steps

1. **State.** `jj log --limit 5`, `jj status`. Describe `@` if it has no message
   (`jj` skill conventions).
2. **Bookmark and push.** `jj bookmark create <branch> -r @` (or `-r @-` if `@`
   is empty), then `jj git push --bookmark <branch>`.
3. **Read the change.** Base is the default branch
   (`gh repo view --json defaultBranchRef`, read the name from the JSON).
   `jj log -r 'main@origin..@'` and `jj diff -r 'main@origin..@'`.
4. **Find the plan.** Ticket id from the session or the bookmark →
   `((pray:ticket_plan_path))`. None → omit the plan section.
5. **Propose the title and body** and confirm with the user when the intent came
   from your reading rather than their words.
6. **Create.** Write the body to a scratch file under the checkout's `tmp/`,
   then:

   ```bash
   gh pr create --base main --head <branch> --title "<title>" --body-file <file>
   ```

   `--head` is required: jj leaves HEAD detached, so gh cannot infer the branch.

### Body format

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

### Result

```
* Pull Request ───────────────────────────────
<PR URL>

<title>

<Why and How sections only>
─────────────────────────────────────────────────
```

## Updating a PR

`gh pr edit <N> --title … --body-file <file>` works on repos without a
Projects (classic) attachment. If it fails with a "Projects (classic) is being
deprecated" GraphQL error, use REST instead:

```bash
jq -Rs '{body: .}' < <body-file> | gh api -X PATCH repos/<owner>/<repo>/pulls/<N> --input -
gh api -X PATCH repos/<owner>/<repo>/pulls/<N> -f title="..."
```

`jq -Rs` turns any content (backticks, `$`, non-ASCII) into one JSON string.
Confirm with `gh pr view <N> --json title,body`.

## JSON output

Use `gh … --json <fields>` without `--jq` and read the JSON. A `--jq`/`-q`
filter with `[]`, `{}`, `*` or a dotted path, quoted or not, opens a
permission prompt.

## From a jj workspace: `-R`

A jj workspace other than the main checkout has no `.git`, so gh fails with
"not a git repository". Pass `-R <owner>/<repo>` on every call (or export
`GH_REPO`). `gh api` takes the repo in its path instead.

## Waiting on CI

`gh pr checks --json` does **not exist** in 2.45 (added in 2.47). In a poll loop
with `2>/dev/null` it fails silently and the loop reports "done" at once:

```bash
# WRONG — ends immediately while CI still runs
while gh pr checks <N> --json bucket 2>/dev/null | grep -q pending; do sleep 30; done
```

Use instead:

| Need | Command |
|---|---|
| Blocking, bounded wait | `timeout 30m gh pr checks <N> --watch --interval 20` (one background command) |
| Status as JSON | `gh pr view <N> --json statusCheckRollup` |
| Count pending | `gh pr checks <N> \| awk -F'\t' '$2=="pending"' \| wc -l` |

`gh pr checks` exits 1 both when a check failed **and** when there are no
checks; read the output, not only the exit code.

## Failing CI logs

`gh run view <id> --log-failed` can return nothing. The REST endpoint is reliable:

```bash
# Failing jobs: the link's last path segment is the job id
gh pr checks <N> | awk -F'\t' '$2=="fail" {n=split($4,p,"/"); print p[n], $1}'
gh api repos/<owner>/<repo>/actions/jobs/<JOB_ID>/logs | grep -nE 'Error|FAIL|expected' | head -40
```

## Merging

Never merge unless the user asks. A merge is a squash merge pinned to the full
head SHA (`--match-head-commit`), confirmed with `gh pr view <N> --json
state,mergeCommit`. Subagents never merge.

## Anti-patterns

| Don't | Because |
|-------|---------|
| `gh pr create` without `--head` under jj | gh cannot see the branch behind a detached HEAD |
| Inline heredoc bodies with code blocks | Quoting breaks; use `--body-file` or `jq -Rs` |
| `gh … --json … 2>/dev/null` in a loop condition | An unsupported flag becomes "no matches" and ends the wait |
| An unbounded `--watch` | Wrap it in `timeout` |
| Re-running a failed gh command verbatim | It fails the same way; switch to `gh api` |
| gh from a jj workspace without `-R` | "not a git repository" |
