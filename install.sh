#!/usr/bin/env bash
# Install the zz-* subagent set into a target repository.
#
#   ./install.sh [target-repo] [--with-tests] [--dry-run] [--force]
#
# Installs four things, each of which uninstall.sh reverses exactly:
#
#   1. .claude/agents/zz-*.md          the six role definitions
#   2. .claude/hooks/zz-*.{sh,ps1}     the seven enforcement hooks
#   3. .claude/settings.json           our hook wiring, merged into whatever
#                                      is already there
#   4. CLAUDE.md                       the parent contract, between the
#                                      zz-claude-subagents markers
#
# It also writes .claude/zz-agents-manifest.json recording every file it owns
# and that file's hash at install time, so uninstall can tell an untouched file
# from one you edited.
#
# Re-running is safe: the installer strips its own previous wiring before
# merging, so it upgrades in place rather than duplicating.

set -euo pipefail

SOURCE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET=""
WITH_TESTS=0
DRY_RUN=0
FORCE=0

usage() {
  cat <<'USAGE'
Usage: ./install.sh [target-repo] [options]

  target-repo    Where to install. Defaults to the current directory.

Options:
  --with-tests   Also install .claude/hooks/tests/ (the hook test suites).
  --dry-run      Print what would change; write nothing.
  --force        Overwrite target files that differ from this source.
  -h, --help     This text.
USAGE
}

while [ $# -gt 0 ]; do
  case "$1" in
    --with-tests) WITH_TESTS=1 ;;
    --dry-run)    DRY_RUN=1 ;;
    --force)      FORCE=1 ;;
    -h|--help)    usage; exit 0 ;;
    -*)           printf 'error: unknown option %s\n\n' "$1" >&2; usage >&2; exit 2 ;;
    *)            [ -z "$TARGET" ] || { printf 'error: more than one target given\n' >&2; exit 2; }
                  TARGET="$1" ;;
  esac
  shift
done

[ -n "$TARGET" ] || TARGET="$PWD"

say()  { printf '%s\n' "$*"; }
step() { printf '  %s\n' "$*"; }
die()  { printf 'error: %s\n' "$*" >&2; exit 1; }

command -v jq >/dev/null 2>&1 || die "jq is required to merge .claude/settings.json.
The hooks themselves fail open without jq, but the installer cannot safely edit
JSON without it. Install jq and re-run."

[ -d "$SOURCE_DIR/.claude/agents" ] || die "run this from a clone of the zzClaudeAgents repo (no .claude/agents next to $0)"
[ -d "$TARGET" ] || die "target directory does not exist: $TARGET"
TARGET="$(cd "$TARGET" && pwd)"
[ "$TARGET" != "$SOURCE_DIR" ] || die "target is the source repo itself; nothing to do"

MANIFEST=".claude/zz-agents-manifest.json"
MARK_START="<!-- zz-claude-subagents:start -->"
MARK_END="<!-- zz-claude-subagents:end -->"

# Destination paths and source paths are the same, except the uninstallers,
# which ship into the target's .claude/ so removal never needs the network or
# a clone of this repo.
src_for() {
  case "$1" in
    .claude/zz-uninstall.sh)  printf 'uninstall.sh' ;;
    .claude/zz-uninstall.ps1) printf 'uninstall.ps1' ;;
    *) printf '%s' "$1" ;;
  esac
}

hash_of() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1
  else shasum -a 256 "$1" | cut -d' ' -f1; fi
}

say "Installing the zz-* subagent set"
say "  from: $SOURCE_DIR"
say "  into: $TARGET"
[ "$DRY_RUN" -eq 1 ] && say "  (dry run — nothing will be written)"
say ""

# ---------------------------------------------------------------- files ------
FILES=()
while IFS= read -r f; do FILES+=("$f"); done < <(
  cd "$SOURCE_DIR" && ls .claude/agents/zz-*.md .claude/hooks/zz-*.sh .claude/hooks/zz-*.ps1 2>/dev/null
)
if [ "$WITH_TESTS" -eq 1 ]; then
  while IFS= read -r f; do FILES+=("$f"); done < <(
    cd "$SOURCE_DIR" && ls .claude/hooks/tests/*.sh 2>/dev/null
  )
fi
# Last, so uninstall deletes them after everything they are responsible for.
FILES+=(".claude/zz-uninstall.sh" ".claude/zz-uninstall.ps1")

[ "${#FILES[@]}" -gt 0 ] || die "no zz-* files found under $SOURCE_DIR/.claude"

say "Files (${#FILES[@]}):"
CONFLICTS=0
for f in "${FILES[@]}"; do
  src="$SOURCE_DIR/$(src_for "$f")"; dst="$TARGET/$f"
  if [ -f "$dst" ] && ! cmp -s "$src" "$dst"; then
    if [ "$FORCE" -eq 1 ]; then step "overwrite  $f  (differs; --force)"
    else step "CONFLICT   $f  (exists and differs — re-run with --force to replace)"; CONFLICTS=$((CONFLICTS+1)); fi
  elif [ -f "$dst" ]; then step "unchanged  $f"
  else step "install    $f"
  fi
done
if [ "$CONFLICTS" -gt 0 ] && [ "$FORCE" -eq 0 ]; then
  say ""
  die "$CONFLICTS file(s) already exist and differ. Re-run with --force to replace them."
fi

if [ "$DRY_RUN" -eq 0 ]; then
  for f in "${FILES[@]}"; do
    mkdir -p "$TARGET/$(dirname "$f")"
    cp "$SOURCE_DIR/$(src_for "$f")" "$TARGET/$f"
    case "$f" in *.sh) chmod +x "$TARGET/$f" ;; esac
  done
fi

# ------------------------------------------------------------- settings ------
say ""
say "Wiring .claude/settings.json:"
SRC_HOOKS="$(jq -c '.hooks // {}' "$SOURCE_DIR/.claude/settings.json")"
TARGET_SETTINGS="$TARGET/.claude/settings.json"
[ -f "$TARGET_SETTINGS" ] || printf '{}\n' > /dev/null   # existence handled below

# Strip any previous zz wiring, then merge ours back in by matcher, so the
# user's own hooks are preserved and re-installing does not duplicate.
MERGE_PROGRAM='
def strip_zz:
  if has("hooks") then
    .hooks |= (
      with_entries(
        .value |= ( map(.hooks |= map(select((.command // "") | test("/\\.claude/hooks/zz-") | not)))
                  | map(select((.hooks // []) | length > 0)) )
      )
      | with_entries(select((.value | length) > 0))
    )
    | (if (.hooks | length) == 0 then del(.hooks) else . end)
  else . end;

def merge_group($g):
  if any(.[]; (.matcher // null) == ($g.matcher // null))
  then map(if (.matcher // null) == ($g.matcher // null) then .hooks += $g.hooks else . end)
  else . + [$g] end;

strip_zz
| . as $base
| reduce ($src | to_entries[]) as $ev (
    $base;
    .hooks[$ev.key] = (
      reduce $ev.value[] as $g ((.hooks[$ev.key] // []); merge_group($g))
    )
  )
'
if [ -f "$TARGET_SETTINGS" ]; then
  jq -e . "$TARGET_SETTINGS" >/dev/null 2>&1 || die ".claude/settings.json in the target is not valid JSON; fix or move it first"
  EXISTING_EVENTS="$(jq -r '[.hooks // {} | to_entries[] | .value[].hooks[].command] | map(select(test("/\\.claude/hooks/zz-") | not)) | length' "$TARGET_SETTINGS")"
  step "merging into existing settings.json (keeping $EXISTING_EVENTS non-zz hook entr$([ "$EXISTING_EVENTS" = "1" ] && echo y || echo ies))"
  NEW_SETTINGS="$(jq --argjson src "$SRC_HOOKS" "$MERGE_PROGRAM" "$TARGET_SETTINGS")"
else
  step "creating settings.json"
  NEW_SETTINGS="$(jq -n --argjson src "$SRC_HOOKS" '{} | '"$MERGE_PROGRAM")"
fi
ADDED="$(printf '%s' "$NEW_SETTINGS" | jq -r '[.hooks // {} | to_entries[] | .value[].hooks[].command] | map(select(test("/\\.claude/hooks/zz-"))) | length')"
step "$ADDED zz hook entries wired"
if [ "$DRY_RUN" -eq 0 ]; then
  mkdir -p "$TARGET/.claude"
  printf '%s\n' "$NEW_SETTINGS" > "$TARGET_SETTINGS"
fi

# ------------------------------------------------------------- CLAUDE.md -----
say ""
say "Parent contract in CLAUDE.md:"
BLOCK="$(awk -v s="$MARK_START" -v e="$MARK_END" '
  $0 ~ s {inb=1} inb {print} $0 ~ e {inb=0}
' "$SOURCE_DIR/CLAUDE.md")"
[ -n "$BLOCK" ] || die "could not find the $MARK_START block in $SOURCE_DIR/CLAUDE.md"

CLAUDE_MD="$TARGET/CLAUDE.md"
BLOCK_ACTION="append"
if [ -f "$CLAUDE_MD" ] && grep -qF "$MARK_START" "$CLAUDE_MD"; then
  BLOCK_ACTION="replace"
  step "replacing the existing zz-claude-subagents block"
elif [ -f "$CLAUDE_MD" ]; then
  step "appending the zz-claude-subagents block to your CLAUDE.md"
else
  step "creating CLAUDE.md with the zz-claude-subagents block"
fi

if [ "$DRY_RUN" -eq 0 ]; then
  # One code path for both cases: take the file without any existing block,
  # then append a fresh one. Replace and append differ only in what step one
  # removes.
  esc() { printf '%s' "$1" | sed 's/[][\\.*^$/]/\\&/g'; }
  tmp="$(mktemp)"
  if [ -f "$CLAUDE_MD" ]; then
    sed "/$(esc "$MARK_START")/,/$(esc "$MARK_END")/d" "$CLAUDE_MD" > "$tmp"
    # collapse trailing blank lines so we do not accumulate them on re-install
    while [ -s "$tmp" ] && [ -z "$(tail -n 1 "$tmp")" ]; do
      sed -i '$ d' "$tmp" 2>/dev/null || { head -n -1 "$tmp" > "$tmp.x" && mv "$tmp.x" "$tmp"; }
    done
    [ -s "$tmp" ] && printf '\n' >> "$tmp"
  fi
  printf '%s\n' "$BLOCK" >> "$tmp"
  mv "$tmp" "$CLAUDE_MD"
fi

# -------------------------------------------------------------- manifest -----
if [ "$DRY_RUN" -eq 0 ]; then
  VERSION="$(cd "$SOURCE_DIR" && git rev-parse --short HEAD 2>/dev/null || printf 'unknown')"
  {
    printf '{\n  "installer": "zz-claude-subagents",\n  "schemaVersion": 1,\n'
    printf '  "sourceCommit": "%s",\n' "$VERSION"
    printf '  "installedAt": "%s",\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf '  "claudeMdBlock": "zz-claude-subagents",\n'
    printf '  "settingsMarker": "/.claude/hooks/zz-",\n'
    printf '  "files": {\n'
    n=0
    for f in "${FILES[@]}"; do
      n=$((n+1))
      sep=","; [ "$n" -eq "${#FILES[@]}" ] && sep=""
      printf '    "%s": "%s"%s\n' "$f" "$(hash_of "$TARGET/$f")" "$sep"
    done
    printf '  }\n}\n'
  } > "$TARGET/$MANIFEST"
  jq -e . "$TARGET/$MANIFEST" >/dev/null || die "generated manifest is not valid JSON (this is a bug)"
fi

say ""
if [ "$DRY_RUN" -eq 1 ]; then
  say "Dry run complete. Nothing was written."
else
  say "Installed. Manifest: $MANIFEST"
  say ""
  say "Verify with /agents in Claude Code, or:"
  say "  ls $TARGET/.claude/agents/zz-*.md"
  say "Remove with (no network or clone needed):"
  say "  .claude/zz-uninstall.sh"
fi
