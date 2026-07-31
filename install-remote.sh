#!/bin/sh
# Install the zz-* subagent set into the current repository, from GitHub.
#
# Run this from the root of the repo you want the set installed into:
#
#   gh api -H "Accept: application/vnd.github.raw" \
#     repos/dezverev/zzClaudeAgents/contents/install-remote.sh | sh
#
# Pass options through with `sh -s --`:
#
#   ... | sh -s -- --dry-run
#   ... | sh -s -- --force --with-tests
#
# The repository is private, so fetching needs credentials. This script clones
# with, in order of preference: the `gh` CLI, a GH_TOKEN/GITHUB_TOKEN in the
# environment, or whatever git credentials are already configured.
#
# Environment overrides: ZZ_REPO (owner/name), ZZ_REF (branch or tag),
# ZZ_TARGET (install destination; defaults to the current directory).
#
# Nothing is left behind: the clone goes to a temp directory that is removed
# on exit, success or failure. Uninstalling later needs neither this script nor
# the network — install drops .claude/zz-uninstall.sh into your repo.

set -eu

REPO="${ZZ_REPO:-dezverev/zzClaudeAgents}"
REF="${ZZ_REF:-main}"
TARGET="${ZZ_TARGET:-$PWD}"

die() { printf 'error: %s\n' "$*" >&2; exit 1; }

command -v git >/dev/null 2>&1 || die "git is required"
[ -d "$TARGET" ] || die "target directory does not exist: $TARGET"

# Refuse to install into the source repo itself — that is what ./install.sh is
# for, and doing it here would fight the working tree.
if [ -f "$TARGET/install-remote.sh" ] && [ -d "$TARGET/.claude/agents" ]; then
  die "this looks like a clone of $REPO itself; run ./install.sh <target> instead"
fi

TMP="$(mktemp -d)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

printf 'Fetching %s@%s\n' "$REPO" "$REF"

if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
  gh repo clone "$REPO" "$TMP/src" -- --depth 1 --branch "$REF" --quiet 2>/dev/null \
    || die "gh could not clone $REPO@$REF — check 'gh auth status' and that the ref exists"
else
  TOKEN="${GH_TOKEN:-${GITHUB_TOKEN:-}}"
  if [ -n "$TOKEN" ]; then
    git clone --depth 1 --branch "$REF" --quiet \
      "https://x-access-token:${TOKEN}@github.com/${REPO}.git" "$TMP/src" \
      || die "clone failed with the token in GH_TOKEN/GITHUB_TOKEN"
  else
    git clone --depth 1 --branch "$REF" --quiet \
      "https://github.com/${REPO}.git" "$TMP/src" 2>/dev/null \
      || die "could not clone $REPO.

It is a private repository, so you need one of:
  - the GitHub CLI, authenticated:   gh auth login
  - a token in the environment:      export GH_TOKEN=ghp_...
  - git credentials already set up for github.com"
  fi
fi

[ -f "$TMP/src/install.sh" ] || die "clone of $REPO@$REF has no install.sh"

printf '\n'
exec_status=0
sh -c 'exec bash "$0" "$@"' "$TMP/src/install.sh" "$TARGET" "$@" || exec_status=$?
exit "$exec_status"
