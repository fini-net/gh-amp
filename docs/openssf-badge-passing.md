# Filling Out the OpenSSF Best Practices Badge

This is a copy-paste companion for working through the badge form for
`gh-amp` at <https://www.bestpractices.dev/>, modeled on
[gh-observer's passing companion](https://github.com/fini-net/gh-observer/blob/main/docs/openssf-badge-passing.md).
Like gh-observer, gh-amp now has a badge entry — project
[17377](https://www.bestpractices.dev/projects/17377), currently
passing — so step one is opening it and clicking **Edit**, not adding
the project.

The goal here is the classic **passing** badge and nothing beyond it.
Silver is deliberately out of scope: several silver criteria (bus factor,
access continuity, formally defined roles and responsibilities, and
review requirements) presume more than one active maintainer, and a solo
project can't honestly claim them. Revisit silver only if the project
ever grows contributors.

The project page also shows "Baseline Level 1/2/3" meters; that's a
separate, newer OpenSSF Baseline initiative and out of scope for this
document, same as last time.

With this doc open in one window and the form in another, the whole thing
should take well under an hour. For once, writing bash pays off: the
entire cryptography section is "not applicable."

Criterion names, levels, and N/A availability below were checked against
the official `criteria/criteria.yml` in the ossf/best-practices-badge repo
(as of 2026-11-29), so the numbering should match the form exactly.

## How the form works

- Log in at <https://www.bestpractices.dev/> using a GitHub account with
  admin rights on `fini-net/gh-amp` (BadgeApp checks your rights before it
  lets you edit the entry). The entry exists as
  <https://www.bestpractices.dev/projects/17377> — open it and click
  **Edit** to work through the criteria. (The original run created it via
  **Add New Project**, which pre-filled name, description, and license
  from the GitHub API; the table below records what was entered.)
- The passing tier has 67 criteria in six sections: Basics (13), Change
  Control (9), Reporting (8), Quality (13), Security (16), Analysis (8).
  The section counters (`0/13`, etc.) tell you what's left.
- Each criterion takes one of four answers: **Met**, **Unmet**, **N/A**
  (where offered), or **Future**. To earn the passing badge: all MUST and
  MUST NOT criteria Met, all SHOULD criteria Met *or* Unmet with a
  justification, and all SUGGESTED criteria at least answered (Met,
  Unmet, or Future).
- Table rows labeled "(MUST, N/A)" or "(SHOULD, N/A)" are criteria where
  the form *offers* a not-applicable answer but gh-amp genuinely meets
  them, so they are answered **Met** anyway. N/A is saved for criteria
  that truly don't apply — the crypto subsection, criterion 22,
  criterion 30, and criterion 65.
- Many criteria have a URL field — paste the evidence link exactly where
  this doc says `(URL)`. Bare `blob/main/...` paths here are relative to
  <https://github.com/fini-net/gh-amp/>; use those so they stay stable.
- Save after each section. The form's session timeout has not gotten any
  friendlier since the gh-observer run; find out the hard way at your own
  risk.
- If you enter justification text that is a generic comment rather than a
  rationale, start it with `//` and a space.
- gh-amp implements no cryptography of its own, so all nine crypto
  criteria are N/A. The form offers a shortcut to mark the whole crypto
  subsection N/A for projects that don't implement crypto; if yours
  shows it, use it, otherwise paste the per-criterion justifications
  below.

## Quick facts for the General section

These are the short-answer fields at the top of the Basics section, before
the scored criteria.

| Field | Answer |
| --- | --- |
| Human-readable name | `gh-amp` |
| Brief description | The GitHub description: `amp makes it easier to approve/merge/pull pull requests` (the megaphone emoji is optional; the form takes plain text happily) |
| Project URL | `https://github.com/fini-net/gh-amp` |
| VCS repository URL | `https://github.com/fini-net/gh-amp` (same thing, and that's fine) |
| License | `GPL-2.0-only` (pick it from the SPDX dropdown) |
| Implementation languages | `Shell` — GitHub's language bar lists `Just` first, but the justfiles are tooling; the shipped software is bash |
| CPE name | Leave blank — this project has no CPE entry |

## Basics (13 criteria)

| # | Criterion (level) | Answer | Paste-ready justification | Evidence URL |
| --- | --- | --- | --- | --- |
| 1 | `description_good` (MUST) | Met | The README's first paragraph says what the tool is and what problem it solves: a GitHub CLI extension that streamlines the PR review workflow — approve, merge, pull — written for potential users, in plain language. | `blob/main/README.md` |
| 2 | `interact` (MUST) | Met | The README documents how to obtain the software (`gh extension install fini-net/gh-amp`), how to give feedback (GitHub issues, routed by SUPPORT.md), and how to contribute (link to CONTRIBUTING.md). | `blob/main/README.md` |
| 3 | `contribution` (MUST) (URL) | Met | The project uses GitHub issues and pull requests; CONTRIBUTING.md explains the contribution process step by step: discuss major changes in an issue first, fork, branch, commit, open a PR, and check the GitHub Actions on it. | `blob/main/.github/CONTRIBUTING.md` |
| 4 | `contribution_requirements` (SHOULD) (URL) | Met | CONTRIBUTING.md states the requirements for acceptable contributions: good commit messages, major changes discussed in an issue first, and PRs whose GitHub Actions checks come up green; the PR template's verify section asks for positive and negative test cases. | `blob/main/.github/CONTRIBUTING.md` |
| 5 | `floss_license` (MUST) | Met | Released under GPL-2.0-only, an OSI-approved and FSF-free license. Full text is in the top-level LICENSE file. | `blob/main/LICENSE` |
| 6 | `floss_license_osi` (SUGGESTED) | Met | GPL-2.0 is approved by the Open Source Initiative. | `blob/main/LICENSE` |
| 7 | `license_location` (MUST) (URL) | Met | The license is posted as a top-level file named LICENSE, the standard location. | `blob/main/LICENSE` |
| 8 | `documentation_basics` (MUST) | Met | The README covers installation (`gh extension install`), prerequisites (jq, with install commands per platform), and how to start and use all three subcommands with examples; SECURITY.md covers secure use, including what the tool does not do with your credentials and how to verify signed releases. | `blob/main/README.md` |
| 9 | `documentation_interface` (MUST) | Met | The external interface is a CLI. The README documents every subcommand (`list`, `review`, `status`), all flags with defaults, and usage examples; the Flags section is the full reference, and `--help` output mirrors it. | `blob/main/README.md` |
| 10 | `sites_https` (MUST) | Met | The project website, repository, and download URLs are all GitHub HTTPS URLs. | <https://github.com/fini-net/gh-amp> |
| 11 | `discussion` (MUST) | Met | GitHub issue and pull request discussions: searchable, URL-addressable, open to new participants, no proprietary client required. | <https://github.com/fini-net/gh-amp/issues> |
| 12 | `english` (SHOULD) | Met | All documentation, code comments, and issue discussions are in English. | `blob/main/README.md` |
| 13 | `maintained` (MUST) | Met | The project is actively maintained: six tagged releases through v0.6 (November 2026), commits within the last week, and every issue filed to date has been handled. | <https://github.com/fini-net/gh-amp/releases> |

## Change Control (9 criteria)

| # | Criterion (level) | Answer | Paste-ready justification | Evidence URL |
| --- | --- | --- | --- | --- |
| 14 | `repo_public` (MUST) | Met | The source repository is publicly readable at the project URL. | <https://github.com/fini-net/gh-amp> |
| 15 | `repo_track` (MUST) | Met | Git tracks what changed, who changed it, and when for every commit. | <https://github.com/fini-net/gh-amp/commits/main/> |
| 16 | `repo_interim` (MUST) | Met | Development happens on dated per-PR branches merged into main; every interim commit between releases is public in the repository. | <https://github.com/fini-net/gh-amp/commits/main/> |
| 17 | `repo_distributed` (SUGGESTED) | Met | The project uses git. | <https://github.com/fini-net/gh-amp> |
| 18 | `version_unique` (MUST) | Met | Every release has a unique version identifier: a git tag (v0.1 through v0.6). | <https://github.com/fini-net/gh-amp/tags> |
| 19 | `version_semver` (SUGGESTED) | Met | Tags use `vMAJOR.MINOR` semantic-versioning style, with the patch level omitted while zero. | <https://github.com/fini-net/gh-amp/tags> |
| 20 | `version_tags` (SUGGESTED) | Met | Each release is identified in the version control system with a git tag — six tags to date. | <https://github.com/fini-net/gh-amp/tags> |
| 21 | `release_notes` (MUST) (URL) | Met | Every release on the GitHub releases page carries human-readable release notes: a per-PR "What's Changed" summary with issue and PR links, plus a full-changelog diff link (generated by the `just release` recipe). | <https://github.com/fini-net/gh-amp/releases> |
| 22 | `release_notes_vulns` (MUST, N/A) | N/A | No publicly known runtime vulnerabilities with CVE assignments have been fixed in any release — no CVEs exist for this project. Revisit if one is ever assigned. | <https://github.com/fini-net/gh-amp/releases> |

## Reporting (8 criteria)

| # | Criterion (level) | Answer | Paste-ready justification | Evidence URL |
| --- | --- | --- | --- | --- |
| 23 | `report_process` (MUST) (URL) | Met | Users submit bug reports via the GitHub issue tracker; CONTRIBUTING.md explains what a useful report looks like (output samples and exact error messages as text, not screenshots) and SUPPORT.md routes questions, bugs, and security issues. | <https://github.com/fini-net/gh-amp/issues> |
| 24 | `report_tracker` (SHOULD) | Met | GitHub's issue tracker is used for individual issues. | <https://github.com/fini-net/gh-amp/issues> |
| 25 | `report_responses` (MUST) | Met | Every bug report filed to date has been acknowledged — in most cases by the fixing PR that references the issue; the response need not include a fix, but here it usually did. | <https://github.com/fini-net/gh-amp/issues?q=is%3Aissue> |
| 26 | `enhancement_responses` (SHOULD) | Met | Enhancement requests get responses: draft-PR detection (#49), the check-rollup fallback (#51), and the fuzz-target extension (#55) each went from issue to shipped release; requests that get declined are answered with rationale. | <https://github.com/fini-net/gh-amp/issues?q=is%3Aissue+label%3Aenhancement> |
| 27 | `report_archive` (MUST) (URL) | Met | Issues and pull requests are publicly archived and searchable. | <https://github.com/fini-net/gh-amp/issues?q=> |
| 28 | `vulnerability_report_process` (MUST) (URL) | Met | SECURITY.md publishes the process for reporting vulnerabilities, including what belongs upstream (gh, jq, GitHub) and what belongs here. | `blob/main/.github/SECURITY.md` |
| 29 | `vulnerability_report_private` (MUST) (URL) | Met | SECURITY.md's Reporting a Vulnerability section provides a private email channel and asks reporters not to open public issues. | `blob/main/.github/SECURITY.md` |
| 30 | `vulnerability_report_response` (MUST, N/A) | N/A | No vulnerability reports have been received in the last 6 months. | (none) |

## Quality (13 criteria)

| # | Criterion (level) | Answer | Paste-ready justification | Evidence URL |
| --- | --- | --- | --- | --- |
| 31 | `build` (MUST, N/A) | Met | gh-amp is a bash script, so the source is the executable — but the usable artifact is the installed gh extension, and `just build` rebuilds it in one step: shellcheck the script, then uninstall and reinstall the extension from the working tree. | `blob/main/justfile` |
| 32 | `build_common_tools` (SUGGESTED) | Met | Built and installed with standard, widely used tooling: bash, `gh extension install`, and `just` for task automation. | `blob/main/justfile` |
| 33 | `build_floss_tools` (SHOULD) | Met | The entire toolchain — bash, just, shellcheck, the gh CLI — is FLOSS. | `blob/main/justfile` |
| 34 | `test` (MUST) | Met | A function test suite (`.just/lib/gh-amp-test.sh`, 13 test functions) asserts invariants on the helpers that parse and render untrusted GitHub API data; it doubles as the seed corpus for the fuzz targets. CI runs it on every push and pull request, and `just test` invokes it locally. | `blob/main/.github/workflows/tests.yml` |
| 35 | `test_invocation` (SHOULD) | Met | One standard invocation for this repo: `just test` (which shellchecks the test scripts, then runs the suite); CI uses the same recipe. | `blob/main/justfile` |
| 36 | `test_most` (SUGGESTED) | Unmet | The function suite deliberately targets the code that parses and renders untrusted API data — sanitize, menu-choice validation, repo resolution, check-status classification, draft markers, colors — which is covered thoroughly, along with fuzz seeds for its edge cases. The interactive gh-driven flows are exercised by live recipes (`just test_list`, `just test_review`) instead of unit tests, so overall line coverage sits low (see the Codecov badge). That is not "most of the functionality," so this is answered Unmet rather than Met. | (none) |
| 37 | `test_continuous_integration` (SUGGESTED) | Met | The CI workflow runs shellcheck, the function test suite, and kcov coverage on every push to main and every pull request. | `blob/main/.github/workflows/tests.yml` |
| 38 | `test_policy` (MUST) | Met | The standing policy (informal is enough per the criterion) is that changes to the parsing and display helpers come with function tests: the PR template's verify section asks contributors how they verified the change and whether they included positive and negative test cases, and the maintainer's practice, visible in the history, adds tests for each new helper capability. | `blob/main/.github/pull_request_template.md` |
| 39 | `tests_are_added` (MUST) | Met | Recent major changes each shipped with tests: the input-hardening work created the suite and fuzz targets (#41), draft-PR detection added the draft-marker tests (#50), the check-rollup fallback added its fallback test (#54), and the fuzz-target extension landed with the classify-buckets corpus (#58). | `blob/main/.just/lib/gh-amp-test.sh` |
| 40 | `tests_documented_added` (SUGGESTED) | Met | The test-adding expectation is written down in the instructions for change proposals: the PR template's verify section explicitly asks for positive and negative test cases. | `blob/main/.github/pull_request_template.md` |
| 41 | `warnings` (MUST, N/A) | Met | shellcheck is the linter for this language, running as a pre-commit hook and as a hard CI gate; the script itself runs bash in safe mode (`set -euo pipefail`). | `blob/main/.pre-commit-config.yaml` |
| 42 | `warnings_fixed` (MUST, N/A) | Met | shellcheck findings block CI (`just shellcheck-amp` gates every push and PR, and `just test` also shellchecks the test scripts); the codebase is kept warning-clean. | `blob/main/.github/workflows/tests.yml` |
| 43 | `warnings_strict` (SUGGESTED, N/A) | Met | ShellCheck reports down to style severity by default — the recipes apply no severity filtering (`shellcheck -x -s bash`) — and the script and test harnesses run under `set -euo pipefail`. | `blob/main/justfile` |

## Security (16 criteria)

| # | Criterion (level) | Answer | Paste-ready justification | Evidence URL |
| --- | --- | --- | --- | --- |
| 44 | `know_secure_design` (MUST) | Met | SECURITY.md analyzes the attack surface and limits it to what actually exists (no server, no stored user data — three concrete risks: leaked credentials, malicious PR/issue content, release supply chain). The code applies fail-safe defaults (draft PRs block merge actions until marked ready), allowlist input validation (`valid_menu_choice` accepts only real menu items; `sanitize` strips terminal-control sequences from untrusted text before display), and least privilege (read-mostly gh calls; CI runners run with hardened egress auditing and minimal token scopes). | `blob/main/.github/SECURITY.md` |
| 45 | `know_common_errors` (MUST) | Met | SECURITY.md and the codebase counter the common error classes for a bash GitHub CLI extension: OS/argument injection via unquoted expansions (shellcheck, strict mode, quoting discipline), terminal-control injection from untrusted PR metadata (`sanitize()` plus fuzz targets that feed it escape soup), accidental credential leakage (gitleaks over the full history, hardened checkouts), and supply-chain substitution (digest-pinned release actions, Renovate-reviewed bumps, signed releases). | `blob/main/.github/SECURITY.md` |
| 46 | `crypto_published` (MUST, N/A) | N/A | gh-amp is a bash script that implements no cryptographic protocols or algorithms; all transport security is TLS inside the gh CLI, git, and curl, which this project calls but does not implement. | (none) |
| 47 | `crypto_call` (SHOULD, N/A) | N/A | The software performs no cryptographic calls of its own; there is nothing to delegate or re-implement. | (none) |
| 48 | `crypto_floss` (MUST, N/A) | N/A | No functionality in the delivered script implements cryptography; the tools it shells out to (gh, git, curl, jq) are FLOSS. | (none) |
| 49 | `crypto_keylength` (MUST, N/A) | N/A | The software configures no cryptographic keys or key lengths; TLS parameters belong to gh/git/curl and GitHub. | (none) |
| 50 | `crypto_working` (MUST, N/A) | N/A | No broken cryptographic algorithms or modes are used, because no cryptography is used by the delivered script. | (none) |
| 51 | `crypto_weaknesses` (SHOULD, N/A) | N/A | No crypto in the delivered script, so nothing rests on weak algorithms or modes. | (none) |
| 52 | `crypto_pfs` (SHOULD, N/A) | N/A | No key agreement happens in the delivered script; TLS session security, including forward secrecy, belongs to gh/git/curl and GitHub. | (none) |
| 53 | `crypto_password_storage` (MUST, N/A) | N/A | gh-amp stores no passwords; authentication is delegated entirely to the gh CLI's own credential store. | (none) |
| 54 | `crypto_random` (MUST, N/A) | N/A | The software generates no keys or nonces and uses no randomness. | (none) |
| 55 | `delivery_mitm` (MUST) | Met | The software is delivered via GitHub over HTTPS, which counters MITM attacks; release bundles additionally carry cosign keyless signatures so substitution is detectable. | <https://github.com/fini-net/gh-amp/releases> |
| 56 | `delivery_unsigned` (MUST NOT) | Met | Hashes and signatures are only distributed over HTTPS on the releases page: each release ships SHA-256 checksums, a cosign sigstore bundle, SLSA provenance, and GitHub-native attestations; `just verify-release` walks all the layers and SECURITY.md documents the manual commands. | `blob/main/.github/SECURITY.md` |
| 57 | `vulnerabilities_fixed_60_days` (MUST) | Met | There are no publicly known unpatched vulnerabilities of any severity; no CVE has ever been assigned to this project, so nothing is past the 60-day mark. SECURITY.md commits to acknowledging reports within 72 hours. | `blob/main/.github/SECURITY.md` |
| 58 | `vulnerabilities_critical_fixed` (SHOULD) | Met | No known critical vulnerabilities exist; SECURITY.md documents the remediation process (verified issues are fixed on the latest main). | `blob/main/.github/SECURITY.md` |
| 59 | `no_leaked_credentials` (MUST NOT) | Met | gitleaks scans the full git history on every push and PR (fetch-depth 0, `persist-credentials: false`), plus a gitleaks pre-commit hook locally; no valid private credentials are committed. | `blob/main/.github/workflows/gitleaks.yml` |

## Analysis (8 criteria)

| # | Criterion (level) | Answer | Paste-ready justification | Evidence URL |
| --- | --- | --- | --- | --- |
| 60 | `static_analysis` (MUST) | Met | shellcheck statically analyzes the main script and both test/fuzz harnesses on every push and pull request (`just shellcheck-amp` and `just test`), with actionlint, zizmor, and checkov covering the workflow files and markdownlint the docs — all hard CI gates. (CodeQL has no bash support, so shellcheck is the deep analyzer here.) | `blob/main/.github/workflows/tests.yml` |
| 61 | `static_analysis_common_vulnerabilities` (SUGGESTED, N/A) | Met | ShellCheck's rules target the common shell vulnerability classes directly — unquoted expansions that enable word-splitting and argument injection, unsafe pipelines, unreliable globbing — and zizmor/checkov scan the CI workflow configuration for its own vulnerability classes. These are the vulnerability-oriented analyzers available for this stack. | `blob/main/.github/workflows/zizmor.yml` |
| 62 | `static_analysis_fixed` (MUST, N/A) | Met | The product code is clean: shellcheck findings block CI and the script is warning-clean. The SARIF uploaders (zizmor, OSSF Scorecard) keep a handful of workflow-configuration alerts open — SHA pinning outside the release workflow, persist-credentials, branch protection — which are supply-chain posture items, not exploitable vulnerabilities in the shipped bash script; the release-critical workflow pins every action to a full commit SHA. | `blob/main/.github/workflows/tests.yml` |
| 63 | `static_analysis_often` (SUGGESTED, N/A) | Met | Static analysis runs on every push to main and every pull request, plus a shellcheck pre-commit hook locally. | `blob/main/.github/workflows/tests.yml` |
| 64 | `dynamic_analysis` (SUGGESTED) | Met | A fixed-seed, time-boxed fuzz driver (`.just/lib/gh-amp-fuzz.sh`) generates adversarial input — escape soup, oversized numerics, malformed repo targets, hostile check-bucket JSON — against the same invariants the unit tests assert; the seed corpus runs in CI via `just test`, and randomized bursts run via `just fuzz [duration]`. | `blob/main/.just/lib/gh-amp-fuzz.sh` |
| 65 | `dynamic_analysis_unsafe` (SUGGESTED, N/A) | N/A | Pure bash — interpreted and memory-safe; the project contains no memory-unsafe languages. | `blob/main/gh-amp` |
| 66 | `dynamic_analysis_enable_assertions` (SUGGESTED) | Met | The test and fuzz harnesses are assertion-dense: `assert_eq`, `assert_match`, and `assert_no_control_bytes` check every case, and everything runs under `set -euo pipefail` so the first failed assertion aborts the run. | `blob/main/.just/lib/gh-amp-test.sh` |
| 67 | `dynamic_analysis_fixed` (MUST, N/A) | Met | Fuzzing to date has found no exploitable vulnerabilities; any crasher would be fixed before the next tagged release, and the seed corpus runs in CI as regression tests. | `blob/main/.github/workflows/tests.yml` |

## Verify before you answer

These criteria make claims about recent activity that only you can confirm.
Spend five minutes on each before clicking the radio button — the badge is
self-certified, so honesty is the whole product:

- **13 `maintained`** — six releases through v0.6 (latest 2026-11-23) and
  commits within days of writing; comfortably Met.
- **25 `report_responses` / 26 `enhancement_responses`** — eight issues
  filed to date, all closed, most by the PR that fixed them. Recount
  with `gh issue list --state all` and scan the list; if something open
  and unanswered has appeared since, answer or fix it first.
- **30 `vulnerability_report_response`** — N/A only holds while no one has
  reported a vulnerability in the last 6 months. If someone did, the
  initial response must have been within 14 days.
- **57 `vulnerabilities_fixed_60_days`** — confirm the NVD still has
  nothing for gh-amp before pasting that justification.
- **62 `static_analysis_fixed`** — do *not* claim the
  [code scanning tab](https://github.com/fini-net/gh-amp/security/code-scanning)
  is empty; it holds open zizmor/Scorecard workflow-posture alerts (see
  the next section). Re-read the list and confirm nothing new has been
  promoted to a medium-or-higher exploitable product vulnerability
  before answering.
- **34 `test`** — the justification hard-codes the suite size ("13 test
  functions" at writing time). Recount with
  `grep -c '^test_' .just/lib/gh-amp-test.sh` before re-pasting, or drop
  the number from the justification.
- **36 `test_most`** — answered Unmet above, which is fine: SUGGESTED
  criteria only need an answer, and the justification tells the truth
  about where the coverage actually is. Glance at the Codecov badge for
  the current number. Only flip it to Met if "most of the functionality"
  genuinely becomes true.

## Fix these before you submit

Nothing here blocked the badge — every MUST was Met or legitimately
N/A — and two of the three tidy-ups below ship with this doc's own PR;
the third stays on the list:

- **CONTRIBUTING.md never mentioned the test suite.** *(Addressed in
  the same PR as this doc.)* Criteria 34, 38, and 40 passed via CI, the
  justfile, and the PR template regardless, but the new Testing section
  in `blob/main/.github/CONTRIBUTING.md` makes the test story visible
  to humans too.

- **Open workflow-posture alerts.** *(Still open.)* The
  [code scanning tab](https://github.com/fini-net/gh-amp/security/code-scanning)
  carries open zizmor/Scorecard findings: a few `artipacked`
  (persist-credentials) cases, SHA-pinning gaps outside the release
  workflow, unpinned tools, and a `dangerous-triggers` hit. None is an
  exploitable vulnerability in the shipped script, but tidy or annotate
  them before leaning on the supply-chain story — and note that
  SECURITY.md's "pinned to full commit SHAs" claim is scoped to the
  release workflow, so don't over-extend it on the form. Amusingly, one
  open Scorecard alert is `CIIBestPracticesID` — Scorecard checking for
  this very badge; it closes itself once the badge exists.
- **Stale CLAUDE.md line about checkov.** *(Addressed in the same PR as
  this doc.)* CLAUDE.md used to describe checkov as
  "continues on error" — the workflow actually hard-fails (no
  `continue-on-error`, no `soft_fail`; the comment in checkov.yml says
  passing security checks are required). That's good news for the form
  (it's a real gate, cite it as one); the line is fixed so nobody
  mis-cites it later.

## After you submit

- All six section counters should read full and the project page should
  flip to "in_progress" or "passing" depending on how you answered the
  SHOULD and SUGGESTED items (the one SUGGESTED Unmet — `test_most` —
  does not block passing).
- Embed the badge using the snippet the project page gives you. The
  README already shows the OpenSSF Scorecard badge; the Best Practices
  badge is a different program (self-certified criteria checklist vs.
  automated scanner) and makes a nice neighbor.
- The badge is a snapshot, not a one-time event. Revisit the form when
  circumstances change — most importantly, if a CVE is ever assigned
  (criterion 22 flips from N/A), if a vulnerability report arrives
  (criterion 30 flips from N/A), if maintenance goes quiet (criterion
  13), or if the coverage story changes (criterion 36).
- Silver stays parked until there's more than one pair of hands on the
  project. The multi-maintainer criteria can't be self-certified
  honestly by a solo developer, and that's fine.
