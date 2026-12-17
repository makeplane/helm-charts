#!/usr/bin/env bash
# The release-train rules for one pull request, then helm lint for each chart it changes.
#
#   BASE_REF, HEAD_REF   the PR's branches
#   BASE_SHA, HEAD_SHA   the commits to compare (the PR's base and the merge result)
#   LINT=0               skip helm lint (tests)
#
# Into preview: a chart's version stays as it is (the promotion sets it). A new chart sets its own.
# Into master: the PR comes from release/next or a hotfix/* branch (once preview exists), and every
# chart it changes moves to a higher version that is not released yet.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
: "${BASE_REF:?}" "${HEAD_REF:?}" "${BASE_SHA:?}" "${HEAD_SHA:?}"

errors=0
err() { echo "::error::$*"; errors=$((errors + 1)); }

charts=$(rt_changed_charts "$BASE_SHA" "$HEAD_SHA")
echo "Charts this PR changes: ${charts:-none}" | tr '\n' ' '
echo

case "$BASE_REF" in
  "$RT_PREVIEW_BRANCH")
    case "$HEAD_REF" in
      back-merge/* | "$RT_MASTER_BRANCH") echo "A back-merge carries released versions; the version rule does not apply." ;;
      *)
        for chart in $charts; do
          before=$(rt_chart_field_at "$BASE_SHA" "$chart" version)
          after=$(rt_chart_field_at "$HEAD_SHA" "$chart" version)
          [ -n "$before" ] || continue
          [ "$before" = "$after" ] \
            || err "charts/$chart/Chart.yaml: version goes from $before to $after. Leave it at $before: the promotion to $RT_MASTER_BRANCH sets it at the next release (RELEASING.md)."
        done
        ;;
    esac
    ;;
  "$RT_MASTER_BRANCH")
    if git ls-remote --exit-code --heads origin "$RT_PREVIEW_BRANCH" > /dev/null; then
      case "$HEAD_REF" in
        "$RT_RELEASE_BRANCH" | hotfix/*) ;;
        *) err "A PR into $RT_MASTER_BRANCH comes from $RT_RELEASE_BRANCH (a promotion) or a hotfix/* branch. Target $RT_PREVIEW_BRANCH instead (RELEASING.md)." ;;
      esac
    fi
    tags=$(git ls-remote --tags origin | sed 's#.*refs/tags/##')
    for chart in $charts; do
      name=$(rt_chart_field_at "$HEAD_SHA" "$chart" name)
      before=$(rt_chart_field_at "$BASE_SHA" "$chart" version)
      after=$(rt_chart_field_at "$HEAD_SHA" "$chart" version)
      if [ -n "$before" ] && ! rt_version_gt "$after" "$before"; then
        err "charts/$chart/Chart.yaml: version $after is not higher than the released $before. A hotfix bumps it (RELEASING.md)."
      fi
      if grep -qx "$name-$after" <<< "$tags"; then
        err "$name $after is already released (tag $name-$after). Bump charts/$chart/Chart.yaml past it."
      fi
    done
    ;;
  *) echo "No release-train rule for PRs into $BASE_REF." ;;
esac

if [ "${LINT:-1}" = 1 ]; then
  for chart in $charts; do
    echo "::group::helm lint charts/$chart"
    rt_lint "charts/$chart" || err "helm lint failed for charts/$chart"
    echo "::endgroup::"
  done
fi

[ "$errors" -eq 0 ] || exit 1
echo "The release-train rules hold."
