#!/usr/bin/env bash
# Moves one chart to an app release, the way .github/release-train.conf ties it to that release.
# promote.sh calls it with the chart version it has worked out. Adapted from bump.sh in
# makeplane/plane-ee#12063.
#
#   CHART_DIR          charts/<chart>
#   RELEASE            the app release tag, e.g. v4.2.1 or v26.12.17-1
#   NEW_CHART_VERSION  the chart version to set
#   OPTIONS            the chart's options from the conf, comma-separated:
#     prefix=<p>       appVersion is <p> + the release without its "v" (default: no prefix)
#     plane-version    planeVersion follows the release in values.yaml, questions.yml and the chart README
#     table=<file>     a new row in the plane-compat version table in <file>
#     image=<repo>     every <repo>:<tag> reference in the chart moves to the release tag
#     app-tag=<repo>   the chart's image tag is its appVersion: every other occurrence of the old
#                      appVersion in the chart moves too. <repo> is the image, checked on Docker Hub.
#   RELEASE_DATE       the table row's date (default: today, UTC)
set -euo pipefail
. "$(dirname "$0")/lib.sh"

: "${CHART_DIR:?}" "${RELEASE:?}" "${NEW_CHART_VERSION:?}"
OPTIONS="${OPTIONS:-}"
RELEASE_DATE="${RELEASE_DATE:-$(date -u +%F)}"

chart_yaml="$CHART_DIR/Chart.yaml"
values="$CHART_DIR/values.yaml"
questions="$CHART_DIR/questions.yml"
chart_readme="$CHART_DIR/README.md"

# A literal string as a sed -E pattern.
re() { printf '%s' "$1" | sed 's/[][\.*^$/|+?(){}]/\\&/g'; }

# The files of the chart a tag can appear in; vendored subcharts excluded.
chart_files() {
  find "$CHART_DIR" -path "$CHART_DIR/charts" -prune -o -type f \
    \( -name values.yaml -o -name questions.yml -o -name README.md -o -path "$CHART_DIR/templates/*" \) -print
}

cur_chart=$(rt_field version "$chart_yaml")
cur_app=$(rt_field appVersion "$chart_yaml")
[ -n "$cur_app" ] || rt_die "$chart_yaml has no appVersion"
prefix=$(rt_opt "$OPTIONS" prefix || true)
new_app="${prefix}${RELEASE#v}"

# Check everything before editing anything.
if rt_opt "$OPTIONS" plane-version > /dev/null; then
  [ "$(grep -cE '^planeVersion:' "$values")" = 1 ] || rt_die "no single top-level planeVersion in $values"
  cur_plane=$(rt_field planeVersion "$values")
  [ -n "$cur_plane" ] || rt_die "planeVersion in $values is empty"
fi
if table=$(rt_opt "$OPTIONS" table); then
  grep -q '<!-- plane-compat:start -->' "$table" && grep -q '<!-- plane-compat:end -->' "$table" \
    || rt_die "$table has no plane-compat table markers"
fi
if image=$(rt_opt "$OPTIONS" image); then
  rt_image_exists "$image" "$RELEASE" || rt_die "$image:$RELEASE is not on Docker Hub; not moving $CHART_DIR to it"
  # shellcheck disable=SC2046
  grep -qE "$(re "$image"):" $(chart_files) || rt_die "$CHART_DIR has no $image:<tag> reference"
fi
if app_image=$(rt_opt "$OPTIONS" app-tag); then
  rt_image_exists "$app_image" "$new_app" || rt_die "$app_image:$new_app is not on Docker Hub; not moving $CHART_DIR to it"
  grep -qE "(^|[^A-Za-z0-9.-])$(re "$cur_app")([^A-Za-z0-9.-]|$)" "$values" \
    || rt_die "app-tag: $values does not mention the current appVersion $cur_app"
fi

rt_edit "s/^version:.*/version: ${NEW_CHART_VERSION}/; s/^appVersion:.*/appVersion: \"${new_app}\"/" "$chart_yaml"

if rt_opt "$OPTIONS" plane-version > /dev/null; then
  rt_edit "s/^(planeVersion:[[:space:]]*[\"']?)[^\"'[:space:]#]*/\1${RELEASE}/" "$values"
  if [ -f "$questions" ]; then
    awk -v rel="$RELEASE" '
      /^[[:space:]]*-[[:space:]]*variable:[[:space:]]*planeVersion[[:space:]]*$/ { f = 1; print; next }
      f && /^[[:space:]]*-[[:space:]]*variable:/ { f = 0 }
      f && /^[[:space:]]*default:/ { sub(/default:.*/, "default: " rel); f = 0; n++ }
      { print }
      END { if (n != 1) exit 3 }' "$questions" > "$questions.new" \
      || { rm -f "$questions.new"; rt_die "could not set the planeVersion default in $questions"; }
    mv "$questions.new" "$questions"
  fi
  # Only the install examples (PLANE_VERSION=, planeVersion=, `planeVersion: `, the values-table row).
  # Prose such as "needs planeVersion v4.2.0+" names a minimum and must not follow the release.
  if [ -f "$chart_readme" ]; then
    old=$(re "$cur_plane")
    rt_edit "/PLANE_VERSION=|planeVersion=|planeVersion: |^\| planeVersion / s/${old}([^0-9]|$)/${RELEASE}\1/g" "$chart_readme"
  fi
fi

if [ -n "${image:-}" ]; then
  for f in $(chart_files); do
    rt_edit "s/(^|[^A-Za-z0-9._-])($(re "$image")):v?[0-9][A-Za-z0-9._-]*/\1\2:${RELEASE}/g" "$f"
  done
fi

if [ -n "${app_image:-}" ]; then
  old=$(re "$cur_app")
  for f in $(chart_files); do
    # Twice: a match takes the character after it, which can be the one before the next match.
    rt_edit "s/(^|[^A-Za-z0-9.-])${old}([^A-Za-z0-9.-]|$)/\1${new_app}\2/g; s/(^|[^A-Za-z0-9.-])${old}([^A-Za-z0-9.-]|$)/\1${new_app}\2/g" "$f"
  done
fi

# New row on top; the previous top row's "X and later" closes at the chart version it ended on.
if [ -n "${table:-}" ]; then
  awk -v row="| ${RELEASE} | ${NEW_CHART_VERSION} and later | ${RELEASE_DATE} |" -v upto="$cur_chart" '
    /<!-- plane-compat:start -->/ { inb = 1 }
    /<!-- plane-compat:end -->/ { inb = 0; first = 0 }
    inb && !done && /^\|[-:| ]+\|[[:space:]]*$/ { print; print row; done = 1; first = 1; next }
    inb && first && /^\|/ {
      first = 0
      # Cells may be space-padded by a Markdown formatter.
      if (match($0, /\|[ ]+[0-9][0-9.]* and later[ ]+\|/)) {
        from = substr($0, RSTART + 1, RLENGTH - 2)
        sub(/^[ ]+/, "", from); sub(/ and later[ ]+$/, "", from)
        cell = (from == upto) ? from : from " – " upto
        $0 = substr($0, 1, RSTART - 1) "| " cell " |" substr($0, RSTART + RLENGTH)
      }
    }
    { print }
    END { if (!done) exit 3 }' "$table" > "$table.new" \
    || { rm -f "$table.new"; rt_die "could not add a row to the version table in $table"; }
  mv "$table.new" "$table"
fi

echo "$CHART_DIR: chart $cur_chart -> $NEW_CHART_VERSION, appVersion $cur_app -> $new_app"
