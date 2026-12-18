#!/usr/bin/env bash
# recover.sh — conservative operator recovery helper.
# It never mutates GitHub unless --apply is explicitly supplied.
set -euo pipefail
SELF="${BASH_SOURCE[0]:-$0}"
SCRIPT_DIR="$(cd "$(dirname "$SELF")" && pwd)"
issue=""; apply=0; project=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --apply) apply=1; shift ;;
    --project) project="${2:?--project requires a value}"; shift 2 ;;
    -h|--help) echo "Usage: $0 <issue> [--apply] [--project ID]"; exit 0 ;;
    -*) echo "unknown option: $1" >&2; exit 2 ;;
    *) [[ -z "$issue" ]] || { echo "unexpected argument: $1" >&2; exit 2; }; issue="$1"; shift ;;
  esac
done
[[ "$issue" =~ ^[0-9]+$ ]] || { echo "issue must be numeric" >&2; exit 2; }
status_args=("$issue")
[[ -n "$project" ]] && status_args+=(--project "$project")
"$SCRIPT_DIR/status.sh" "${status_args[@]}"

# The dashboard describes the next dispatcher tick. A manual handoff has
# different guards, and --apply must not trust the earlier dashboard reads.
if command -v realpath >/dev/null 2>&1; then
  LIB_DIR="$(cd "$(dirname "$(realpath "$SCRIPT_DIR/recover.sh")")" && pwd)"
else
  LIB_DIR="$SCRIPT_DIR"
fi
source "${LIB_DIR}/lib-config.sh"
load_MergeMill_conf "$SCRIPT_DIR" || true
[[ -n "$project" ]] && export PROJECT_ID="$project"
for _req in REPO REPO_OWNER PROJECT_ID; do
  [[ -n "${!_req:-}" ]] || { echo "refusing recovery: ${_req} is unset" >&2; exit 1; }
done
source "${LIB_DIR}/lib-dispatch.sh"
_PID_PROBE_DIR_MODE=--read-only

# Print the linked PR number on success, or a reason on refusal (1) / read
# failure (2). Resolve the PR first because the provider may paginate. Check
# issue state and lease after that lookup, as close to the edit as possible.
recovery_candidate() {
  local pr pr_read=true task state conflict lease_rc=0
  pr="$(fetch_pr_for_issue "$issue" "number,state" 2>/dev/null)" || pr_read=false
  if ! task="$(itp_read_task "$issue" state,labels 2>/dev/null)" ||
     ! state="$(jq -er 'select((.labels | type == "array" and all(.[]; type == "string"))
          and (.state == "OPEN" or .state == "CLOSED")) | .state' <<<"$task")"; then
    echo "could not read issue #$issue state and labels"; return 2
  fi
  if [[ "$state" != OPEN ]]; then
    echo "issue is terminal ($state)"; return 1
  fi
  if ! jq -e '.labels | index("in-progress") != null' >/dev/null <<<"$task"; then
    echo "issue is not in-progress"; return 1
  fi
  # The state machine forbids these labels alongside in-progress. Adding
  # pending-review to a terminal or concurrently owned issue requeues it.
  if ! conflict="$(jq -r 'first(.labels[] | select(IN("approved","stalled","pending-dev","reviewing"))) // empty' <<<"$task")"; then
    echo "could not read issue #$issue labels"; return 2
  fi
  if [[ -n "$conflict" ]]; then
    echo "in-progress conflicts with $conflict"; return 1
  fi
  pid_alive issue "$issue" >/dev/null 2>&1 || lease_rc=$?
  if [[ "$PID_ALIVE_LAST_VERDICT" == UNKNOWN ]] || (( lease_rc > 1 )); then
    echo "could not verify dev lease"; return 2
  elif (( lease_rc == 0 )); then
    echo "dev lease is still alive"; return 1
  elif [[ "$PID_ALIVE_LAST_VERDICT" == DEFERRED ]]; then
    echo "dev dispatch was deferred"; return 1
  fi
  if [[ "$pr_read" != true ]]; then
    echo "could not read linked PR"; return 2
  fi
  if [[ -z "$pr" ]]; then
    echo "no linked PR"; return 1
  fi
  jq -er 'select(.state == "OPEN") | .number | numbers | select(. > 0 and . == floor)' <<<"$pr" || {
    echo "could not read linked PR number and open state"; return 2
  }
}

if decision="$(recovery_candidate)"; then
  pr_number="$decision"
  if (( ! apply )); then
    echo "dry-run: dev lease is dead. Issue #$issue would move in-progress -> pending-review (PR #$pr_number)"
    echo "dry-run: no state was changed" >&2
    exit 0
  fi
else
  rc=$?
  echo "refusing recovery: $decision" >&2
  if (( ! apply )); then
    echo "dry-run: no state was changed" >&2
    (( rc == 1 )) && exit 0  # A completed preview can legitimately decline.
  fi
  exit 1
fi

if itp_transition_state "$issue" "in-progress" "pending-review" "manual recovery: dead dev lease with linked PR"; then
  echo "recovery applied: issue #${issue} moved in-progress -> pending-review (PR #${pr_number})"
else
  echo "recovery failed: transition was not applied" >&2
  exit 1
fi
