#!/usr/bin/env bash
# Exercise the operator entry point, including status.sh, the real lease probe,
# PR linkage and the transition event writer, with local GitHub and SSM fixtures.
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/runtime"
export TRACE="$tmp/calls" FIXTURES="$tmp/fixtures"
mkdir "$FIXTURES"

cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
set -eu
case "$1 $2" in
  'issue view')
    echo issue >> "$TRACE"
    if [[ -f "$FIXTURES/issue-error" ]]; then exit 1; fi
    if [[ -f "$FIXTURES/restarted" && $(grep -c '^issue$' "$TRACE") -gt 1 ]]; then
      cat "$FIXTURES/restarted" > "$XDG_RUNTIME_DIR/MergeMill-preview/issue-42.pid"
    fi
    if [[ -f "$FIXTURES/recheck" && $(grep -c '^issue$' "$TRACE") -gt 1 ]]; then
      cat "$FIXTURES/recheck"
    else
      cat "$FIXTURES/issue"
    fi ;;
  'api graphql')
    [[ "$*" != *mutation* ]] || { echo mutation >> "$TRACE"; exit 1; }
    echo pr >> "$TRACE"
    [[ ! -f "$FIXTURES/pr-error" ]] || exit 1
    if [[ -f "$FIXTURES/recheck-pr" && $(grep -c '^pr$' "$TRACE") -gt 1 ]]; then
      cat "$FIXTURES/recheck-pr"
    else
      cat "$FIXTURES/pr"
    fi ;;
  'api --paginate')
    [[ "${*: -1}" == "repos/$EXPECTED_REPO/issues/42/comments" ]] || exit 1
    [[ ! -f "$FIXTURES/comments-error" ]] || exit 1
    cat "$FIXTURES/comments" ;;
  'issue edit')
    echo "$*" >> "$TRACE"
    [[ ! -f "$FIXTURES/edit-error" ]] || exit 1
    jq '.labels |= (map(select(.name != "in-progress")) + [{name:"pending-review"}])' \
      "$FIXTURES/issue" > "$FIXTURES/edited" && mv "$FIXTURES/edited" "$FIXTURES/issue" ;;
  *) echo "unexpected $*" >> "$TRACE"; exit 1 ;;
esac
STUB
chmod +x "$tmp/bin/gh"

cat > "$tmp/MergeMill.conf" <<'CONF'
PROJECT_ID=preview
REPO=demo/repo
REPO_OWNER=demo
CONF
lease="$tmp/runtime/MergeMill-preview"
events="$tmp/state/state-events/issue-42.jsonl"
conf="$tmp/MergeMill.conf"
repo=demo/repo
echo '[[]]' > "$FIXTURES/comments"

run_cli() {
  env -i PATH="$tmp/bin:$PATH" HOME="$tmp" MERGEMILL_CONF="$conf" \
    XDG_RUNTIME_DIR="$tmp/runtime" MERGEMILL_STATE_DIR="$tmp/state" \
    TRACE="$TRACE" FIXTURES="$FIXTURES" EXPECTED_REPO="$repo" "$@"
}

expect() {
  local expected_rc="$1" needle="$2"
  shift 2
  local rc=0
  : > "$TRACE"
  output="$(run_cli "$root/scripts/recover.sh" "$@" 2>&1)" || rc=$?
  if [[ "$rc" != "$expected_rc" || "$output" != *"$needle"* ]]; then
    printf 'FAIL %s: expected rc=%s and "%s", got rc=%s\n%s\n' "$*" "$expected_rc" "$needle" "$rc" "$output" >&2
    exit 1
  fi
  if grep -Eq '^(unexpected|mutation)' "$TRACE"; then cat "$TRACE" >&2; exit 1; fi
  printf 'PASS %s (%s)\n' "$*" "$needle"
}
no_writes() {
  if grep -q '^issue edit' "$TRACE" || [[ -e "$events" ]]; then
    echo 'unexpected transition' >&2
    exit 1
  fi
}
issue_json() {
  jq -cn --arg state "$1" --arg label "$2" '{state:$state,title:"task",labels:[{name:$label}]}'
}
pr_response() {
  jq -cn --argjson nodes "$1" \
    '{data:{repository:{pullRequests:{nodes:$nodes,pageInfo:{hasNextPage:false,endCursor:null}}}}}'
}
issue_json OPEN in-progress > "$FIXTURES/issue"
linked='[{"number":81,"state":"OPEN","closingIssuesReferences":{"nodes":[{"number":42}]}}]'
pr_response "$linked" > "$FIXTURES/pr"

refused() {
  local preview_rc="$1" reason="$2"
  shift 2
  expect "$preview_rc" "$reason" "$@"
  no_writes
  expect 1 "$reason" --apply "$@"
  no_writes
}

expect 0 'in-progress -> pending-review (PR #81)' 42 --project preview
[[ "$output" == *'project: preview'* && "$output" == *'dry-run: no state was changed'* ]]
no_writes
[[ ! -e "$lease" && ! -e "$tmp/state" ]]

mkdir -m 750 "$lease"
echo "$$" > "$lease/issue-42.pid"
touch -t 200101010000 "$lease/issue-42.pid"
refused 1 'does not match' 42 --project typo
[[ ! -e "$tmp/runtime/MergeMill-typo" ]]

# Another configured project selects both repository and PID namespace.
conf="$tmp/other.conf"
repo=demo/other
printf '%s\n' PROJECT_ID=other REPO=demo/other REPO_OWNER=demo > "$conf"
expect 0 'in-progress -> pending-review (PR #81)' --project other 42
[[ "$output" == *'project: other   repo: demo/other'* ]]
no_writes
conf="$tmp/MergeMill.conf"
repo=demo/repo
expect 0 'dev lease is still alive' --project preview 42
no_writes
mode="$(stat -c '%a' "$lease" 2>/dev/null)" || mode="$(stat -f '%Lp' "$lease")"
[[ "$mode" == 750 ]]
expect 1 'dev lease is still alive' --apply 42 --project preview
no_writes

# An exited PID is insufficient while either heartbeat tier is fresh.
echo 2147483647 > "$lease/issue-42.pid"
expect 0 'dev lease is still alive' 42 --project preview
touch -t 200101010000 "$lease/issue-42.pid"
touch "$lease/issue-42.heartbeat"
expect 0 'dev lease is still alive' 42 --project preview
no_writes
touch -t 200101010000 "$lease/issue-42.heartbeat"
expect 0 'in-progress -> pending-review (PR #81)' 42 --project preview
no_writes

# Failed stat attempts can have stdout. Only a successful numeric mtime is
# evidence that a lease is stale. Simulate a BSD fallback on either platform.
cat > "$tmp/bin/stat" <<'STUB'
#!/usr/bin/env bash
case "$1:$2" in
  -c:*) echo 'partial stat output'; exit 1 ;;
  -f:%m) [[ ! -e "$FIXTURES/stat-error" ]] || { echo partial; exit 1; }
         echo 978307200 ;;
  -f:%Lp) echo 750 ;;
  *) exit 1 ;;
esac
STUB
chmod +x "$tmp/bin/stat"
expect 0 'in-progress -> pending-review (PR #81)' 42 --project preview
no_writes
touch "$FIXTURES/stat-error"
refused 1 'could not verify dev lease' 42 --project preview
[[ "$output" == *'alive=unknown'* && "$output" != *'declare dev crash'* ]]
run_cli "$root/scripts/status.sh" 42 --json | jq -e \
  '.stale.dev_pid_alive == null and .stale.review_pid_alive == false and .stale.stale_pid == false' >/dev/null
rm "$tmp/bin/stat" "$FIXTURES/stat-error"

# A just-launched wrapper may have neither PID nor heartbeat yet.
rm "$lease/issue-42.pid" "$lease/issue-42.heartbeat"
marker="$lease/dispatch-marker-42-dev-new"
mkdir "$marker"
refused 0 'recent dispatch marker' 42
[[ "$output" == *'Step 5: recent dispatch marker'* && "$output" != *'declare dev crash'* ]]
[[ -d "$marker" && ! -e "$lease/issue-42.pid" ]]
touch -t 200101010000 "$marker"
token_time="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
jq -cn --arg ts "$token_time" '[[{body:("<!-- dispatcher-token: abc at " + $ts + " mode=dev-new -->")}]]' > "$FIXTURES/comments"
refused 0 'dispatch grace period' 42
[[ "$output" == *'Step 5: within dispatch grace period'* && "$output" != *'declare dev crash'* ]]
touch "$FIXTURES/comments-error"
refused 1 'could not verify dispatch grace period' 42
rm "$FIXTURES/comments-error"
echo '[[{"body":"<!-- dispatcher-token: abc at 2001-01-01T00:00:00Z mode=dev-new -->"}]]' > "$FIXTURES/comments"
expect 0 'in-progress -> pending-review (PR #81)' 42
no_writes

cp "$conf" "$tmp/remote.conf"
conf="$tmp/remote.conf"
printf '%s\n' EXECUTION_BACKEND=remote-aws-ssm REMOTE_LIVENESS_CHECK_DISABLE=true >> "$conf"
refused 1 'could not verify dev lease' 42
run_cli "$root/scripts/status.sh" 42 --json | jq -e \
  '.stale.dev_pid_alive == null and .stale.review_pid_alive == null and (.next_action | contains("unknown"))' >/dev/null

# Execute the complete command generated for AWS on an isolated wrapper host.
# Replace only SSM transport and sudo/login. The driver, shell command, PID
# and heartbeat paths, diagnostics, and recovery decision all stay real.
cat >> "$conf" <<'CONF'
REMOTE_LIVENESS_CHECK_DISABLE=false
export SSM_INSTANCE_ID=i-test SSM_REMOTE_PROJECT_DIR=/tmp/fixture SSM_REMOTE_PROJECT_ID=remote
export SSM_REMOTE_USER=fixture SSM_REMOTE_SHELL=sh
CONF
remote="$FIXTURES/remote/MergeMill-remote"
mkdir -p "$remote" "$FIXTURES/probe-bin"
cat > "$tmp/bin/aws" <<'AWS'
#!/usr/bin/env bash
set -eu
case "$2" in
  send-command)
    while [[ "$1" != --parameters ]]; do shift; done
    jq -er '.commands[0]' <<<"$2" > "$FIXTURES/command"
    sudo() {
      [[ "$1 $2 $3 $4 $5" == '-u fixture sh -l -c' && $# == 6 ]] || return 1
      XDG_RUNTIME_DIR="$FIXTURES/remote" PATH="$FIXTURES/probe-bin:$PATH" /bin/sh -c "$6"
    }
    if out="$(. "$FIXTURES/command")"; then state=Success; else state=Failed; fi
    jq -cn --arg out "$out" --arg state "$state" '{Status:$state,StandardOutputContent:$out}' > "$FIXTURES/invocation"
    echo '{"Command":{"CommandId":"local-test"}}' ;;
  get-command-invocation) cat "$FIXTURES/invocation" ;;
  *) exit 1 ;;
esac
AWS
chmod +x "$tmp/bin/aws"
touch "$remote/issue-42.heartbeat"
refused 0 'dev lease is still alive' 42
touch -t 200101010000 "$remote/issue-42.heartbeat"
expect 0 'in-progress -> pending-review (PR #81)' 42
no_writes
cat > "$FIXTURES/probe-bin/stat" <<'STUB'
#!/bin/sh
echo 'partial stat output'
exit 1
STUB
chmod +x "$FIXTURES/probe-bin/stat"
refused 1 'could not verify dev lease' 42
run_cli "$root/scripts/status.sh" 42 --json | jq -e \
  '.stale.dev_pid_alive == null and .stale.review_pid_alive == false and (.next_action | contains("unknown"))' >/dev/null
rm "$FIXTURES/probe-bin/stat" "$remote/issue-42.heartbeat"
expect 0 'in-progress -> pending-review (PR #81)' 42
no_writes
echo 2147483647 > "$remote/issue-42.pid"
touch -t 200101010000 "$remote/issue-42.pid"
expect 0 'in-progress -> pending-review (PR #81)' 42
no_writes
printf '%s\n' '#!/bin/sh' 'exit 1' > "$FIXTURES/probe-bin/cat"
chmod +x "$FIXTURES/probe-bin/cat"
refused 1 'could not verify dev lease' 42
touch "$remote/issue-42.heartbeat"
refused 0 'dev lease is still alive' 42
conf="$tmp/MergeMill.conf"

# A body mention alone is not a linked PR.
pr_response '[{"number":13,"state":"OPEN","body":"mentions #42"}]' > "$FIXTURES/pr"
expect 0 'no linked PR' 42 --project preview
no_writes
expect 1 'no linked PR' 42 --project preview --apply
no_writes

issue_json CLOSED in-progress > "$FIXTURES/issue"
expect 0 'issue is terminal (CLOSED)' 42 --project preview
no_writes
pr_response "$linked" > "$FIXTURES/pr"
expect 1 'issue is terminal (CLOSED)' 42 --apply --project preview
no_writes
issue_json OPEN 'was in-progress once' > "$FIXTURES/issue"
expect 0 'issue is not in-progress' 42 --project preview
no_writes
expect 1 'issue is not in-progress' 42 --apply --project preview
no_writes
for label in approved stalled reviewing pending-dev; do
  jq -cn --arg label "$label" '{state:"OPEN",labels:[{name:"in-progress"},{name:$label}]}' > "$FIXTURES/issue"
  refused 0 "in-progress conflicts with $label" 42
done

# A valid status display must never authorize a later stale edit.
issue_json OPEN in-progress > "$FIXTURES/issue"
issue_json CLOSED in-progress > "$FIXTURES/recheck"
expect 1 'issue is terminal (CLOSED)' 42 --apply --project preview
[[ "$output" == *'state: OPEN'* ]]
no_writes
rm "$FIXTURES/recheck"
echo '{}' > "$FIXTURES/recheck"
expect 1 'could not read issue #42 state and labels' --apply 42 --project preview
no_writes
rm "$FIXTURES/recheck"
pr_response '[]' > "$FIXTURES/recheck-pr"
expect 1 'no linked PR' 42 --apply --project preview
[[ "$output" == *'open PR:       #81'* ]]
no_writes
rm "$FIXTURES/recheck-pr"
echo "$$" > "$FIXTURES/restarted"
expect 1 'dev lease is still alive' --apply 42 --project preview
no_writes
rm "$FIXTURES/restarted" "$lease/issue-42.pid"

# An unsafe PID directory must not be repaired or mistaken for a dead lease.
mv "$lease" "$tmp/real-lease"
ln -s "$tmp/real-lease" "$lease"
expect 1 'could not verify dev lease' 42 --project preview
no_writes
expect 1 'could not verify dev lease' 42 --apply --project preview
no_writes
issue_json OPEN reviewing > "$FIXTURES/issue"
run_cli "$root/scripts/status.sh" 42 --json | jq -e \
  '.stale.dev_pid_alive == null and .stale.review_pid_alive == null and (.next_action | contains("unknown"))' >/dev/null
issue_json OPEN in-progress > "$FIXTURES/issue"
rm "$lease"
mv "$tmp/real-lease" "$lease"

touch "$FIXTURES/pr-error"
expect 1 'could not read linked PR' 42 --project preview
no_writes
expect 1 'could not read linked PR' 42 --project preview --apply
no_writes
rm "$FIXTURES/pr-error"
touch "$FIXTURES/issue-error"
expect 5 'issue #42 not found or unreadable' 42 --project preview
no_writes
rm "$FIXTURES/issue-error"

expect 2 'issue must be numeric' nope
expect 2 'unknown option' --unknown
expect 2 'unexpected argument' 42 43
expect 0 'Usage:' --help
touch "$FIXTURES/edit-error"
expect 1 'transition was not applied' --project preview --apply 42
[[ ! -e "$events" ]]
rm "$FIXTURES/edit-error"
expect 0 'in-progress -> pending-review (PR #81)' --project preview 42
no_writes
expect 0 'recovery applied: issue #42 moved in-progress -> pending-review (PR #81)' --project preview 42 --apply
[[ "$(grep '^issue edit' "$TRACE")" == 'issue edit 42 --repo demo/repo --remove-label in-progress --add-label pending-review' ]]
jq -se 'length == 1 and (.[0] | .issue == 42 and .remove == "in-progress" and .add == "pending-review")' "$events" >/dev/null
run_cli "$root/scripts/status.sh" 42 --json | jq -e '.labels == ["pending-review"]' >/dev/null
expect 1 'issue is not in-progress' --project preview 42 --apply
! grep -q '^issue edit' "$TRACE" || exit 1
jq -se 'length == 1' "$events" >/dev/null
