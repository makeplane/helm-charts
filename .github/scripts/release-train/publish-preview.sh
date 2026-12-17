#!/usr/bin/env bash
# Puts preview-build.sh's packages into the preview channel in a gh-pages checkout: preview/charts/ and
# preview/index.yaml, keeping the newest KEEP prereleases of each chart.
#
# They sit two folders deep on purpose. `helm repo index` on the gh-pages root reads only one folder
# down, so the released index (which helm-charts-private rebuilds that way) never lists them.
#
#   PAGES_DIR      the gh-pages checkout
#   PACKAGES_DIR   preview-build.sh's OUT_DIR
#   KEEP           prereleases to keep per chart (default 10)
set -euo pipefail
: "${PAGES_DIR:?}" "${PACKAGES_DIR:?}"
KEEP="${KEEP:-10}"
dest="$PAGES_DIR/preview/charts"
mkdir -p "$dest"

shopt -s nullglob
for f in "$PACKAGES_DIR"/*.tgz "$PACKAGES_DIR"/*.tgz.prov; do cp -f "$f" "$dest/"; done

# <name>-<x.y.z>-preview.<n>.tgz: newest KEEP per name stay.
for f in "$dest"/*.tgz; do basename "$f"; done \
  | sed -nE 's/^(.+)-([0-9]+\.[0-9]+\.[0-9]+-preview\.([0-9]+))\.tgz$/\1 \3 \2/p' \
  | sort -k1,1 -k2,2nr \
  | awk -v keep="$KEEP" '++seen[$1] > keep { print $1 "-" $3 }' \
  | while read -r stem; do
    rm -f "$dest/$stem.tgz" "$dest/$stem.tgz.prov"
    echo "pruned $stem"
  done

helm repo index "$PAGES_DIR/preview"
