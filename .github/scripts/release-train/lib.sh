# Helpers for the release-train scripts. Source it from bash; it runs nothing by itself.
#
# The release train: chart PRs merge to `preview` without touching `version:`. An app release (or a
# manual run) promotes `preview` to `master` through one PR whose single commit sets every version.
# RELEASING.md at the repository root describes it.

RT_PREVIEW_BRANCH="${RT_PREVIEW_BRANCH:-preview}"
RT_MASTER_BRANCH="${RT_MASTER_BRANCH:-master}"
RT_RELEASE_BRANCH="${RT_RELEASE_BRANCH:-release/next}"

rt_die() { echo "::error::$*" >&2; exit 1; }
rt_note() { echo "::notice::$*"; }

# sed -i differs between GNU and BSD: edit through a temp file instead.
rt_edit() { sed -E "$1" "$2" > "$2.new" && mv "$2.new" "$2"; }

# A top-level scalar of a YAML file, quotes and trailing comment removed.
rt_field() { sed -nE "s/^$1:[[:space:]]*[\"']?([^\"'[:space:]#]*).*/\1/p" "$2" | head -n1; }

# The same, from charts/<chart>/Chart.yaml at a git revision. Empty when the chart is not there.
rt_chart_field_at() { # <rev> <chart> <field>
  { git show "$1:charts/$2/Chart.yaml" 2> /dev/null || true; } \
    | sed -nE "s/^$3:[[:space:]]*[\"']?([^\"'[:space:]#]*).*/\1/p" | head -n1
}

# Charts (directory names under charts/) whose files differ between two revisions and that exist at the
# second one.
rt_changed_charts() { # <base> <head>
  local chart
  git diff --name-only "$1" "$2" -- charts/ | awk -F/ 'NF > 2 { print $2 }' | sort -u \
    | while read -r chart; do
      if git cat-file -e "$2:charts/$chart/Chart.yaml" 2> /dev/null; then echo "$chart"; fi
    done
}

# none, patch, minor or major: what the commits in <base>..<head> that touch a chart ask for, read as
# Conventional Commits. "type!:" or a "BREAKING CHANGE:" footer is major, feat is minor, any other
# commit is patch. A leading work-item id such as "[INFRA-1720] " is ignored; merge commits are skipped.
rt_bump_level() { # <base> <head> <chart>
  git log --no-merges --format='%s%x1f%b%x1e' "$1..$2" -- "charts/$3" | awk -v RS=$'\036' -v FS=$'\037' '
    {
      s = $1
      sub(/^[[:space:]]+/, "", s)
      if (s == "") next
      sub(/^\[[^]]*\][[:space:]]*/, "", s)
      l = 1
      if (s ~ /^[A-Za-z]+(\([^)]*\))?!:/ || $2 ~ /BREAKING[ -]CHANGE:/) l = 3
      else if (s ~ /^feat(\([^)]*\))?:/) l = 2
      if (l > max) max = l
    }
    END { print (max == 3 ? "major" : max == 2 ? "minor" : max == 1 ? "patch" : "none") }'
}

rt_level_rank() { case "$1" in major) echo 3 ;; minor) echo 2 ;; patch) echo 1 ;; *) echo 0 ;; esac; }

# The larger of two levels.
rt_max_level() { # <level> <level>
  if [ "$(rt_level_rank "$1")" -ge "$(rt_level_rank "$2")" ]; then echo "$1"; else echo "$2"; fi
}

# The version after <version> at <level>. A prerelease suffix on <version> is dropped first.
rt_next_version() { # <version> <level>
  local major minor patch
  IFS=. read -r major minor patch <<< "${1%%-*}"
  case "$2" in
    major) echo "$((major + 1)).0.0" ;;
    minor) echo "${major}.$((minor + 1)).0" ;;
    *) echo "${major}.${minor}.$((patch + 1))" ;;
  esac
}

# True when <a> is a higher version than <b>.
rt_version_gt() { # <a> <b>
  [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n1)" = "$1" ]
}

# A final app release tag: v4.2.0 or v26.12.08-1, never an rc.
rt_is_final_release() { [[ "$1" =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9]+)?$ ]]; }

# The value of <key> in a comma-separated option list such as "plane-version,prefix=v". Prints the
# value ("" for a bare flag) and succeeds when the key is there.
rt_opt() { # <options> <key>
  local o
  IFS=, read -ra o <<< "$1"
  for o in "${o[@]}"; do
    case "$o" in
      "$2") echo ""; return 0 ;;
      "$2="*) echo "${o#*=}"; return 0 ;;
    esac
  done
  return 1
}

# True when Docker Hub has <repo>:<tag>. RT_SKIP_IMAGE_CHECK=1 skips the lookup (tests).
rt_image_exists() { # <repo> <tag>
  [ "${RT_SKIP_IMAGE_CHECK:-}" = 1 ] && return 0
  curl -fsS -o /dev/null "https://hub.docker.com/v2/repositories/$1/tags/$2"
}

# Adds the Helm repositories a chart's dependencies come from and builds its charts/ folder, so that
# lint and package work on a fresh runner.
rt_chart_deps() { # <chart dir>
  local url n=0
  grep -q '^dependencies:' "$1/Chart.yaml" || return 0
  for url in $(sed -nE 's/^[[:space:]-]*repository:[[:space:]]*["'\'']?(https?:[^"'\''[:space:]]+).*/\1/p' "$1/Chart.yaml" | sort -u); do
    n=$((n + 1))
    helm repo add "rt-dep-$(basename "$1")-$n" "$url" --force-update > /dev/null
  done
  helm dependency build "$1" > /dev/null
}

# helm lint for one chart, dependencies included.
rt_lint() { # <chart dir>
  rt_chart_deps "$1" && helm lint "$1"
}
