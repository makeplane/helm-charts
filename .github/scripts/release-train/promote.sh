#!/usr/bin/env bash
# Works out a promotion and commits it on the checked-out branch (release/next, cut from preview).
# Pushes nothing: promote-run.sh does that.
#
# Every chart that differs from BASE gets a new version: major for a breaking commit ("type!:" or a
# BREAKING CHANGE footer), minor for feat, patch otherwise. A chart tied to one of RELEASES in
# .github/release-train.conf also moves to that release (bump-release.sh), and gets at least a patch.
#
#   RELEASES  space-separated <source>=<tag>, e.g. "plane-ee=v4.2.1 plane-ce=v1.5.3". Empty: only the
#             charts that changed.
#   BASE      the released branch (default origin/master)
#   OUT_DIR   where title.txt, body.md and summary.md go (default: a new temp dir)
#   LINT=1    helm lint each promoted chart after committing
#   NOTES     an optional paragraph for the PR description, from the app release
#
# Exit 0: committed. Exit 3: nothing to promote. Anything else: it failed.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
CONF="${CONF:-.github/release-train.conf}"
# shellcheck disable=SC1090
. "$CONF"
BASE="${BASE:-origin/$RT_MASTER_BRANCH}"
RELEASES="${RELEASES:-}"
OUT_DIR="${OUT_DIR:-$(mktemp -d)}"
mkdir -p "$OUT_DIR"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

git diff --quiet && git diff --cached --quiet || rt_die "the working tree has uncommitted changes"

# A hotfix released straight to master may not be on preview yet: bring it in first.
if ! git merge-base --is-ancestor "$BASE" HEAD; then
  if ! git merge --no-ff --no-edit -m "chore: merge $RT_MASTER_BRANCH into $RT_RELEASE_BRANCH" "$BASE"; then
    git merge --abort
    rt_die "$BASE does not merge cleanly into $RT_PREVIEW_BRANCH. Back-merge it by hand (RELEASING.md), then promote again."
  fi
fi

# Which charts each release moves: lines of <chart>|<source>|<release>|<options>.
: > "$work/ties"
: > "$work/skipped"
for pair in $RELEASES; do
  src="${pair%%=*}" rel="${pair#*=}"
  found=0
  for line in "${TIES[@]}"; do
    read -r t_src t_chart t_opts <<< "$line"
    [ "$t_src" = "$src" ] || continue
    found=1
    dir="charts/$t_chart"
    [ -f "$dir/Chart.yaml" ] || rt_die "$CONF ties $t_chart to $src, but there is no $dir/Chart.yaml"
    cur_app=$(rt_field appVersion "$dir/Chart.yaml")
    cur="v${cur_app#v}"
    if ! rt_is_final_release "$rel"; then
      echo "$t_chart: $rel is not a final release" >> "$work/skipped"
    elif [ "$cur" = "$rel" ]; then
      echo "$t_chart: already on $rel" >> "$work/skipped"
    elif [ "$(printf '%s\n%s\n' "${cur#v}" "${rel#v}" | sort -V | tail -n1)" != "${rel#v}" ]; then
      echo "$t_chart: on $cur, newer than $rel" >> "$work/skipped"
    elif grep -q "^$t_chart|" "$work/ties"; then
      echo "$t_chart: already moving with $(grep "^$t_chart|" "$work/ties" | cut -d'|' -f2,3 | tr '|' ' ')" >> "$work/skipped"
    else
      echo "$t_chart|$src|$rel|$t_opts" >> "$work/ties"
    fi
  done
  [ "$found" = 1 ] || rt_die "no chart in $CONF follows $src"
done

charts=$({ rt_changed_charts "$BASE" HEAD; cut -d'|' -f1 "$work/ties"; } | sed '/^$/d' | sort -u)
if [ -z "$charts" ]; then
  echo "Nothing to promote: no chart differs from $BASE and no release moves one." | tee "$OUT_DIR/summary.md"
  exit 3
fi

released_tags=$(git ls-remote --tags origin 2> /dev/null | sed 's#.*refs/tags/##' || true)
: > "$work/rows"
: > "$work/details"
for chart in $charts; do
  dir="charts/$chart"
  name=$(rt_field name "$dir/Chart.yaml")
  base_ver=$(rt_chart_field_at "$BASE" "$chart" version)
  head_ver=$(rt_field version "$dir/Chart.yaml")
  tie=$(grep "^$chart|" "$work/ties" || true)
  commits=$(git log --no-merges --format='- %s' "$BASE..HEAD" -- "$dir")
  n_commits=$(printf '%s' "$commits" | grep -c '^- ' || true)

  if [ -z "$base_ver" ]; then
    level="new chart"
    new="$head_ver"
  else
    if [ "$head_ver" != "$base_ver" ]; then
      rt_note "$dir/Chart.yaml has version $head_ver on $RT_PREVIEW_BRANCH and $base_ver on $RT_MASTER_BRANCH; promoting from $base_ver."
    fi
    level=$(rt_bump_level "$BASE" HEAD "$chart")
    if [ -n "$tie" ]; then
      level=$(rt_max_level "$level" patch)
      IFS='|' read -r _ t_src t_rel t_opts <<< "$tie"
      cur_app=$(rt_field appVersion "$dir/Chart.yaml")
      if rt_opt "$t_opts" minor-on-plane-minor > /dev/null \
        && [ "$(cut -d. -f1-2 <<< "${t_rel#v}")" != "$(cut -d. -f1-2 <<< "${cur_app#v}")" ]; then
        level=$(rt_max_level "$level" minor)
      fi
    fi
    if [ "$level" = none ]; then
      rt_note "$dir differs from $BASE but no commit on $RT_PREVIEW_BRANCH touches it (a merge resolution?); a patch bump."
      level="patch"
    fi
    new=$(rt_next_version "$base_ver" "$level")
  fi

  if grep -qx "$name-$new" <<< "$released_tags"; then
    rt_die "$name $new is already released (tag $name-$new). Release it by hand, or fix the tag, before promoting."
  fi

  why=""
  if [ -n "$tie" ]; then
    IFS='|' read -r _ t_src t_rel t_opts <<< "$tie"
    CHART_DIR="$dir" RELEASE="$t_rel" NEW_CHART_VERSION="$new" OPTIONS="$t_opts" "$here/bump-release.sh"
    why="$t_src $t_rel"
  else
    rt_edit "s/^version:.*/version: ${new}/" "$dir/Chart.yaml"
  fi
  if [ "$n_commits" -gt 0 ]; then
    why="${why:+$why; }$n_commits change$([ "$n_commits" = 1 ] || echo s)"
  fi
  echo "| $name | ${base_ver:-–} | $new | $level | $why |" >> "$work/rows"
  echo "$name $new" >> "$work/versions"
  if [ -n "$commits" ]; then
    printf '\n**%s** %s\n\n%s\n' "$name" "$new" "$commits" >> "$work/details"
  fi
done

# The title names the releases and the chart versions; past four charts it counts the rest.
label=""
for pair in $RELEASES; do label="${label:+$label, }${pair%%=*} ${pair#*=}"; done
versions=$(awk 'NR <= 4 { printf "%s%s %s", (NR > 1 ? ", " : ""), $1, $2 } END { if (NR > 4) printf " and %d more", NR - 4 }' "$work/versions")
title="release: ${label:-charts} ($versions)"
echo "$title" > "$OUT_DIR/title.txt"

{
  echo "| Chart | Released | Now | Bump | Why |"
  echo "|---|---|---|---|---|"
  cat "$work/rows"
  if [ -s "$work/skipped" ]; then
    echo
    echo "Not moved by a release:"
    sed 's/^/- /' "$work/skipped"
  fi
} > "$OUT_DIR/summary.md"

{
  echo "Promotes \`$RT_PREVIEW_BRANCH\` to \`$RT_MASTER_BRANCH\`${label:+ for $label}. Merging it publishes these chart versions; see RELEASING.md."
  echo
  if [ -n "${NOTES:-}" ]; then
    printf '%s\n\n' "$NOTES"
  fi
  cat "$OUT_DIR/summary.md"
  if [ -s "$work/details" ]; then
    echo
    echo "### What changed"
    cat "$work/details"
  fi
  echo
  echo "<!-- release-train releases=\"$(echo $RELEASES)\" -->"
} > "$OUT_DIR/body.md"

git commit -q -a -F - << EOF
$title

$(cat "$work/rows")
EOF
echo "Committed: $title"

if [ "${LINT:-0}" = 1 ]; then
  for chart in $charts; do rt_lint "charts/$chart" > /dev/null || rt_die "helm lint failed for charts/$chart"; done
  echo "helm lint passed for: $(echo $charts)"
fi
