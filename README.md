# gh-amp

[![OpenSSF Scorecard](https://api.scorecard.dev/projects/github.com/fini-net/gh-amp/badge)](https://scorecard.dev/viewer/?uri=github.com/fini-net/gh-amp)
[![OpenSSF Best Practices](https://www.bestpractices.dev/projects/17377/badge)](https://www.bestpractices.dev/projects/17377)
[![codecov](https://codecov.io/gh/fini-net/gh-amp/graph/badge.svg)](https://codecov.io/gh/fini-net/gh-amp)
![GitHub Issues](https://img.shields.io/github/issues/fini-net/gh-amp)
![GitHub Pull Requests](https://img.shields.io/github/issues-pr/fini-net/gh-amp)
![GitHub License](https://img.shields.io/github/license/fini-net/gh-amp)
![GitHub watchers](https://img.shields.io/github/watchers/fini-net/gh-amp)

A GitHub CLI extension that streamlines the PR review workflow. `amp` stands for
**Approve, Merge, Pull** -- the three actions that make up the core PR workflow.

![gh amp banner image](docs/gh-amp-banner.png)

## Installation

```bash
gh extension install fini-net/gh-amp
```

For the best experience with `gh-amp` we recommend you install our
[other github extension "gh-observer"](https://github.com/fini-net/gh-observer),
but it is not required.

```bash
gh extension install fini-net/gh-observer
```

`gh-observer` provides a more informative and attractive summary of the
GitHub Actions that hae run on a pull request.

### Pre-requisites

For using this tool you will need to have `jq` installed.  On MacOS:

```bash
brew install jq
```

For Debian/Ubuntu-based Linux you can install it with:

```bash
sudo apt-get install jq
```

For developing in this repo, the `.just/lib/install-prerequisites.sh`
script will take care of installing everything.

## Demo

Here is an animation showing `gh amp review` on a PR in the
[gh-observer repo](https://github.com/fini-net/gh-observer):

![animation of gh amp review](docs/review-demo.gif)

Note: this demo merges a PR with known CI failures because the
[gh-observer repo](https://github.com/fini-net/gh-observer) uses
[`Super-Linter`](https://github.com/super-linter/super-linter) and
intentionally keeps some linting failures active to exercise CI
status display. `gh amp` correctly reports these failures — the
merge proceeds because the failures are expected in that repo.

## Commands

### `gh amp review`

Interactive workflow: select a PR, view its details, then approve, merge, and
pull it. This is the primary use case for the extension.

```bash
# Interactive review for current repo
gh amp review

# Review PRs in a specific repo
gh amp review -R fini-net/gh-amp

# Review only PRs by a specific author
gh amp review --author @me

# Review with a different merge strategy
gh amp review --merge-strategy rebase
```

The review command shows the PR diff, then presents a menu with options to:

1. View CI status
2. Approve PR
3. Merge PR (configurable strategy: squash, merge, or rebase)
4. Sync base branch (checkout and pull the base branch)
5. Approve + Merge + Sync (full workflow)
6. Open in browser
7. Run gh observer (watch CI) — only shown when [gh-observer](https://github.com/fini-net/gh-observer) is installed
8. Mark ready for review — only shown for draft PRs

Draft PRs are marked with a grey PR number (green for ready PRs, matching
`gh pr list`) and a dim `(draft)` suffix after the title in `gh amp list` and
the review picker, and shown as `state: OPEN (draft)` in the review header.
Because draft PRs cannot be merged, `gh amp review` blocks the merge and
full-workflow actions on a draft PR until it is marked ready for review;
approving a draft is allowed (with a warning) so you can leave early review
feedback.

### `gh amp auto`

When Renovate or Dependabot bumps something you use everywhere, the same
update lands as a near-identical PR in a whole pile of repos. The first one
deserves a real look; the rest are just typing `5` over and over. Automated
mode reuses that one real review: a bot PR gets approved and merged without
prompting only when you already approved the same update in another repo in
scope.

```bash
# See what would merge, and which earlier approval justifies each one
gh amp auto --owner fini-net --dry-run

# Do it
gh amp auto --owner fini-net

# Limit it to a hand-picked set of repos
gh amp auto --repos fini-net/gh-amp,fini-net/gh-observer
```

It never runs unless you ask for it by name, and it needs an explicit scope:
`--owner` (every non-archived repo of that owner) and/or `--repos`. Nothing
outside that scope is read or touched.

"The same update" means all of these match:

- the bot (Renovate or Dependabot)
- the dependency, old version, and new version, parsed from a
  single-dependency title (grouped updates like "Update GitHub Actions
  (minor/patch)" are skipped)
- the change itself: the added and removed lines of the diff, compared after
  trimming whitespace and ignoring file names, line numbers, and context

A matching title alone is never enough. The earlier approval comes from
GitHub (bot PRs you reviewed), so it works from any machine. Your most recent
approve or request-changes review has to be an approval of that PR's current
head commit, so anything the bot pushed after you looked doesn't count.

A PR is skipped, and left open for a normal `gh amp review`, when it is a
draft, isn't cleanly mergeable, touches a lockfile (those legitimately differ
between repos), has failing or pending checks, or has checks whose status
can't be determined. Both the approval and the merge are pinned to the commit
that was checked: the approval is recorded against that commit (through the
reviews API, since `gh pr review` can't name one), and the merge uses
`gh pr merge --match-head-commit`, so a push in between makes the merge fail
instead of sneaking through. One repo failing doesn't stop the rest, nothing
is ever closed, and the run ends with a summary of what merged (each linked
to the approval it relied on), what was skipped and why, and what failed. The
exit status is nonzero when anything failed.

The summary also warns when a limit may have hidden something: a repo with
at least `--limit` open PRs (default 30) had the rest left unchecked, and an
approval search that hit its 100-result cap per bot didn't consider older
approvals.

Automated mode works on GitHub only: it doesn't sync local clones.

### `gh amp list`

List pull requests with optional filters.

```bash
# List open PRs for the current repo
gh amp list

# List PRs authored by you
gh amp list --author @me

# List PRs with a specific label
gh amp list --label bug

# List PRs in a different repo
gh amp list -R fini-net/gh-amp

# List merged PRs
gh amp list --state merged
```

### `gh amp status`

Show CI status for a pull request.

```bash
# Show status for current branch's PR
gh amp status

# Show status for a specific PR
gh amp status 42

# Show status for a PR in a different repo
gh amp -R fini-net/gh-amp status 42

# Show status with a different order of arguments
gh amp status 42 -R fini-net/gh-amp
```

## Flags

- **`-R, --repo`** -- Select another repository (`[HOST/]OWNER/REPO`)
- **`-A, --author`** -- Filter by PR author
- **`-l, --label`** -- Filter by label
- **`-s, --state`** -- Filter by state: `open`, `closed`, `merged`, `all` (default: `open`)
- **`-L, --limit`** -- Maximum number of PRs to fetch (default: 30)
- **`-S, --search`** -- Search query for filtering PRs
- **`--merge-strategy`** -- Merge strategy: `squash`, `merge`, `rebase` (default: `squash`)
- **`--owner`** -- `auto` only: scope to every non-archived repo of this owner
- **`--repos`** -- `auto` only: scope to these comma-separated `OWNER/REPO` repos
- **`--dry-run`** -- `auto` only: show what would merge, and why, without acting
- **`--version`** -- Show version
- **`-h, --help`** -- Show help

## Verifying Releases

Each tagged release ships a signed asset bundle: the tagged tree as a tarball,
a cosign keyless signature, a CycloneDX SBOM, `checksums.txt`, SLSA build
provenance, and GitHub-native artifact attestations. To verify all the
signature and provenance layers in one pass:

```bash
just verify-release vX.Y.Z   # or no argument for the latest release
```

Manual verification commands and what covers what are documented in the
[Security Policy](.github/SECURITY.md).

## Contributing

- [Code of Conduct](.github/CODE_OF_CONDUCT.md)
- [Contributing Guide](.github/CONTRIBUTING.md) includes a step-by-step guide to our
  [development process](.github/CONTRIBUTING.md#development-process).

## Support & Security

- [Getting Support](.github/SUPPORT.md)
- [Security Policy](.github/SECURITY.md)
