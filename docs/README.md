# How this repository works

This repository holds the catalog of the Rancher charts in two branches, and every
workflow that moves charts between them runs from one of them.

## The branches

| Branch | What it is | What it has |
|---|---|---|
| `staging` | The default branch. Charts arrive here first, and everything is automated from here. | The catalog being built (`entries/`, `legacy/`, `assets/`, `index.yaml`), and every workflow, script and doc. |
| `production` | What customers see. | Only the catalog (`index.yaml`, `entries/`, `legacy/`, `assets/logos/`), the README, the files that GitHub Pages needs to serve it, and two small workflows. |

`production` has almost no workflows on purpose: it is the end product, and nothing there is
for anyone but the people who read the catalog. The workflows that write to it run
from `staging`, check `production` out by name, and open a pull request against it.
The two that live on `production` are the ones that have to: one moves the branch that
the git mirror serves, and one checks the published index. Anything else that has to
live there is a trade-off to decide, not a default.

Two things follow from it:

- A workflow can only be started by hand when its file is on the default branch, which
  is `staging`, so one place starts everything.
- A check on a pull request reads its workflow from the branch the pull request is
  for, so none would run on a pull request to `production`. The audit of `production` is
  a workflow of `staging` that starts on `pull_request_target`, which runs the workflow of
  the default branch for a pull request to another one, and the ruleset of `production`
  requires its check. It only reads the pull request as data, and nothing in it is run.

## The workflows

They are in `.github/workflows/`, and the logic that is more than a few lines is in a
script of `.github/scripts/` that can be run by hand. Each one has its purpose and its
inputs written at the top of its file. How to run the releases, step by step, is in the
[rancher/charts wiki](https://github.com/rancher/charts/wiki/2-%E2%80%90-Charts-V2-Release-System).

| Workflow | What it does | How it starts |
|---|---|---|
| `chart-staged` | Ships a chart that another repository pushed to the staging registry: writes its entry, rebuilds the index and opens a pull request to `staging`. | Dispatched by the repository that pushed the chart. |
| `audit` | Checks every pull request to `staging` against the staging registry. | A pull request to `staging`. |
| `audit-production` | Checks every pull request to `production` against the production registry, the legacy versions included, and is the check its ruleset requires. | A pull request to `production`. |
| `legacy-import` | Brings the versions of the old system (`release-v2.15`, Rancher 2.10 to 2.15) into `staging` as legacy versions: pushes each chart to the staging registry and opens a pull request with one commit for each family. | By hand. |
| `legacy-release` | Releases to `production` the legacy versions that `staging` has: copies each chart from the staging registry to the production one, and opens a pull request to `production`. It takes a `family` input, and a release of everything is more than one run can copy, so it is run a family at a time. | By hand. |
| `chart-released` | Releases to `production` the new versions that `staging` has: checks each chart, copies its images and the chart from the staging registry to the production one, and opens a pull request to `production`. It is a dry run by default, and only one account can start it. | By hand. |
| `chart-withdraw` | Withdraws a published version from the staging catalog: takes it out of `index.yaml` and opens a pull request that merges itself when the audit passes. One exact version, and a chart or a whole family. It is a dry run by default. | By hand. |
| `bump-assets` | Starts the bump of rancher-assets when a chart that Rancher pins gets a new version on `staging`, so it does not wait for the schedule there. | A merge to `staging` that changes entries. |
| `copy-to-dev` | Moves `dev-v2.16`, which the git mirror serves, to the head of `staging`. That branch is a copy and nothing else. | A merge to `staging`. |
| `copy-to-release` (on `production`) | Moves `release-v2.16`, which the git mirror serves, to the head of `production`. That branch is a copy and nothing else. | A merge to `production`. |
| `git-pages` (on `production`) | Waits for the GitHub Pages build and checks that the published index is the one of `production`. | A merged pull request to `production`. |
| `pages` | Not used: GitHub Pages publishes the `production` branch by itself, and `git-pages` checks the result. | By hand. |
| `auto-bump-manual-trigger` | Registers the manual chart bump on the default branch, because GitHub starts a manual workflow only if its file is there. The bump itself runs from the branch that is chosen. | By hand. |
| `retry-failed-jobs` | Re-runs the failed jobs of the build checks once, when the first attempt fails. | The build checks finish. |
| `copy-image` | Throwaway: copies one image from a registry to another. It is switched on and off with `gh workflow enable` and `disable`. | By hand. |

Start the ones that run by hand with `gh workflow run <file> --repo rancher/charts --ref staging`.

## The legacy versions

The versions of the old system are in `legacy/<chart>/<version>.yaml`: the entry of the
old index as it was, with its URL changed to point to the manifest of the chart in the
registry. `legacy-import` writes them to `staging`, and `legacy-release` to `production`.

- Both can run again at any time: what is done is not done twice, and a tag the registry
  has with the same content is adopted. A tag that has other content is never
  overwritten, and is reported.
- A version that fails does not stop the others. What went through is in the pull
  request, and the run fails at the end.
- **Merge their pull requests with a merge commit or a rebase, never a squash.** A squash
  would put every family in one commit.
- `legacy-release` installs the latest release of `cargueiro`, and its `cargueiro_version`
  input names another one.

## Credentials

The workflows read the registry and App credentials from Vault, as `chart-staged` does,
and `cargueiro` only sends each pair to its own registry. Reading the staging catalog and
pushing to it use the staging registry credentials. Writing the production registry uses
its own, which only the release workflows (`legacy-release` and `chart-released`) load. A dry run loads none.
