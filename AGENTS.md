# AGENTS.md

A public distribution repo for pray packages ("prayers") and plain skills.

- Packages live in `packages/<name>/`: `3dm4n-<name>.prayspec`, `README.md`,
  the skill in `skills/<skill>/`, other exports beside it. List every
  packaged file in `spec.files`.
- Every package with a skill keeps that skill folder self-contained, so it
  can be copied into `.claude/skills/` without pray. A file export points at
  a file inside the skill folder rather than at a second copy, so the two
  never drift.
- A consumer can render at most one `file:` destination per package. A second
  file goes inside the skill folder, or into its own package.
- pray writes files without the executable bit, so a shipped script is run
  through its interpreter (`bash path/to/script.sh`), never directly.
  Exception: `refresh-main`, `cleanup-merged`, `pr-ready` and `merge-queue`
  render to `usr/bin/<name>`,
  which the consumer makes executable once and runs as that literal path,
  the form its sandbox exemption and the jj-gh-args hook match.
- Public repo: no personal, company, project or customer names, email
  addresses, home paths, credentials or repository-specific paths in
  packages. `make check-public` scans for paths and addresses; names need a
  read-through.
- Every published change bumps `spec.version`. `make check`, then
  `make publish` (signer `3dm4n`), then commit `prayers/v1/` with the change.
- Shell scripts: `#!/usr/bin/env bash`, `set -euo pipefail`,
  shellcheck-clean, a `*.test.sh` with fakes next to each script.
- Ruby files: standard library only, `ruby -wc` clean (`make rubycheck`),
  tested from a bash `*.test.sh`.
- Comments: only what the code cannot say, one or two lines.
