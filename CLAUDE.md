# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Repository Purpose

This is `gh-amp`, a GitHub CLI extension that streamlines the PR review workflow
by providing an interactive interface to approve, merge, and pull PRs. The name
`amp` stands for **Approve, Merge, Pull**.

## Extension Architecture

The extension is a single bash script (`gh-amp`) that implements four subcommands:

- **`gh amp list`** -- List pull requests with filters (author, label, state, search, repo)
- **`gh amp status [PR]`** -- Show CI status for a PR (or current branch's PR)
- **`gh amp review`** -- Interactive workflow: select a PR, then approve/merge/pull
- **`gh amp auto`** -- Opt-in automated mode: approve and merge bot PRs whose same update the current user already approved in another in-scope repo (`--owner`/`--repos`, `--dry-run`)

The script uses `gh` CLI commands under the hood (`gh pr list`, `gh pr checks`,
`gh pr review --approve`, `gh pr merge`, `gh pr view`) and `jq` for JSON parsing.

### gh-amp script internals

Global variables (`REPO`, `STATE`, `LIMIT`, `AUTHOR`, `LABEL`, `SEARCH`, `MERGE_STRATEGY`,
`AUTO_OWNER`, `AUTO_REPOS`, `DRY_RUN`) hold
filter/config state. `main()` parses all flags into these globals before dispatching to subcommands,
so flags can appear anywhere on the command line before the subcommand name.

Key functions and their roles:

- `sanitize()` -- Strips ANSI color codes from strings; used before displaying jq-extracted values in the menu to prevent escape code leakage
- `pr_list_args()` -- Builds a shared `gh pr list` args array from globals (used by both `cmd_list` and `select_pr`)
- `select_pr()` -- Interactive numbered menu; prints PR number to stdout for capture by caller
- `review_pr()` -- Infinite loop presenting a numbered action menu for a single PR; shows full PR diff before the menu on each iteration; blocks merge actions on draft PRs and warns before approving them
- `approve_pr()` / `merge_pr()` / `pull_pr()` -- Individual action steps called by the review loop. `pull_pr()` checks out and pulls the base branch to sync it locally. `merge_pr --head SHA` pins the merge with `--match-head-commit`; `approve_pr --head SHA` approves through `gh api .../reviews` with `commit_id` (resolving OWNER/REPO from `$REPO`).
- `draft_marker()` / `mark_ready()` -- Draft PR support: `draft_marker()` renders the dim "(draft)" title suffix from the jq `isDraft` value (only exact `true` counts); `mark_ready()` flips a draft PR to ready via `gh pr ready` (review menu option 8, shown for drafts only)
- `cmd_auto()` -- Automated mode (issue #74). `auto_scope_repos()` builds the hard scope boundary; `build_approval_candidates()` turns a `gh search prs --reviewed-by @me` into title-keyed candidates; `auto_repo()` walks one repo's open bot PRs (shadowing `REPO` with `local` so `checks_status()` sees it) and records merged/skipped/failed entries, plus `auto_warn()` warnings when a PR list fills `LIMIT` or a search fills `AUTO_SEARCH_LIMIT`; `find_approval()` verifies candidates lazily through `cached_source_key()` / `source_key()` (latest deciding review must approve the head commit). Matching lives in pure helpers: `bot_name()`, `parse_update_title()`, `normalize_diff()`, `update_key()` (bot|dependency|old|new|sha256 of the normalized diff), and `is_lockfile()`

## Development Commands

### Extension development

- `just run <args>` - Run `./gh-amp` directly without installing (e.g., `just run list`)
- `just build` - Full dev cycle: shellcheck, uninstall, reinstall
- `just install` - Install locally via `gh extension install .`
- `just uninstall` - Remove with `gh extension remove gh-amp`
- `just shellcheck-amp` - Run shellcheck on the `gh-amp` script

### Testing

- `just test` - Run the function test suite (`.just/lib/gh-amp-test.sh`), the
  seed corpus for the fuzz targets; also shellchecks the test scripts
- `just fuzz [time]` - Opt-in randomized fuzzing of the gh-amp helpers for a
  time-boxed burst (default 30s), fixed seed for reproducibility
- `just coverage` - Run the function test suite under kcov and flatten the
  Cobertura report to `coverage/cobertura.xml` (scoped to `gh-amp` only);
  requires kcov (`brew install kcov` on macOS; CI copies the binary out
  of the digest-pinned `kcov/kcov` image)

The test suite sources the `gh-amp` script (its `main()` is guarded to run
only when executed, not sourced) and asserts invariants on the functions
that parse or render untrusted input: `sanitize()`, `valid_menu_choice()`,
`resolve_owner_repo()`, `lookup_check_status()`, `classify_check_buckets()`,
`refine_checks_status()`, `draft_marker()`, `number_color()`, `bot_name()`,
`parse_update_title()`, `normalize_diff()`, `update_key()`, `is_lockfile()`,
and the batch PR-number filter. It also drives the gh-backed and interactive code end to
end -- `pr_list_args()`, `fetch_prs_json()`, `checks_status()`,
`batch_checks_status()`, `cmd_list()`, `cmd_status()`, `select_pr()`,
`review_pr()` (every menu action), `cmd_review()`, `cmd_auto()`, and `main()` flag
parsing -- through a scripted stub harness: `make_stub_dir` builds `gh` and
`git` stubs on a hermetic `PATH` (`<stubdir>/bin:/usr/bin:/bin`, so a real
`gh-observer` on the developer's PATH can't leak in) that log every
invocation and serve fixtures chosen by env vars (`PR_LIST_FILE`,
`PR_VIEW_FILE`, `GRAPHQL_FILE`, `GH_FAIL_MERGE`, ...; with `FX_DIR` set,
answers are routed per repo and PR number for `cmd_auto`'s multi-repo
fixtures built by `make_auto_fixtures`), and
`drive INPUT [VAR=val...] -- cmd` runs a function with menu answers on
stdin, capturing `out`/`err`/`rc`. Assert issued commands with
`assert_called` / `assert_not_called` / `assert_no_calls`.
Because `drive` runs functions inside `$(…)`, where bash ignores `set -e`,
errexit behavior is tested by driving the real script as its own process
(`drive ... -- "$BASH" "$AMP" review`), as in `test_review_survives_failures`.

The fuzz driver (`.just/lib/gh-amp-fuzz.sh`) generates
adversarial input (escape soup, oversized numerics, malformed repo targets,
hostile bucket JSON) against the same invariants. This is the bash analogue
of gh-observer's Go fuzz targets.

The live test recipes run from `../gh-observer/` (requires that repo checked
out as a sibling):

- `just test_list` - Run `gh amp list` against gh-observer repo
- `just test_review` - Run `gh amp review` against gh-observer repo

CI (`.github/workflows/tests.yml`) runs `just shellcheck-amp`, `just test`,
and `just coverage` on push to main and on PRs, and uploads the report to
codecov.io with OIDC authentication (`use_oidc: true`, no upload token; the
Codecov GitHub App must be installed). Fork and Dependabot PRs cannot mint
OIDC tokens, so the upload step is skipped there. Coverage status behavior
lives in `codecov.yml` (patch check informational).

Install all development prerequisites with `.just/lib/install-prerequisites.sh`.

### Standard development cycle

1. `just branch <name>` - Create a new feature branch (format: `$USER/YYYY-MM-DD-<name>`)
2. Make changes and commit (first commit message becomes PR title)
3. `just pr` - Create PR, push changes, and watch checks
4. `just merge` - Squash merge PR, delete branch, return to main, and pull latest
5. `just sync` - Return to main branch and pull latest (escape hatch)

### Additional commands

- `just` or `just list` - Show all available recipes
- `just prweb` - Open current PR in browser
- `just again` - Push changes, update PR description, and watch GHAs
- `just pr_update` - Update the "Done" section of PR description with current commits
- `just pr_verify` - Add or append to "Verify" section from stdin (with timestamp)
- `just copilot_pick` - Interactively browse and select Copilot PR review suggestions using gum
- `just copilot_refresh` - Request a new Copilot review on current PR
- `just claude_review` - View Claude's latest PR code review comments
- `just release <version>` - Create a GitHub release with auto-generated notes
- `just release_age` - Check how long ago the last release was
- `just compliance_check` - Run custom repo compliance checks
- `just shellcheck` - Run shellcheck on all bash scripts in just recipes
- `just cue-verify` - Verify `.repo.toml` validity and flag configuration
- `just cue-sync-from-github` - Sync description and topics from GitHub API into `.repo.toml`
- `just repo_toml_generate` - Generate shell variables from `.repo.toml`
- `just repo_toml_check` - Check if generated file is up-to-date
- `just claude_permissions_sort` - Sort Claude Code permissions in canonical order
- `just claude_permissions_check` - Check Claude Code permissions structure
- `just checksums_verify` - Check local .just files against template versions
- `just checksums_diff <file>` - Show diff between local and latest template version
- `just update_from_template` - Update .just modules from template-repo (safe, preserves local mods)

### AI Review Workflows

**Copilot Review:**

1. `just pr` - Create PR (triggers initial Copilot review if enabled)
2. Make changes based on review feedback
3. `just copilot_refresh` - Request fresh review after changes
4. `just copilot_pick` - Browse suggestions interactively using gum

**Claude Review:**

1. `just pr` - Create PR (triggers initial Claude review if enabled)
2. `just claude_review` - View Claude's latest PR code review comments

## Justfile Architecture

### Modular justfile structure

The main `justfile` imports all ten modules in `.just/`:

- `.just/compliance.just` - Custom compliance checks for repo health (validates all GitHub community standards)
- `.just/gh-process.just` - Git/GitHub workflow automation (core PR lifecycle)
- `.just/pr-hook.just` - Optional pre-PR hooks for project-specific automation (e.g., Hugo rebuilds)
- `.just/shellcheck.just` - Shellcheck linting for bash scripts in just recipes
- `.just/cue-verify.just` - File format validation using Cue
- `.just/claude.just` - Claude Code permission management
- `.just/copilot.just` - GitHub Copilot integration recipes (interactive suggestion picker, review refresh)
- `.just/repo-toml.just` - Repository metadata extraction and shell variable generation
- `.just/template-sync.just` - Template synchronization and update system
- `.just/hooks.just` - Git hook management: `hooks_install` points `core.hooksPath` at the tracked `.githooks/` directory, downloading the pre-commit hook from template-repo when the repo has none; `hooks_uninstall` removes the setting

Template sync delivers a new `.just/*.just` module without adding its `import?`
line to the `justfile` (fini-net/template-repo#500), so after
`just update_from_template` brings in a module, check that the `justfile`
imports it before relying on its recipes.

### Repository metadata extraction

The `.just/repo-toml.just` module provides shell variable generation:

- **Variable generation** - Exports `.repo.toml` data as sourceable shell variables
- **Automatic derivation** - Computes `ORG_NAME` and `REPO_NAME` from URLs
- **Format conversion** - Handles TOML arrays as both bash arrays and CSV strings
- **Conditional logic** - Enables flag-based feature toggling in recipes

The generated `.just/repo-toml.sh` file is gitignored and regenerated on demand using `just repo_toml_generate`.

### Git/GitHub workflow details

The `.just/gh-process.just` module implements the entire PR lifecycle:

- **Branch creation** - Dated branches with `$USER/YYYY-MM-DD-<name>` format
- **PR creation** - First commit message becomes PR title, all commits listed in "Done" section of PR body
- **Sanity checks** - Prevents empty PRs, enforces branch strategy via hidden recipes (`_on_a_branch`, `_has_commits`, `_main_branch`, `_on_a_pull_request`, `_wait_for_checks`)
- **Check watching** - Polls GitHub checks every 5 seconds with smart waiting (waits up to 30s for checks to start)
- **AI integration** - After PR checks complete, conditionally displays GitHub Copilot and Claude Code review comments based on `.repo.toml` flags (`copilot-review` and `claude-review`)
- **Merge automation** - Squash merge, delete remote branch, return to main, pull latest
- **PR updates** - `pr_update` refreshes the "Done" section with current commits; `pr_verify` adds timestamped verification outputs
- **copilot_pick** - Fetches Copilot PR review suggestions and presents them in an interactive picker (requires gum)

### Repository metadata system

The `.repo.toml` file contains structured metadata:

- **about section** - Description, topics, and license
- **urls section** - Git SSH and web URLs
- **flags section** - Boolean feature flags (claude, claude-review, copilot-review, standard-release)

The `cue-verify` recipe validates `.repo.toml` in three stages:

1. Cue validates TOML structure and types against `docs/repo-toml.cue` schema
2. Validates flags match actual configuration (checks for required files)
3. Validates GitHub metadata sync (description and topics match GitHub API)

### Shellcheck integration

The `.just/shellcheck.just` module extracts and validates bash scripts:

- **Script extraction** - Uses awk to identify recipes with bash shebangs (`#!/usr/bin/env bash` or `#!/bin/bash`)
- **Automatic detection** - Scans all justfiles in repo (main `justfile` and `.just/*.just`)
- **Temporary file handling** - Creates temporary files for each script and runs shellcheck with `-x -s bash` flags
- **Exit code** - Returns 1 if issues found, 0 if all scripts pass

### Template sync system

The `.just/template-sync.just` module enables safe updates from template-repo:

- **Multi-version checksums** - Tracks all historical versions of .just modules in `.just/CHECKSUMS.json`
- **Safe updates** - Only modifies files matching a known template version
- **Local preservation** - Files with modifications are skipped and reported

The system uses core scripts in `.just/lib/`: `generate_checksums.sh`, `template_update.sh`.

### GitHub Actions

Workflows in `.github/workflows/`:

- **actionlint.yml** - Lints GitHub Actions workflow files
- **auto-assign.yml** - Automatically assigns issues/PRs to `chicks-net`
- **checkov.yml** - Security scanning for GitHub Actions (hard CI gate, outputs SARIF)
- **claude-code-review.yml** - Claude AI review automation
- **claude.yml** - Claude Code interactive integration (issue/PR comment triggers)
- **cue-verify.yml** - Validates `.repo.toml` format and flags
- **dependency-review.yml** - Scans PR dependency changes for known vulnerabilities
- **markdownlint.yml** - Enforces markdown standards using `markdownlint-cli2`
- **scorecards.yml** - OSSF Scorecard supply-chain security analysis
- **tests.yml** - Runs shellcheck, the function test suite (fuzz seed
  corpus), kcov coverage, and the Codecov upload (OIDC, no token secret)
- **zizmor.yml** - GHA security analysis with zizmor

### Markdown linting

Configuration in `.markdownlint.yml`:

- MD013 (line length) is disabled
- MD041 (first line h1) is disabled
- MD042 (no empty links) is disabled
- MD004 (list style) enforces dashes
- MD010 (tabs) ignores code blocks

Run locally: `markdownlint-cli2 **/*.md`

## Dependencies

### Required tools

- `just` - Command runner for all recipes
- `gh` - GitHub CLI for PR and release management
- `git` - Version control
- `jq` - JSON processor (used by `gh-amp` for parsing PR data)

### Optional tools

- **gum** - Interactive selection tool for `copilot_pick` recipe
  - Install: `brew install gum` (macOS) or see <https://github.com/charmbracelet/gum>
  - Usage: `just copilot_pick` (must be run from a branch with an open PR)

### Notes

- All git commands in `.just/gh-process.just` use standard git (no aliases required)
- just catches errors from commands when the recipe isn't a shebang form that runs another scripting engine
- just colors come from built-in constants: `{{GREEN}}`, `{{BLUE}}`, `{{RED}}`, `{{YELLOW}}`, `{{NORMAL}}`
- Hidden recipes (prefixed with `_`) are internal helpers and not shown in `just --list`
- Release notes for workflow changes are tracked in `.just/RELEASE_NOTES.md`
