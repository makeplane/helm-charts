#!/usr/bin/env bash
# Merges master into preview and pushes, so preview carries the released versions and any hotfix.
# Run after every change to master; does nothing when preview already has it all.
set -euo pipefail
. "$(dirname "$0")/lib.sh"

if ! git ls-remote --exit-code --heads origin "$RT_PREVIEW_BRANCH" > /dev/null; then
  rt_note "There is no $RT_PREVIEW_BRANCH branch yet; nothing to back-merge."
  exit 0
fi

for attempt in 1 2 3; do
  git fetch --quiet origin "$RT_MASTER_BRANCH" "$RT_PREVIEW_BRANCH"
  if git merge-base --is-ancestor "origin/$RT_MASTER_BRANCH" "origin/$RT_PREVIEW_BRANCH"; then
    echo "$RT_PREVIEW_BRANCH already has everything on $RT_MASTER_BRANCH."
    exit 0
  fi
  git checkout -q -B "$RT_PREVIEW_BRANCH" "origin/$RT_PREVIEW_BRANCH"
  if ! git merge --no-ff --no-edit -m "chore: back-merge $RT_MASTER_BRANCH into $RT_PREVIEW_BRANCH" "origin/$RT_MASTER_BRANCH"; then
    git merge --abort
    rt_die "$RT_MASTER_BRANCH does not merge cleanly into $RT_PREVIEW_BRANCH. Merge it on a back-merge/<name> branch, resolve the conflict and open a PR into $RT_PREVIEW_BRANCH (the version rule skips back-merge/* branches)."
  fi
  if git push --quiet origin "HEAD:$RT_PREVIEW_BRANCH"; then
    echo "Merged $RT_MASTER_BRANCH ($(git rev-parse --short "origin/$RT_MASTER_BRANCH")) into $RT_PREVIEW_BRANCH."
    exit 0
  fi
  echo "$RT_PREVIEW_BRANCH moved during attempt $attempt; trying again."
done
rt_die "Could not push the back-merge to $RT_PREVIEW_BRANCH after 3 attempts."
