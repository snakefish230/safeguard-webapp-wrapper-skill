#!/usr/bin/env bash
# Sync this repo with GitHub before making changes, and push after committing.
#   scripts/repo-sync.sh          fetch + fast-forward/rebase local onto origin (run BEFORE editing)
#   scripts/repo-sync.sh push     same, then push all local commits
#   scripts/repo-sync.sh install  install a post-commit hook that pushes every commit automatically
# Refuses to touch an unfinished rebase/merge or uncommitted changes (it says so and exits 1).
set -euo pipefail
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
g=$(git rev-parse --git-dir)
if [ "${1:-}" = install ]; then
  cat > "$g/hooks/post-commit" <<'H'
#!/bin/sh
# auto-push (installed by scripts/repo-sync.sh install); skipped during rebase/merge
d=$(git rev-parse --git-dir)
[ -d "$d/rebase-merge" ] || [ -d "$d/rebase-apply" ] || [ -f "$d/MERGE_HEAD" ] && exit 0
git push -q origin HEAD 2>&1 || echo "post-commit: push failed; run scripts/repo-sync.sh push" >&2
H
  chmod +x "$g/hooks/post-commit"; echo "post-commit auto-push hook installed"; exit 0
fi
if [ -d "$g/rebase-merge" ] || [ -d "$g/rebase-apply" ] || [ -f "$g/MERGE_HEAD" ]; then
  echo "UNFINISHED rebase/merge in progress - resolve it first (git status)"; exit 1; fi
br=$(git symbolic-ref --short HEAD) || { echo "detached HEAD - check out a branch first"; exit 1; }
git fetch -q origin
if [ -n "$(git status --porcelain)" ]; then
  echo "uncommitted changes present - commit or stash them first:"; git status --short; exit 1; fi
read -r behind ahead < <(git rev-list --left-right --count "origin/$br...$br")
if [ "$behind" -gt 0 ]; then
  if [ "$ahead" -eq 0 ]; then git merge -q --ff-only "origin/$br"; echo "fast-forwarded $behind commit(s) from origin/$br"
  else git rebase "origin/$br" || { echo "REBASE CONFLICT - resolve, 'git rebase --continue', then rerun"; exit 1; }
       echo "rebased $ahead local commit(s) onto $behind new upstream commit(s)"; fi
fi
if [ "${1:-}" = push ]; then
  read -r behind ahead < <(git rev-list --left-right --count "origin/$br...$br")
  [ "$ahead" -gt 0 ] && { git push -q origin "$br"; echo "pushed $ahead commit(s)"; }
fi
git status -sb | head -1
