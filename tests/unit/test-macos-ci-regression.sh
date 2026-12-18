#!/bin/bash
# test-macos-ci-regression.sh — structural contract for the native macOS PR
# regression job in .github/workflows/ci.yml.
#
# Pin:
#   - a dedicated `macos-regression` job runs on `macos-latest` with no label
#     gate / no `if:`, so every PR and main push runs it;
#   - it is credential-free and has only `contents: read`;
#   - it verifies macOS deps + native Bash and runs the real config-loading,
#     empty pending-review, and simulated-dispatch checks.
#
# Text extraction (no YAML tool dependency) keeps this runnable on bare
# ubuntu + stock macOS alike.
#
# Run: bash tests/unit/test-macos-ci-regression.sh

set -uo pipefail

PASS=0
FAIL=0
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
CI_YML="$PROJECT_ROOT/.github/workflows/ci.yml"

RED='\033[0;31m'
GREEN='\033[0;32m'
NC='\033[0m'

pass() { echo -e "  ${GREEN}PASS${NC}: $1"; PASS=$((PASS + 1)); }
fail() { echo -e "  ${RED}FAIL${NC}: $1"; FAIL=$((FAIL + 1)); }

assert_contains() {
  local desc="$1" needle="$2" haystack="$3"
  if [[ "$haystack" == *"$needle"* ]]; then pass "$desc"; else fail "$desc (missing '$needle')"; fi
}

assert_not_contains() {
  local desc="$1" needle="$2" haystack="$3"
  if [[ "$haystack" != *"$needle"* ]]; then pass "$desc"; else fail "$desc (unexpected '$needle')"; fi
}

assert_eq() {
  local desc="$1" expected="$2" actual="$3"
  if [[ "$expected" == "$actual" ]]; then pass "$desc"; else fail "$desc (expected='$expected' actual='$actual')"; fi
}

if [[ ! -f "$CI_YML" ]]; then
  fail "ci.yml exists"
  echo "  PASS: $PASS"
  echo "  FAIL: $FAIL"
  exit 1
fi

# Extract a top-level job block (`  <name>:` until the next `  <name>:`).
extract_job() {
  local key="$1"
  awk -v key="$key" '
    $0 ~ "^  " key ":[[:space:]]*$" { injob=1; print; next }
    injob && /^  [A-Za-z0-9_-]+:[[:space:]]*$/ { exit }
    injob { print }
  ' "$CI_YML"
}

extract_on() {
  awk '
    /^on:[[:space:]]*$/ { inon=1; print; next }
    inon && /^jobs:[[:space:]]*$/ { exit }
    inon { print }
  ' "$CI_YML"
}

JOB_BLOCK="$(extract_job "macos-regression")"
ON_BLOCK="$(extract_on)"

echo "=== TC-MAC-CI-001: dedicated macos-regression job on macos-latest ==="
if [[ -n "$JOB_BLOCK" ]]; then pass "macos-regression job exists in ci.yml"; else fail "macos-regression job missing"; fi
assert_contains "job targets macos-latest" "runs-on: macos-latest" "$JOB_BLOCK"
assert_contains "job checks out the PR head" "uses: actions/checkout@" "$JOB_BLOCK"

echo ""
echo "=== TC-MAC-CI-002: always runs on PR + main push (no label gate) ==="
assert_contains "pull_request trigger present" "pull_request:" "$ON_BLOCK"
assert_contains "push trigger present" "push:" "$ON_BLOCK"
assert_contains "push is restricted to main" "branches: [main]" "$ON_BLOCK"
if grep -Eq '^[[:space:]]+if:' <<<"$JOB_BLOCK"; then
  fail "job has an if: gate (must run on every PR and push to main)"
else
  pass "job has no if: label/event gate"
fi
assert_not_contains "no pull_request_target trigger" "pull_request_target" "$ON_BLOCK"
assert_not_contains "no pull_request_target in job" "pull_request_target" "$JOB_BLOCK"

echo ""
echo "=== TC-MAC-CI-003: credential-free least-privilege job ==="
assert_contains "job requests only contents: read" "contents: read" "$JOB_BLOCK"
secret_re='secrets\.|AWS_ACCESS|AWS_SECRET|BEDROCK|ANTHROPIC_API_KEY|GH_APP_PRIVATE_KEY|RUNNER_TOKEN'
if grep -Eq "$secret_re" <<<"$JOB_BLOCK"; then
  fail "macos-regression job references a credential token"
else
  pass "macos-regression job references no credential token"
fi

echo ""
echo "=== TC-MAC-CI-004: native Bash + dependency preflight ==="
assert_contains "preflight prints native /bin/bash version" "/bin/bash --version" "$JOB_BLOCK"
assert_contains "preflight checks required macOS tools" "for dep in git jq sed awk grep mktemp date" "$JOB_BLOCK"
assert_contains "preflight selects/installs Bash 4.3+" "brew install bash" "$JOB_BLOCK"
assert_contains "preflight exports selected bash shim into GITHUB_ENV" "GITHUB_ENV" "$JOB_BLOCK"
assert_contains "job explicitly distinguishes native Bash 3.2 runtime" "Native macOS Bash 3.2" "$JOB_BLOCK"
assert_contains "job explicitly selects Homebrew Bash 5 for full wrappers" "Selected Homebrew Bash 5" "$JOB_BLOCK"
assert_contains "native Bash 3.2 runs the full #28 tick + simulated dispatch" 'PATH="$NATIVE_SHIM:$PATH" /bin/bash tests/unit/test-dispatcher-tick-empty-and-dispatch.sh' "$JOB_BLOCK"
assert_contains "native Bash 3.2 hook portability test is run" "test-state-manager-macos-portability.sh" "$JOB_BLOCK"

echo ""
echo "=== TC-MAC-CI-005: actual config load, empty pending-review, simulated dispatch ==="
assert_contains "project config loading: conf resolution test" "test-bash-source-empty.sh" "$JOB_BLOCK"
assert_contains "project config loading: real wrapper startup test" "test-entry-point-startup-e2e.sh" "$JOB_BLOCK"
assert_contains "empty pending-review: #28 seq regression" "test-dispatcher-step3-empty-seq.sh" "$JOB_BLOCK"
assert_contains "real tick: empty queues + simulated dispatch" "test-dispatcher-tick-empty-and-dispatch.sh" "$JOB_BLOCK"
assert_contains "simulated dispatch with observable argv/result" "test-dispatch-local-empty-session.sh" "$JOB_BLOCK"

echo ""
echo "=== TC-MAC-CI-006: new native tick test pins observable dispatch result ==="
TICK_TEST="$PROJECT_ROOT/tests/unit/test-dispatcher-tick-empty-and-dispatch.sh"
if [[ -f "$TICK_TEST" ]]; then
  pass "test-dispatcher-tick-empty-and-dispatch.sh exists"
  assert_contains "tick test drives the real dispatcher entry point" "dispatcher-tick.sh" "$(cat "$TICK_TEST")"
  assert_contains "tick test asserts observable dispatch result" "DISPATCH_OBSERVABLE" "$(cat "$TICK_TEST")"
  assert_contains "tick test asserts Step 4 reaches after empty pending-review" "Step 4 still runs after empty pending-review" "$(cat "$TICK_TEST")"
else
  fail "test-dispatcher-tick-empty-and-dispatch.sh missing"
fi

echo ""
echo "=== Summary ==="
echo "  PASS: $PASS"
echo "  FAIL: $FAIL"
[[ $FAIL -eq 0 ]] || exit 1
