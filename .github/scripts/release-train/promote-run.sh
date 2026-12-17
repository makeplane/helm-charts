#!/usr/bin/env bash
# A promotion end to end, as promote.yml runs it:
#   1. cut release/next from preview (an open promotion PR keeps the releases it was opened for);
#   2. promote.sh works out and commits the versions;
#   3. push release/next and open or update its PR into master;
#   4. when the conf sets AUTO_MERGE=true: merge it, start the chart release and back-merge.
#
#   SOURCE, RELEASE   the app release that asked for this, e.g. plane-ee and v4.2.1; both empty for
#                     the changed charts alone
#   DRY_RUN=true      stop before pushing; the summary shows the commit
#   LINT=0            skip helm lint (tests)
#   GH_TOKEN, GITHUB_REPOSITORY, GITHUB_STEP_SUMMARY   from Actions
#
# GH_TOKEN is the workflow's GITHUB_TOKEN. Its merge starts no workflow on master, so step 4 starts the
# release (RELEASE_WORKFLOW in the conf) and the back-merge itself.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
CONF="${CONF:-.github/release-train.conf}"
# shellcheck disable=SC1090
. "$CONF"
SOURCE="${SOURCE:-}"
RELEASE="${RELEASE:-}"
summary="${GITHUB_STEP_SUMMARY:-/dev/stdout}"
repo="${GITHUB_REPOSITORY:?}"

git fetch --quiet --tags origin "+refs/heads/$RT_MASTER_BRANCH:refs/remotes/origin/$RT_MASTER_BRANCH"
if ! git fetch --quiet origin "+refs/heads/$RT_PREVIEW_BRANCH:refs/remotes/origin/$RT_PREVIEW_BRANCH" 2> /dev/null; then
  rt_note "There is no $RT_PREVIEW_BRANCH branch yet; nothing to promote."
  exit 0
fi

releases=""
if [ -n "$SOURCE" ]; then
  [ -n "$RELEASE" ] || rt_die "SOURCE=$SOURCE needs a RELEASE"
  if ! rt_is_final_release "$RELEASE"; then
    rt_note "$RELEASE is not a final release; charts are promoted for final releases only."
    exit 0
  fi
  releases="$SOURCE=$RELEASE"
fi

# A promotion PR still open (waiting for a release manager) keeps its releases; this run adds to them.
pr_number=""
pr=$(gh pr list --repo "$repo" --base "$RT_MASTER_BRANCH" --head "$RT_RELEASE_BRANCH" --state open \
  --json number,body --jq '.[0] // empty')
if [ -n "$pr" ]; then
  pr_number=$(jq -r .number <<< "$pr")
  prior=$(jq -r .body <<< "$pr" | sed -nE 's/.*<!-- release-train releases="([^"]*)" -->.*/\1/p')
  for pair in $prior; do
    case " $releases " in
      *" ${pair%%=*}="*) ;;
      *) releases="${releases:+$releases }$pair" ;;
    esac
  done
  echo "Updating the open promotion PR #$pr_number; releases: ${releases:-none}"
fi

out=$(mktemp -d)
git checkout -q -B "$RT_RELEASE_BRANCH" "origin/$RT_PREVIEW_BRANCH"
set +e
RELEASES="$releases" OUT_DIR="$out" LINT="${LINT:-1}" "$here/promote.sh"
rc=$?
set -e
case "$rc" in
  0) ;;
  3)
    cat "$out/summary.md" >> "$summary"
    exit 0
    ;;
  *) exit "$rc" ;;
esac

title=$(cat "$out/title.txt")
{
  echo "## $title"
  echo
  cat "$out/summary.md"
} >> "$summary"

if [ "${DRY_RUN:-false}" = true ]; then
  {
    echo
    echo "Dry run: nothing pushed. The commit:"
    echo '```diff'
    git show --stat --patch HEAD | head -n 400
    echo '```'
  } >> "$summary"
  exit 0
fi

git push --quiet --force origin "HEAD:refs/heads/$RT_RELEASE_BRANCH"
if [ -n "$pr_number" ]; then
  gh pr edit "$pr_number" --repo "$repo" --title "$title" --body-file "$out/body.md" > /dev/null
else
  url=$(gh pr create --repo "$repo" --base "$RT_MASTER_BRANCH" --head "$RT_RELEASE_BRANCH" \
    --title "$title" --body-file "$out/body.md")
  pr_number="${url##*/}"
fi
pr_url="https://github.com/$repo/pull/$pr_number"
echo "Promotion PR: $pr_url" | tee -a "$summary"

if [ "${AUTO_MERGE:-false}" != true ]; then
  echo "It waits for a release manager. Merging it publishes the charts." | tee -a "$summary"
  exit 0
fi

gh pr merge "$pr_number" --repo "$repo" --merge --match-head-commit "$(git rev-parse HEAD)" \
  --subject "$title (#$pr_number)" --body ""
merged=""
for _ in 1 2 3 4 5; do
  merged=$(gh pr view "$pr_number" --repo "$repo" --json mergeCommit --jq '.mergeCommit.oid // empty')
  [ -n "$merged" ] && break
  sleep 3
done
[ -n "$merged" ] || rt_die "merged #$pr_number but cannot read its merge commit; run $RELEASE_WORKFLOW on $RT_MASTER_BRANCH by hand"
git fetch --quiet origin "+refs/heads/$RT_MASTER_BRANCH:refs/remotes/origin/$RT_MASTER_BRANCH"
parent=$(git rev-parse "$merged^1")
gh workflow run "$RELEASE_WORKFLOW" --repo "$repo" --ref "$RT_MASTER_BRANCH" -f sha="$merged" -f base_sha="$parent"
echo "Merged as $merged; started $RELEASE_WORKFLOW for $parent..$merged." | tee -a "$summary"

"$here/back-merge.sh" | tee -a "$summary"
