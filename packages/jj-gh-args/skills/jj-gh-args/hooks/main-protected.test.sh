#!/usr/bin/env bash
# Tests for main-protected.rb's command line with fake jj and git. No real repository.
set -uo pipefail

HELPER="$(cd "$(dirname "$0")" && pwd)/main-protected.rb"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/main-protected-test.XXXXXX")
TMP=$(cd "$TMP" && pwd -P)
trap 'rm -rf "$TMP"' EXIT
FAILURES=0

ROOT="$TMP/root"
FAKEDIR="$TMP/fake"
FAKEBIN="$TMP/bin"
mkdir -p "$ROOT/.claude/skills/s" "$FAKEDIR" "$FAKEBIN"
printf '{}\n' >"$ROOT/.claude/settings.json"
printf 'skill\n' >"$ROOT/.claude/skills/s/SKILL.md"
ln -s SKILL.md "$ROOT/.claude/skills/s/link"

cat >"$FAKEBIN/jj" <<'FAKE'
#!/usr/bin/env bash
for a in "$@"; do [[ "$a" == --revisions=* ]] && rev=${a#--revisions=}; done
f="$FAKEDIR/rev-${rev//[^a-z0-9@-]/_}"
[[ -e "$f" ]] || exit 1
cat "$f"
FAKE
cat >"$FAKEBIN/git" <<'FAKE'
#!/usr/bin/env bash
while (($#)) && [[ "$1" != --end-of-options ]]; do shift; done
[[ -e "$FAKEDIR/tree-$2" ]] || exit 1
cat "$FAKEDIR/tree-$2"
FAKE
chmod +x "$FAKEBIN/jj" "$FAKEBIN/git"
export FAKEDIR PATH="$FAKEBIN:$PATH"

blob() { printf 'blob %d\0%s' "${#1}" "$1" | sha1sum | cut -c1-40; }
A=$(printf 'a%.0s' {1..40}) B=$(printf 'b%.0s' {1..40}) C=$(printf 'c%.0s' {1..40}) D=$(printf 'd%.0s' {1..40})
SETTINGS=$(blob $'{}\n') SKILL=$(blob $'skill\n') LINK=$(blob SKILL.md)
# tree <commit> <settings blob> [link mode]
tree() {
  printf '%s\0' "100644 blob $2"$'\t'".claude/settings.json" "100644 blob $SKILL"$'\t'".claude/skills/s/SKILL.md" \
    "${3:-120000} blob $LINK"$'\t'".claude/skills/s/link" >"$FAKEDIR/tree-$1"
}
tree "$A" "$SETTINGS"
tree "$B" "$SETTINGS"
tree "$C" "$C"
tree "$D" "$SETTINGS"
rev() { printf '%s\n' "$2" >"$FAKEDIR/rev-$1"; }
rev @ "$A -"
rev "commit_id_${B}_" "$B -"
rev "commit_id_${C}_" "$C -"
rev "commit_id_${D}_" "$D c"

# expect <code> <name> <args...>
expect() {
  local want=$1 name=$2 out code
  shift 2
  out=$(ruby --disable-gems "$HELPER" "$@" 2>&1)
  code=$?
  if [[ $code -eq $want ]]; then
    printf 'ok - %s\n' "$name"
  else
    FAILURES=$((FAILURES + 1))
    printf 'not ok - %s: exit %s, want %s: %s\n' "$name" "$code" "$want" "$out" >&2
  fi
}

# expect_hint <yes|no> <name> <args...>: exit 1, with or without the placeholder hint.
expect_hint() {
  local want=$1 name=$2 out code has=no
  shift 2
  out=$(ruby --disable-gems "$HELPER" "$@" 2>&1)
  code=$?
  [[ "$out" == *"sandbox placeholder"*AGENTS.md* ]] && has=yes
  if [[ $code -eq 1 && $has == "$want" ]]; then
    printf 'ok - %s\n' "$name"
  else
    FAILURES=$((FAILURES + 1))
    printf 'not ok - %s: exit %s, hint %s, want 1 and %s: %s\n' "$name" "$code" "$has" "$want" "$out" >&2
  fi
}
EMPTY=$(blob '')
add_empty() { printf '%s\0' "100644 blob $EMPTY"$'\t'"$2" >>"$FAKEDIR/tree-$1"; }

expect 0 "disk matches @, symlink included" check-at "$ROOT"
expect 0 "a target with the same protected files" check-new "$ROOT" "$B"
expect 1 "a target that changes settings.json" check-new "$ROOT" "$C"
expect 1 "a conflicted target" check-new "$ROOT" "$D"
expect 2 "an unknown target" check-new "$ROOT" "$(printf 'f%.0s' {1..40})"
expect 2 "a short id" check-new "$ROOT" "${B:0:12}"
expect 2 "no command" bogus "$ROOT"

tree "$A" "$SETTINGS" 100644
expect 1 "a symlink where @ has a file" check-at "$ROOT"
tree "$A" "$SETTINGS"
chmod +x "$ROOT/.claude/settings.json"
expect 1 "an exec bit @ lacks" check-at "$ROOT"
chmod -x "$ROOT/.claude/settings.json"
mv "$ROOT/.claude/settings.json" "$TMP/settings.json"
expect 1 "a tracked file missing on disk" check-at "$ROOT"
expect_hint no "no placeholder hint for a file with content" check-at "$ROOT"
mv "$TMP/settings.json" "$ROOT/.claude/settings.json"
expect_hint no "no placeholder hint for a target that changes settings.json" check-new "$ROOT" "$C"

add_empty "$A" .bashrc
expect_hint yes "an empty file @ tracks, missing on disk, gets the hint" check-at "$ROOT"
mkdir "$ROOT/.bashrc"
expect_hint yes "an empty file @ tracks, a folder on disk, gets the hint" check-at "$ROOT"
rmdir "$ROOT/.bashrc"
: >"$ROOT/.bashrc"
expect 0 "an empty file @ tracks matches an empty file on disk" check-at "$ROOT"
expect_hint yes "a target without @'s empty file gets the hint" check-new "$ROOT" "$B"
rm "$ROOT/.bashrc"
tree "$A" "$SETTINGS"
printf 'x\n' >"$ROOT/.claude/skills/s/untracked"
expect 0 "an untracked file is ignored" check-at "$ROOT"

rev @ "$A c"
expect 1 "a conflicted @" check-at "$ROOT"
printf '%s -\n%s -\n' "$A" "$B" >"$FAKEDIR/rev-@"
expect 2 "@ resolving to two commits" check-at "$ROOT"
rm "$FAKEDIR/rev-@"
expect 2 "jj failing" check-at "$ROOT"

((FAILURES == 0)) || { printf '%d failed\n' "$FAILURES" >&2; exit 1; }
printf 'all passed\n'
