#!/bin/bash
# test-dispatcher-tick-empty-and-dispatch.sh — native macOS CI regression for
# the dispatcher tick entry point.
#
# Drives the REAL dispatcher-tick.sh against a stubbed lib-dispatch.sh (no
# network, no credentials, no agent CLIs) through two scenarios:
#
#   1. Empty queues, including an empty pending-review list (#28): the tick
#      must reach Step 4 (pending-dev resume), Step 5 (stale recovery), and
#      exit 0 without dispatching or mutating labels.
#   2. One queued new issue: the tick must invoke the project's
#      dispatch-local.sh exactly once with `dev-new <issue>` and observe the
#      stub wrapper's result file, while still completing Steps 3-5.
#
# Run: bash tests/unit/test-dispatcher-tick-empty-and-dispatch.sh

set -uo pipefail

PASS=0
FAIL=0
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
DISPATCHER_SCRIPTS="$PROJECT_ROOT/skills/MergeMill-dispatcher/scripts"

RED='\033[0;31m'
GREEN='\033[0;32m'
NC='\033[0m'

pass() { echo -e "  ${GREEN}PASS${NC}: $1"; PASS=$((PASS + 1)); }
fail() { echo -e "  ${RED}FAIL${NC}: $1"; [[ -n "${2:-}" ]] && echo "      $2"; FAIL=$((FAIL + 1)); }

assert_eq() {
  local desc="$1" expected="$2" actual="$3"
  if [[ "$expected" == "$actual" ]]; then pass "$desc"; else fail "$desc" "expected='$expected' actual='$actual'"; fi
}

assert_contains() {
  local desc="$1" needle="$2" haystack="$3"
  if [[ "$haystack" == *"$needle"* ]]; then pass "$desc"; else fail "$desc" "missing='$needle'"; fi
}

assert_not_contains() {
  local desc="$1" needle="$2" haystack="$3"
  if [[ "$haystack" != *"$needle"* ]]; then pass "$desc"; else fail "$desc" "unexpected='$needle'"; fi
}

TMPROOT=$(mktemp -d)
trap 'rm -rf "$TMPROOT"' EXIT

SANDBOX="$TMPROOT/scripts"
mkdir -p "$SANDBOX"

# Stage the real dispatcher entry point + its directly sourced helper libs.
for f in dispatcher-tick.sh lib-config.sh lib-review-bots.sh lib-error.sh lib-auth.sh lib-code-host.sh; do
  cp "$DISPATCHER_SCRIPTS/$f" "$SANDBOX/$f"
done
# Stub lib-metrics.sh too: the real tick sources it guarded by `|| true`, but
# stock macOS Bash 3.2 aborts on a missing sourced file under `set -e` even
# with the `|| true`; keeping the file present lets the same test run under
# both native Bash 3.2 and the selected Homebrew Bash.
printf '# test stub: tick sources lib-metrics.sh, metrics_emit stays undefined\n' > "$SANDBOX/lib-metrics.sh"

# Stub lib-dispatch.sh: expose the helpers dispatcher-tick.sh expects and let
# each case feed issue lists through env JSON. No external command is called
# except the project-local dispatch-local.sh stub below.
cat > "$SANDBOX/lib-dispatch.sh" <<'STUB'
#!/bin/bash
: "${REPO:?REPO must be set in MergeMill.conf}"
: "${REPO_OWNER:?REPO_OWNER must be set in MergeMill.conf}"
: "${PROJECT_ID:?PROJECT_ID must be set in MergeMill.conf}"
MAX_RETRIES="${MAX_RETRIES:-3}"
MAX_CONCURRENT="${MAX_CONCURRENT:-5}"

count_active() { echo "${TICK_ACTIVE_COUNT:-0}"; }
list_new_issues() { printf '%s\n' "${TICK_NEW_JSON:-[]}"; }
list_pending_review() { printf '%s\n' "${TICK_PENDING_REVIEW_JSON:-[]}"; }
list_pending_dev() { printf '%s\n' "${TICK_PENDING_DEV_JSON:-[]}"; }
list_stale_candidates() { printf '%s\n' "${TICK_STALE_JSON:-[]}"; }
check_deps_resolved() { return 0; }
count_retries() { echo 0; }
mark_stalled() { :; }
extract_dev_session_id() { echo ""; }
is_session_completed() { return 1; }
handle_pending_dev_pr_exists() { return 1; }
fetch_pr_for_issue() { echo ""; }
ci_is_green() { return 1; }
pr_idle_seconds() { echo ""; }
last_reviewed_head() { echo ""; }
pid_alive() { return 1; }
get_pid() { echo ""; }
label_swap() {
  echo "LABEL_SWAP $1 $2 -> $3" >> "${TICK_ACTION_LOG:-/dev/null}"
}
was_just_dispatched() {
  local n="$1" jd
  for jd in ${JUST_DISPATCHED:-}; do
    [[ "$jd" == "$n" ]] && return 0
  done
  return 1
}
acquire_dispatch_marker() {
  echo "ACQUIRE $1 $2" >> "${TICK_ACTION_LOG:-/dev/null}"
  return 0
}
dispatch_marker_confirm_launched() {
  echo "CONFIRM $1 $2" >> "${TICK_ACTION_LOG:-/dev/null}"
  return 0
}
_dispatch_marker_release_pending() { return 0; }
post_dispatch_token() {
  echo "TOKEN $1 $2" >> "${TICK_ACTION_LOG:-/dev/null}"
  return 0
}
is_dispatch_deferred_rc() { return 1; }
handle_dispatch_deferred() { return 0; }
is_within_grace_period() { return 1; }
latest_dispatch_token_age_seconds() { echo ""; }
run_hygiene_pass() { return 0; }
list_hygiene_residue() { echo '[]'; }
hygiene_strip_residual_labels() { :; }
hygiene_post_audit_comment() { :; }
_has_terminal_label() { return 1; }
issue_filter_validate() { return 0; }
STUB

# Project-side dispatch-local stub: records argv and writes an observable
# result file only when the real tick successfully dispatches.
FAKE_PROJECT_DIR="$TMPROOT/proj"
mkdir -p "$FAKE_PROJECT_DIR/scripts"
cat > "$FAKE_PROJECT_DIR/scripts/dispatch-local.sh" <<'EOF'
#!/bin/bash
echo "ARGV $*" >> "${DISPATCH_LOG:?}"
printf 'dispatched:%s\n' "$*" > "${DISPATCH_OBSERVABLE:?}"
exit 0
EOF
chmod +x "$FAKE_PROJECT_DIR/scripts/dispatch-local.sh"

cat > "$TMPROOT/MergeMill.conf" <<EOF
REPO=myorg/myrepo
REPO_OWNER=myorg
REPO_NAME=myrepo
PROJECT_ID=test-proj
PROJECT_DIR=$FAKE_PROJECT_DIR
MAX_CONCURRENT=5
MAX_RETRIES=3
REVIEW_BOTS=""
EOF

# run_tick <label> [ENV=VAL ...] — runs the real tick in a clean case log set.
run_tick() {
  local label="$1"; shift
  local out="$TMPROOT/out-$label"
  local err="$TMPROOT/err-$label"
  local action="$TMPROOT/action-$label"
  local dispatch="$TMPROOT/dispatch-$label"
  local observable="$TMPROOT/observable-$label"
  : > "$action"; : > "$dispatch"; rm -f "$observable"
  env \
    MERGEMILL_CONF="$TMPROOT/MergeMill.conf" \
    TICK_ACTION_LOG="$action" \
    DISPATCH_LOG="$dispatch" \
    DISPATCH_OBSERVABLE="$observable" \
    XDG_STATE_HOME="$TMPROOT/state-$label" \
    "$@" \
    bash "$SANDBOX/dispatcher-tick.sh" >"$out" 2>"$err"
  TICK_RC=$?
  TICK_OUT="$(cat "$out")"
  TICK_ERR="$(cat "$err")"
  TICK_ACTION_LOG="$(cat "$action")"
  TICK_DISPATCH_LOG="$(cat "$dispatch")"
  TICK_OBSERVABLE="$(cat "$observable" 2>/dev/null || true)"
}

echo "=== TC-MAC-CI-TICK-001: empty queues reach Step 4 + Step 5 and exit 0 ==="
run_tick empty TICK_NEW_JSON='[]' TICK_PENDING_REVIEW_JSON='[]' TICK_PENDING_DEV_JSON='[]' TICK_STALE_JSON='[]'
assert_eq "empty tick exits 0" "0" "$TICK_RC"
assert_contains "Step 2 sees no new issues" "found 0 new issue(s)" "$TICK_OUT"
assert_contains "Step 3 sees an empty pending-review queue" "found 0 pending-review issue(s)" "$TICK_OUT"
assert_contains "Step 4 still runs after empty pending-review" "Step 4: scanning for issues pending dev resume..." "$TICK_OUT"
assert_contains "Step 4 sees no pending-dev issues" "found 0 pending-dev issue(s)" "$TICK_OUT"
assert_contains "Step 5 still runs after empty pending-review" "Step 5: stale detection..." "$TICK_OUT"
assert_contains "tick completes cleanly" "Tick complete. Dispatched:" "$TICK_OUT"
assert_eq "empty tick performs no label/token actions" "" "$TICK_ACTION_LOG"
assert_eq "empty tick spawns no dispatch-local" "" "$TICK_DISPATCH_LOG"
assert_not_contains "no FATAL error on stderr" "FATAL" "$TICK_ERR"

echo ""
echo "=== TC-MAC-CI-TICK-002: one new issue dispatches once with observable result ==="
run_tick one TICK_NEW_JSON='[{"number":42,"labels":[{"name":"MergeMill"}],"title":"simulated"}]' TICK_PENDING_REVIEW_JSON='[]' TICK_PENDING_DEV_JSON='[]' TICK_STALE_JSON='[]'
assert_eq "one-issue tick exits 0" "0" "$TICK_RC"
assert_contains "tick logs the dev-new dispatch" "dispatching dev-new for issue #42" "$TICK_OUT"
assert_eq "dispatch-local called exactly once with dev-new 42" "ARGV dev-new 42" "$TICK_DISPATCH_LOG"
assert_eq "dispatch-local's observable result file written" "dispatched:dev-new 42" "$TICK_OBSERVABLE"
assert_contains "label swap observed for issue 42" "LABEL_SWAP 42  -> in-progress" "$TICK_ACTION_LOG"
assert_contains "dispatch token observed for issue 42" "TOKEN 42 dev-new" "$TICK_ACTION_LOG"
assert_contains "dispatch marker confirmed" "CONFIRM 42 dev-new" "$TICK_ACTION_LOG"
assert_contains "Step 3 still records empty pending-review" "found 0 pending-review issue(s)" "$TICK_OUT"
assert_contains "Step 4 still runs after the dispatch" "Step 4: scanning for issues pending dev resume..." "$TICK_OUT"
assert_contains "Step 5 still runs after the dispatch" "Step 5: stale detection..." "$TICK_OUT"
assert_contains "tick completes with issue 42 dispatched" "Tick complete. Dispatched: 42" "$TICK_OUT"
assert_not_contains "no FATAL error on stderr" "FATAL" "$TICK_ERR"

echo ""
echo "=== Summary ==="
echo "  PASS: $PASS"
echo "  FAIL: $FAIL"
[[ $FAIL -eq 0 ]] || exit 1
