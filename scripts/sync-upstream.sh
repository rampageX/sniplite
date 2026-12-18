#!/usr/bin/env bash
set -euo pipefail

# Run from a clean checkout of main. This script never pushes to main.
upstream_url=${UPSTREAM_URL:-https://github.com/MrTangLuyao/sniplite.git}
output=${GITHUB_OUTPUT:-/dev/null}
if [[ -n "$(git status --porcelain)" ]]; then
  echo "The working tree must be clean." >&2
  exit 1
fi
git fetch --no-tags "$upstream_url" +refs/heads/main:refs/remotes/upstream/main
upstream=$(git rev-parse refs/remotes/upstream/main)
if git merge-base --is-ancestor "$upstream" HEAD; then
  echo "Upstream is already included."
  echo "branch=" >> "$output"
  exit 0
fi
branch="sync/upstream-${upstream:0:12}"
if git ls-remote --exit-code --heads origin "refs/heads/$branch" >/dev/null; then
  echo "Branch $branch already exists. Review its pull request."
  echo "branch=" >> "$output"
  exit 0
else
  status=$?
  if [[ "$status" != 2 ]]; then exit "$status"; fi
fi
git switch -c "$branch"
if ! git merge --no-ff --no-edit "$upstream"; then
  git merge --abort || true
  echo "Upstream merge has conflicts. Resolve them manually on a branch." >&2
  exit 1
fi
echo "branch=$branch" >> "$output"
echo "Prepared $branch from upstream $upstream."
