# Releasing charts

Charts here are released with the app they deploy, not when a PR merges.

- **`preview`** is the default branch and takes every chart PR. A PR into `preview` leaves `version:` in
  `Chart.yaml` as it is; the PR check fails it otherwise.
- **`master`** holds released charts only. Every change to it publishes the charts it changed.
- **A promotion** moves `preview` to `master` through one PR from `release/next`. Its single commit sets
  the version of each chart that changed, and moves the charts tied to the release to it.

## When a promotion happens

| Trigger | Charts moved to the release |
|---|---|
| A final plane-ee release (`build-branch-ee.yml` in makeplane/plane-ee) | `plane-enterprise` (planeVersion, the version table in its README, the MCP image) and `plane-mcp-server` (appVersion and image tag) |
| A final community release (`build-branch.yml` in makeplane/plane) | `plane-ce` (planeVersion) |
| Actions → **Promote charts**, run by hand | none; only the charts that changed |

Every other chart that changed on `preview` goes along with its own bump. A release candidate promotes
nothing. The promotion PR waits for a release manager: review it, then merge it with a merge commit.

A promotion PR that is still open when the next release comes is updated, not replaced: it keeps the
releases it was opened for and adds the new one.

## How versions are set

For each chart, from the commits on `preview` since `master`, read as Conventional Commits: a breaking
change (`type!:` or a `BREAKING CHANGE:` footer) is a major bump, `feat` a minor, anything else a patch.
A chart tied to the release gets at least a patch, and `plane-enterprise` at least a minor when Plane moves to a new minor. A version that is already released is never
reused: the promotion stops instead.

Squash-merged PR titles are those commits, so **write the PR title as a Conventional Commit**
(`[INFRA-123] fix(plane-cloud): …`). That title decides the bump.

## Preview channel

Every push to `preview` publishes each chart that differs from `master` as a signed prerelease of its
next version, `<next>-preview.<n>`, at https://helm.plane.so/preview. Released charts are not touched, and Helm skips
prereleases unless asked:

```bash
helm repo add plane-preview https://helm.plane.so/preview
helm search repo plane-preview --devel --versions
helm upgrade --install <release> plane-preview/<chart> --version <x.y.z-preview.n>
```

These are for dev and test environments. Never pin a customer to one.

## A change that needs an unreleased app version

`preview` must be releasable at any time, with the app that is out now: a patch release of the current
line can ship while the next one is being built. Turn such a change on from `planeVersion`
(`semverCompare ">=4.3.0-0" .Values.planeVersion`), or keep it on a branch until the release is out. To
hold back something already merged, revert it on `preview`.

## Hotfix

For a fix that cannot wait for the next release (a CVE, a broken install):

1. Branch `hotfix/<work item>-<desc>` from `master`.
2. Fix it and bump the chart's `version:` (a patch).
3. Open the PR into `master`. Merging it publishes the chart.
4. `back-merge.yml` then merges `master` into `preview`.

## After a promotion merges

Merging the promotion PR (a merge commit, never a squash) starts `chart-releaser.yml`, which
publishes each chart that changed, and `back-merge.yml`, which merges `master` into `preview`.

If `master` does not merge cleanly into `preview`, the back-merge fails. Branch `back-merge/<name>`
from `preview`, merge `master` into it, resolve the conflict and open a PR into `preview` (the version
rule skips `back-merge/*` branches).

## Where it lives

- `.github/release-train.conf`: which chart each release moves and how, and whether promotions merge
  themselves.
- `.github/scripts/release-train/`: `promote.sh` (works out and commits a promotion), `bump-release.sh`
  (moves a chart to an app release), `check-pr.sh` (the PR rules), `preview-build.sh` and
  `publish-preview.sh` (the preview channel), `back-merge.sh`, and `test.sh`, which the PR check runs.
- Workflows: `pr-checks.yml`, `preview-channel.yml`, `promote.yml`, `back-merge.yml` and
  `chart-releaser.yml` (publishes from `master`).

## Repository settings

Set by an admin; the workflows rely on them.

- Default branch: `preview`.
- `preview`: pull request required, squash merge, required status check "Release train and lint", no
  force-push or deletion. Bypass for the **GitHub Actions** app (it pushes the back-merge).
- `master`: pull request required, merge commits only (a squash would break the next back-merge), no
  force-push or deletion, no required status check (a promotion PR is opened with `GITHUB_TOKEN`,
  which starts no checks, so `promote.yml` lints before opening it). One approval, from a release manager.
