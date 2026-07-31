#!/usr/bin/env bash
# Remove the zz-* subagent set from a target repository.
#
#   ./uninstall.sh [target-repo] [--dry-run] [--force] [--keep-modified]
#
# Reverses install.sh exactly:
#
#   1. deletes the .claude/agents/zz-*.md and .claude/hooks/zz-* files it owns
#   2. strips only the zz hook entries from .claude/settings.json, leaving your
#      own hooks and every other setting untouched
#   3. removes the zz-claude-subagents block from CLAUDE.md, leaving the rest
#   4. deletes its own manifest
#
# A file whose hash no longer matches the manifest is treated as yours: it is
# reported and kept, not deleted, unless you pass --force. Directories are
# removed only if empty.
#
# This script needs nothing from the source repo — it works from the manifest
# and the zz- naming convention alone, so you can uninstall long after deleting
# the clone.

set -euo pipefail

TARGET=""
DRY_RUN=0
FORCE=0

usage() {
  cat <<'USAGE'
Usage: ./uninstall.sh [target-repo] [options]

  target-repo    Where to uninstall from. Defaults to the current directory.

Options:
  --dry-run      Print what would be removed; delete nothing.
  --force        Also delete files that no longer match the manifest.
  -h, --help     This text.
USAGE
}

while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY_RUN=1 ;;
    --force)   FORCE=1 ;;
    -h|--help) usage; exit 0 ;;
    -*)        printf 'error: unknown option %s\n\n' "$1" >&2; usage >&2; exit 2 ;;
    *)         [ -z "$TARGET" ] || { printf 'error: more than one target given\n' >&2; exit 2; }
               TARGET="$1" ;;
  esac
  shift
done

[ -n "$TARGET" ] || TARGET="$PWD"

say()  { printf '%s\n' "$*"; }
step() { printf '  %s\n' "$*"; }
die()  { printf 'error: %s\n' "$*" >&2; exit 1; }

[ -d "$TARGET" ] || die "target directory does not exist: $TARGET"
TARGET="$(cd "$TARGET" && pwd)"

MANIFEST="$TARGET/.claude/zz-agents-manifest.json"
MARK_START="<!-- zz-claude-subagents:start -->"
MARK_END="<!-- zz-claude-subagents:end -->"

command -v jq >/dev/null 2>&1 || die "jq is required to edit .claude/settings.json safely."
[ -f "$MANIFEST" ] || die "no zz-agents manifest at $MANIFEST — the set does not appear to be installed here.
If you installed it by hand, remove .claude/agents/zz-*.md and .claude/hooks/zz-* yourself,
strip the zz hook entries from .claude/settings.json, and delete the
zz-claude-subagents block from CLAUDE.md."

hash_of() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1
  else shasum -a 256 "$1" | cut -d' ' -f1; fi
}

say "Removing the zz-* subagent set"
say "  from: $TARGET"
say "  installed: $(jq -r '.installedAt // "unknown"' "$MANIFEST") (source $(jq -r '.sourceCommit // "unknown"' "$MANIFEST"))"
[ "$DRY_RUN" -eq 1 ] && say "  (dry run — nothing will be deleted)"
say ""

# ---------------------------------------------------------------- files ------
say "Files:"
KEPT=0
REMOVED=0
MISSING=0
SELF=""
while IFS=$'\t' read -r f want; do
  [ -n "$f" ] || continue
  # Defer our own removal: if any file is kept, the user needs this script to
  # still be here to re-run with --force.
  case "$f" in .claude/zz-uninstall.*) SELF="$SELF$f"$'\n'; continue ;; esac
  path="$TARGET/$f"
  if [ ! -f "$path" ]; then step "gone       $f"; MISSING=$((MISSING+1)); continue; fi
  have="$(hash_of "$path")"
  if [ "$have" != "$want" ] && [ "$FORCE" -eq 0 ]; then
    step "KEPT       $f  (modified since install — use --force to delete)"
    KEPT=$((KEPT+1))
    continue
  fi
  if [ "$have" != "$want" ]; then step "remove     $f  (modified; --force)"
  else step "remove     $f"; fi
  REMOVED=$((REMOVED+1))
  [ "$DRY_RUN" -eq 0 ] && rm -f "$path"
done < <(jq -r '.files | to_entries[] | "\(.key)\t\(.value)"' "$MANIFEST")

# ------------------------------------------------------------- settings ------
say ""
say "Unwiring .claude/settings.json:"
SETTINGS="$TARGET/.claude/settings.json"
if [ -f "$SETTINGS" ]; then
  BEFORE="$(jq -r '[.hooks // {} | to_entries[] | .value[].hooks[].command] | length' "$SETTINGS")"
  STRIPPED="$(jq '
    if has("hooks") then
      .hooks |= (
        with_entries(
          .value |= ( map(.hooks |= map(select((.command // "") | test("/\\.claude/hooks/zz-") | not)))
                    | map(select((.hooks // []) | length > 0)) )
        )
        | with_entries(select((.value | length) > 0))
      )
      | (if (.hooks | length) == 0 then del(.hooks) else . end)
    else . end
  ' "$SETTINGS")"
  AFTER="$(printf '%s' "$STRIPPED" | jq -r '[.hooks // {} | to_entries[] | .value[].hooks[].command] | length')"
  step "$((BEFORE - AFTER)) zz hook entr$([ "$((BEFORE - AFTER))" = "1" ] && echo y || echo ies) removed, $AFTER of your own kept"
  # If nothing but our hooks was ever in this file, it is ours to delete.
  REMAINS="$(printf '%s' "$STRIPPED" | jq -r 'if . == {} then "empty" else "keep" end')"
  if [ "$DRY_RUN" -eq 0 ]; then
    if [ "$REMAINS" = "empty" ]; then
      rm -f "$SETTINGS"; step "settings.json held nothing else — removed"
    else
      printf '%s\n' "$STRIPPED" > "$SETTINGS"
    fi
  elif [ "$REMAINS" = "empty" ]; then
    step "settings.json holds nothing else — would be removed"
  fi
else
  step "no settings.json present"
fi

# ------------------------------------------------------------- CLAUDE.md -----
say ""
say "Parent contract in CLAUDE.md:"
CLAUDE_MD="$TARGET/CLAUDE.md"
if [ -f "$CLAUDE_MD" ] && grep -qF "$MARK_START" "$CLAUDE_MD"; then
  step "removing the zz-claude-subagents block"
  if [ "$DRY_RUN" -eq 0 ]; then
    esc() { printf '%s' "$1" | sed 's/[][\.*^$/]/\\&/g'; }
    tmp="$(mktemp)"
    sed "/$(esc "$MARK_START")/,/$(esc "$MARK_END")/d" "$CLAUDE_MD" > "$tmp"
    while [ -s "$tmp" ] && [ -z "$(tail -n 1 "$tmp")" ]; do
      sed -i '$ d' "$tmp" 2>/dev/null || { head -n -1 "$tmp" > "$tmp.x" && mv "$tmp.x" "$tmp"; }
    done
    if [ -s "$tmp" ]; then
      # No extra newline here: stripping trailing blanks already left the file
      # ending in exactly one, and adding another leaves a stray blank line.
      mv "$tmp" "$CLAUDE_MD"
      step "kept the rest of your CLAUDE.md"
    else
      rm -f "$tmp" "$CLAUDE_MD"
      step "CLAUDE.md held nothing else — removed"
    fi
  fi
elif [ -f "$CLAUDE_MD" ]; then
  step "no zz-claude-subagents block found — left alone"
else
  step "no CLAUDE.md present"
fi

# -------------------------------------------------------------- manifest -----
if [ "$DRY_RUN" -eq 0 ]; then
  if [ "$KEPT" -gt 0 ]; then
    say ""
    say "Manifest and uninstaller kept: $KEPT modified file(s) were not removed."
    say "Re-run with --force to finish, or delete them yourself."
  else
    # Everything else is gone, so remove ourselves last.
    printf '%s' "$SELF" | while IFS= read -r sf; do
      [ -n "$sf" ] && rm -f "$TARGET/$sf"
    done
    rm -f "$MANIFEST"
    # Prune directories we created, only when empty.
    for d in .claude/hooks/tests .claude/hooks .claude/agents .claude; do
      rmdir "$TARGET/$d" 2>/dev/null || true
    done
  fi
fi

say ""
if [ "$DRY_RUN" -eq 1 ]; then
  say "Dry run complete. Nothing was deleted."
else
  say "Removed $REMOVED file(s); kept $KEPT; $MISSING already gone."
  [ "$KEPT" -gt 0 ] && say "Re-run with --force to delete the kept file(s) and the manifest."
fi
exit 0
