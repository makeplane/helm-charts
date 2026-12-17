#!/usr/bin/env bash
# Packages each chart that differs between master and the checked-out preview as a prerelease of the
# version its promotion would get: <next>-preview.<BUILD_NUMBER>, e.g. 4.0.3-preview.17. The chart name
# stays as it is.
#
#   OUT_DIR        where the packages go; built.txt there lists "<name> <version>" per package
#   BUILD_NUMBER   the prerelease number (the workflow's run number)
#   BASE           the released branch (default origin/master)
#   SIGN_KEY, SIGN_KEYRING, SIGN_PASSPHRASE_FILE   sign with this GPG key when SIGN_KEY is set
set -euo pipefail
. "$(dirname "$0")/lib.sh"
: "${OUT_DIR:?}" "${BUILD_NUMBER:?}"
BASE="${BASE:-origin/$RT_MASTER_BRANCH}"
mkdir -p "$OUT_DIR"
: > "$OUT_DIR/built.txt"

sign=()
if [ -n "${SIGN_KEY:-}" ]; then
  sign=(--sign --key "$SIGN_KEY" --keyring "$SIGN_KEYRING" --passphrase-file "$SIGN_PASSPHRASE_FILE")
fi

for chart in $(rt_changed_charts "$BASE" HEAD); do
  dir="charts/$chart"
  base_ver=$(rt_chart_field_at "$BASE" "$chart" version)
  if [ -z "$base_ver" ]; then
    next=$(rt_field version "$dir/Chart.yaml")
  else
    next=$(rt_next_version "$base_ver" "$(rt_max_level "$(rt_bump_level "$BASE" HEAD "$chart")" patch)")
  fi
  version="${next}-preview.${BUILD_NUMBER}"
  rt_chart_deps "$dir"
  helm package "$dir" --version "$version" -d "$OUT_DIR" "${sign[@]}" > /dev/null
  echo "$(rt_field name "$dir/Chart.yaml") $version" | tee -a "$OUT_DIR/built.txt"
done
