#!/usr/bin/env bash
# Tests for the release-train scripts, on a throwaway repository with its own origin, three sample
# charts and a sample conf. Needs git and helm. Run: .github/scripts/release-train/test.sh
set -euo pipefail
scripts=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export RT_SKIP_IMAGE_CHECK=1 GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=t@example.com \
  GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=t@example.com GIT_CONFIG_GLOBAL=/dev/null

pass=0
fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { pass=$((pass + 1)); echo "ok - $*"; }
eq() { [ "$1" = "$2" ] || fail "$3: expected '$2', got '$1'"; ok "$3"; }
has() { grep -qE -- "$2" "$1" || fail "$3: '$2' not in $1"; ok "$3"; }
lacks() { if grep -qE -- "$2" "$1"; then fail "$3: '$2' is in $1"; fi; ok "$3"; }
field() { sed -nE "s/^$1:[[:space:]]*[\"']?([^\"'[:space:]#]*).*/\1/p" "$2" | head -n1; }
commit() { git add -A && git commit -qm "$1"; }

# --- fixture ------------------------------------------------------------------------------------
git init -q --bare -b master "$tmp/origin.git"
git clone -q "$tmp/origin.git" "$tmp/repo" 2> /dev/null
cd "$tmp/repo"
git symbolic-ref HEAD refs/heads/master
mkdir -p .github charts
cp -R "$scripts" .github/scripts-under-test
cat > .github/release-train.conf << 'EOF'
AUTO_MERGE=false
RELEASE_WORKFLOW=release.yml
TIES=(
  "app app plane-version,minor-on-plane-minor,table=README.md,image=example/sidecar"
  "app tagged prefix=v,app-tag=example/tagged"
)
EOF
for c in app tagged plain; do helm create "charts/$c" > /dev/null; done
sed -i.bak 's/^version:.*/version: 1.4.2/; s/^appVersion:.*/appVersion: "2.0.3"/' charts/app/Chart.yaml
cat > charts/app/values.yaml << 'EOF'
planeVersion: v2.0.3
sidecar:
  image: example/sidecar:v2.0.3
EOF
cat > charts/app/questions.yml << 'EOF'
questions:
- variable: planeVersion
  label: Plane version
  default: v2.0.3
- variable: other
  default: keep
EOF
cat > charts/app/README.md << 'EOF'
Install with `--set planeVersion=v2.0.3`.
Sidecars need planeVersion v2.0.3+.
| planeVersion | v2.0.3 | Yes |
| sidecar.image | example/sidecar:v2.0.3 | |
EOF
cat > README.md << 'EOF'
<!-- plane-compat:start -->
| Plane | app chart | Released |
|---|---|---|
| v2.0.3 | 1.4.0 and later | 2026-12-01 |
<!-- plane-compat:end -->
EOF
sed -i.bak 's/^version:.*/version: 0.9.0/; s/^appVersion:.*/appVersion: "v2.0.3"/' charts/tagged/Chart.yaml
cat > charts/tagged/values.yaml << 'EOF'
image:
  repository: example/tagged
  tag: v2.0.3
EOF
printf '{{- $tag := .Values.image.tag | default "v2.0.3" }}\nimage: {{ $tag }} # not v2.0.30\n' > charts/tagged/templates/tag.yaml
sed -i.bak 's/^version:.*/version: 3.1.0/' charts/plain/Chart.yaml
rm -f charts/*/Chart.yaml.bak
commit "chore: initial charts"
git push -q origin master
git tag app-1.4.2 && git push -q origin app-1.4.2
git checkout -q -b preview && git push -q origin preview
S=.github/scripts-under-test

check() { # <base ref> <head ref> -> exit code of check-pr.sh
  set +e
  BASE_REF=$1 HEAD_REF=$2 BASE_SHA=$(git rev-parse "origin/$1") HEAD_SHA=$(git rev-parse HEAD) LINT=0 \
    "$S/check-pr.sh" > "$tmp/check.log" 2>&1
  local rc=$?
  set -e
  return $rc
}

# --- check-pr.sh: into preview ------------------------------------------------------------------
git checkout -q -b feature/template preview
echo "# tweak" >> charts/plain/templates/service.yaml && commit "fix(plain): tweak the service"
check preview feature/template && ok "preview PR without a version change passes" || fail "preview PR: $(cat "$tmp/check.log")"
sed -i.bak 's/^version:.*/version: 3.1.1/' charts/plain/Chart.yaml && rm charts/plain/Chart.yaml.bak && commit "chore: bump plain"
if check preview feature/template; then fail "a version change into preview passed"; fi
has "$tmp/check.log" "version goes from 3.1.0 to 3.1.1" "preview PR that bumps a version fails, with the reason"
check preview back-merge/x && ok "a back-merge/* branch may carry versions" || fail "back-merge: $(cat "$tmp/check.log")"
git checkout -q preview && git branch -q -D feature/template
git checkout -q -b feature/new-chart preview
helm create charts/fresh > /dev/null && commit "feat: add the fresh chart"
check preview feature/new-chart && ok "a new chart sets its own version on preview" || fail "new chart: $(cat "$tmp/check.log")"
git checkout -q preview && git branch -q -D feature/new-chart

# --- check-pr.sh: into master -------------------------------------------------------------------
git checkout -q -b feature/direct master
echo "# x" >> charts/plain/values.yaml && commit "fix: direct"
if check master feature/direct; then fail "a feature PR into master passed"; fi
has "$tmp/check.log" "comes from release/next .* or a hotfix" "PR into master from a feature branch fails"
git checkout -q -b hotfix/plain master && echo "# hot" >> charts/plain/values.yaml && commit "fix: hot"
if check master hotfix/plain; then fail "a hotfix without a bump passed"; fi
has "$tmp/check.log" "not higher than the released 3.1.0" "hotfix without a bump fails"
sed -i.bak 's/^version:.*/version: 3.1.1/' charts/plain/Chart.yaml && rm charts/plain/Chart.yaml.bak && commit "fix: bump plain for the hotfix"
check master hotfix/plain && ok "hotfix with a bump passes" || fail "hotfix: $(cat "$tmp/check.log")"
git checkout -q -b hotfix/app master && echo "# hot" >> charts/app/values.yaml
sed -i.bak 's/^version:.*/version: 1.4.2/' charts/app/Chart.yaml && rm charts/app/Chart.yaml.bak && commit "fix: app"
git -C "$tmp/origin.git" tag app-1.4.3 master
sed -i.bak 's/^version:.*/version: 1.4.3/' charts/app/Chart.yaml && rm charts/app/Chart.yaml.bak && commit "fix: app 1.4.3"
if check master hotfix/app; then fail "a hotfix to a released version passed"; fi
has "$tmp/check.log" "app 1.4.3 is already released" "hotfix to an already-released version fails"
git -C "$tmp/origin.git" tag -d app-1.4.3 > /dev/null
git checkout -q preview

# --- promote.sh -------------------------------------------------------------------------------
echo "# fix" >> charts/plain/templates/service.yaml && commit "[INFRA-1] fix(plain): a fix (#10)"
echo "# feat" >> charts/tagged/templates/tag.yaml && commit "feat(tagged): a feature (#11)"
git push -q origin preview

promote() { # <releases> -> exit code; OUT in $tmp/out
  git checkout -q -B release/next origin/preview
  rm -rf "$tmp/out"
  set +e
  RELEASES="$1" OUT_DIR="$tmp/out" CONF=.github/release-train.conf "$S/promote.sh" > "$tmp/promote.log" 2>&1
  local rc=$?
  set -e
  return $rc
}

NOTES="Heads-up from the release." promote "app=v2.0.4" || fail "promote: $(cat "$tmp/promote.log")"
eq "$(field version charts/plain/Chart.yaml)" 3.1.1 "a fix on preview is a patch"
eq "$(field version charts/tagged/Chart.yaml)" 0.10.0 "a feat on preview is a minor, even when the release alone is a patch"
eq "$(field version charts/app/Chart.yaml)" 1.4.3 "a tied chart with no change of its own gets a patch"
eq "$(field appVersion charts/app/Chart.yaml)" 2.0.4 "the tied chart's appVersion follows the release"
eq "$(field planeVersion charts/app/values.yaml)" v2.0.4 "planeVersion follows the release"
has charts/app/values.yaml "image: example/sidecar:v2.0.4" "image=<repo> moves the image tag"
has charts/app/questions.yml "default: v2.0.4" "the planeVersion question follows"
has charts/app/questions.yml "default: keep" "other questions stay"
has charts/app/README.md "planeVersion=v2.0.4" "README install example follows"
has charts/app/README.md "need planeVersion v2.0.3\+" "README prose minimum stays"
has charts/app/README.md "\| planeVersion \| v2.0.4 \|" "README values row follows"
has README.md "\| v2.0.4 \| 1.4.3 and later \| " "compat table gets a new top row"
has README.md "\| v2.0.3 \| 1.4.0 – 1.4.2 \|" "the previous top row closes at the old chart version"
eq "$(field appVersion charts/tagged/Chart.yaml)" v2.0.4 "app-tag chart's appVersion follows with its prefix"
has charts/tagged/values.yaml "tag: v2.0.4" "app-tag moves the values tag"
has charts/tagged/templates/tag.yaml 'default "v2.0.4"' "app-tag moves the template default"
has charts/tagged/templates/tag.yaml "not v2.0.30" "app-tag leaves longer versions alone"
has "$tmp/out/title.txt" "^release: app v2.0.4 \(app 1.4.3, plain 3.1.1, tagged 0.10.0\)$" "the title names the release and versions"
has "$tmp/out/body.md" "^Heads-up from the release.$" "the release's notes go in the body"
has "$tmp/out/body.md" 'release-train releases="app=v2.0.4"' "the body records the releases for the next run"
has "$tmp/out/body.md" "fix\(plain\): a fix \(#10\)" "the body lists each chart's changes"
eq "$(git log -1 --format=%s)" "$(cat "$tmp/out/title.txt")" "the commit carries the title"
git diff --quiet || fail "promote.sh left uncommitted changes"
ok "nothing left uncommitted"

promote "app=v2.1.0" || fail "promote minor: $(cat "$tmp/promote.log")"
eq "$(field version charts/app/Chart.yaml)" 1.5.0 "a new Plane minor is a chart minor (minor-on-plane-minor)"

promote "app=v2.1.0-rc1" || fail "promote rc: $(cat "$tmp/promote.log")"
eq "$(field version charts/app/Chart.yaml)" 1.4.2 "an rc moves no chart"
has "$tmp/out/summary.md" "app: v2.1.0-rc1 is not a final release" "and says why"

promote "app=v2.0.2" || fail "promote older: $(cat "$tmp/promote.log")"
has "$tmp/out/summary.md" "app: on v2.0.3, newer than v2.0.2" "an older release does not move a chart back"

if promote "nope=v1.0.0"; then fail "an unknown source passed"; fi
has "$tmp/promote.log" "no chart in .* follows nope" "an unknown source fails"

git -C "$tmp/origin.git" tag plain-3.1.1 "$(git rev-parse origin/master)"
if promote ""; then fail "promoting to a released version passed"; fi
has "$tmp/promote.log" "plain 3.1.1 is already released" "promoting onto a released tag fails"
git -C "$tmp/origin.git" tag -d plain-3.1.1 > /dev/null

# A breaking change, a hotfix on master that preview lacks, then nothing to do.
git checkout -q preview
echo "# breaking" >> charts/plain/templates/deployment.yaml && commit "refactor(plain)!: rename a value (#12)"
git push -q origin preview
git checkout -q master && git merge -q --ff-only hotfix/plain && git push -q origin master
promote "" || fail "promote after hotfix: $(cat "$tmp/promote.log")"
eq "$(field version charts/plain/Chart.yaml)" 4.0.0 "a breaking change is a major, counted from master's hotfixed 3.1.1"
git merge-base --is-ancestor origin/master HEAD && ok "the promotion carries master's hotfix" || fail "hotfix not merged"
has "$tmp/out/title.txt" "^release: charts \(plain 4.0.0, tagged 0.10.0\)$" "a manual promotion's title"

# Merge it into master, back-merge, and then there is nothing left to promote.
git checkout -q master && git merge -q --no-ff -m "release (#13)" release/next && git push -q origin master
git checkout -q preview
"$S/back-merge.sh" > "$tmp/bm.log" 2>&1 || fail "back-merge: $(cat "$tmp/bm.log")"
git fetch -q origin
git merge-base --is-ancestor origin/master origin/preview && ok "back-merge puts master into preview" || fail "back-merge"
"$S/back-merge.sh" > "$tmp/bm.log" 2>&1 && has "$tmp/bm.log" "already has everything" "a second back-merge does nothing"
rc=0
promote "" || rc=$?
eq "$rc" 3 "nothing to promote exits 3"

# --- preview-build.sh and publish-preview.sh ---------------------------------------------------
git checkout -q preview && git reset -q --hard origin/preview
echo "# feat" >> charts/app/templates/service.yaml && commit "feat(app): something (#14)"
OUT_DIR="$tmp/pkg" BUILD_NUMBER=7 "$S/preview-build.sh" > /dev/null
eq "$(cat "$tmp/pkg/built.txt")" "app 1.5.0-preview.7" "preview build: the changed chart, at its next version"
[ -f "$tmp/pkg/app-1.5.0-preview.7.tgz" ] && ok "preview build: the package is there" || fail "no package"
mkdir -p "$tmp/pages"
for n in 1 2 3; do OUT_DIR="$tmp/pkg" BUILD_NUMBER=$n "$S/preview-build.sh" > /dev/null; done
PAGES_DIR="$tmp/pages" PACKAGES_DIR="$tmp/pkg" KEEP=2 "$S/publish-preview.sh" > /dev/null
eq "$(cd "$tmp/pages/preview/charts" && ls | sort | tr '\n' ' ')" "app-1.5.0-preview.3.tgz app-1.5.0-preview.7.tgz " "the channel keeps the newest KEEP"
has "$tmp/pages/preview/index.yaml" "charts/app-1.5.0-preview.7.tgz" "the channel index lists them, relative to preview/"

# --- promote-run.sh, with a stand-in for gh --------------------------------------------------------
# The stand-in answers what promote-run.sh asks: the open promotion PR ($tmp/open-pr.json if there),
# create, edit, a merge (done for real on origin) and the merge commit. Every call goes to gh.log.
git push -q origin preview
git clone -q "$tmp/origin.git" "$tmp/merger" 2> /dev/null
mkdir -p "$tmp/bin"
cat > "$tmp/bin/gh" << 'GH'
#!/usr/bin/env bash
echo "gh $*" >> "$T/gh.log"
case "$1 $2" in
  "pr list") cat "$T/open-pr.json" 2> /dev/null || true ;;
  "pr create") echo "https://github.com/o/r/pull/42" ;;
  "pr merge")
    cd "$T/merger" && git fetch -q origin && git checkout -q -B master origin/master
    git merge -q --no-ff -m "promotion (#42)" origin/release/next && git push -q origin master
    git rev-parse HEAD > "$T/merged" ;;
  "pr view") cat "$T/merged" ;;
esac
GH
chmod +x "$tmp/bin/gh"
cat > .github/auto.conf << 'CONF'
AUTO_MERGE=true
RELEASE_WORKFLOW=release.yml
TIES=(
  "app app plane-version,minor-on-plane-minor,table=README.md,image=example/sidecar"
  "app tagged prefix=v,app-tag=example/tagged"
  "other plain prefix=v"
)
CONF
sed 's/^AUTO_MERGE=true/AUTO_MERGE=false/' .github/auto.conf > .github/manual.conf
commit "test: confs"
git push -q origin preview

run() { # <conf> <source> <release> [DRY_RUN] -> exit code; log in $tmp/run.log
  : > "$tmp/gh.log"
  local rc=0
  PATH="$tmp/bin:$PATH" LINT=0 T="$tmp" CONF=".github/$1" SOURCE="$2" RELEASE="$3" DRY_RUN="${4:-false}" \
    GITHUB_REPOSITORY=o/r GITHUB_STEP_SUMMARY="$tmp/run.log" "$S/promote-run.sh" >> "$tmp/run.log" 2>&1 || rc=$?
  return $rc
}

: > "$tmp/run.log"
run manual.conf app v2.1.0-rc2 || fail "rc run: $(cat "$tmp/run.log")"
has "$tmp/run.log" "not a final release" "promote-run: an rc promotes nothing"
if [ -s "$tmp/gh.log" ]; then fail "gh called: $(cat "$tmp/gh.log")"; fi
ok "promote-run: and calls no gh"

run manual.conf app v2.0.5 true || fail "dry run: $(cat "$tmp/run.log")"
if git ls-remote --exit-code --heads origin release/next > /dev/null; then fail "a dry run pushed release/next"; fi
ok "promote-run: a dry run pushes nothing"
has "$tmp/run.log" "Dry run" "promote-run: a dry run shows the commit"

run manual.conf app v2.0.5 || fail "manual run: $(cat "$tmp/run.log")"
git ls-remote --exit-code --heads origin release/next > /dev/null || fail "no release/next"
ok "promote-run: pushes release/next"
has "$tmp/gh.log" "^gh pr create .*--base master --head release/next" "promote-run: opens the PR into master"
lacks "$tmp/gh.log" "pr merge" "promote-run: AUTO_MERGE=false leaves it for a release manager"

printf '{"number": 42, "body": "x\\n<!-- release-train releases=\\"app=v2.0.5\\" -->"}' > "$tmp/open-pr.json"
run manual.conf other v1.17.0 || fail "second release: $(cat "$tmp/run.log")"
has "$tmp/gh.log" "^gh pr edit 42 .*--title release: other v1.17.0, app v2.0.5 " "promote-run: an open PR keeps its release and adds the new one"
git fetch -q origin
eq "$(git show origin/release/next:charts/plain/Chart.yaml | sed -nE 's/^appVersion: "?([^"]*)"?/\1/p')" v1.17.0 "promote-run: the new release's chart moves"
eq "$(git show origin/release/next:charts/app/Chart.yaml | sed -nE 's/^appVersion: "?([^"]*)"?/\1/p')" 2.0.5 "promote-run: the earlier release's chart stays moved"
rm "$tmp/open-pr.json"

run auto.conf app v2.0.5 || fail "auto run: $(cat "$tmp/run.log")"
has "$tmp/gh.log" "^gh pr merge 42 .*--merge" "promote-run: AUTO_MERGE=true merges with a merge commit"
merged=$(cat "$tmp/merged")
has "$tmp/gh.log" "^gh workflow run release.yml .*--ref master -f sha=$merged -f base_sha=$(git -C "$tmp/merger" rev-parse "$merged^1")" "promote-run: starts the release for exactly the merge"
git fetch -q origin
git merge-base --is-ancestor origin/master origin/preview || fail "no back-merge"
ok "promote-run: back-merges master into preview"

echo "All $pass checks passed."
