# Test Cases — Credential-free native macOS PR regression job (`macos-regression`)

Tracks: issue #37 (release follow-up work); related regression #28.

## Contract

`.github/workflows/ci.yml` carries an always-on `macos-regression` job:

- Runs on `macos-latest` for `pull_request` (to `main`) and `push` to `main`
  with **no `if:` gate** and **no `pull_request_target`**.
- Requests only `permissions: contents: read` and references no credential
  token (`secrets.*`, `AWS_*`, `BEDROCK`, `ANTHROPIC_API_KEY`, …).
- Preflights the actual macOS dependencies (`git`, `jq`, `sed`, `awk`, `grep`,
  `mktemp`, `date`) and prints both native `/bin/bash` and the selected
  pipeline Bash version.
- Pipeline scripts require Bash 4.3+ (associative arrays/namerefs/etc.), while
  stock macOS `/bin/bash` is 3.2; preflight selects an existing Bash 4.3+ or
  installs Homebrew `bash` and exposes it as `bash` through `$GITHUB_ENV`.
- Runs the hooks portability test under native `/bin/bash` 3.2.

## Test Cases

| ID | Check | Fixture / command | Expected |
|----|-------|-------------------|----------|
| TC-MAC-CI-001 | Structural job contract | `tests/unit/test-macos-ci-regression.sh` | `macos-regression` exists on `macos-latest`, checks out PR head |
| TC-MAC-CI-002 | Triggers / no label gate | same | `pull_request` + `push` `branches: [main]`; no `if:`; no `pull_request_target` |
| TC-MAC-CI-003 | Credential-free least privilege | same | job has `contents: read` and no credential tokens |
| TC-MAC-CI-004 | Deps + native/modern Bash preflight | same | prints `/bin/bash --version`; checks deps; selects/installs Bash 4.3+; runs native Bash 3.2 hook test |
| TC-MAC-CI-005 | Required actual verifications wired | same | job invokes config-loading, empty-pending-review, real-tick, and simulated-dispatch tests |
| TC-MAC-CI-006 | New tick test pins observable result | same | `tests/unit/test-dispatcher-tick-empty-and-dispatch.sh` exists and contains assertions for the real tick and observable dispatch output |
| TC-MAC-CI-TICK-001 | Empty queues (incl. empty `pending-review`, #28) | `tests/unit/test-dispatcher-tick-empty-and-dispatch.sh` | real `dispatcher-tick.sh` with stub `lib-dispatch.sh` reaches Step 4/5, rc 0, no dispatch/label actions |
| TC-MAC-CI-TICK-002 | One simulated dispatch, observable result | same | one new issue → stub `dispatch-local.sh` invoked once with `dev-new 42`; its result file, label swap, token, and marker confirmation are observed; Steps 3–5 still run; rc 0 |
| TC-MAC-CI-010 | Real project config loading | `tests/unit/test-entry-point-startup-e2e.sh` + `tests/unit/test-bash-source-empty.sh` | project-side symlink startup loads `MergeMill.conf` from the symlinked scripts dir and reaches the post-startup usage gate |
| TC-MAC-CI-011 | #28 empty pending-review regression | `tests/unit/test-dispatcher-step3-empty-seq.sh` | empty list iterates 0 times under BSD `seq` shim and never invokes `seq` |
| TC-MAC-CI-012 | Simulated local dispatch with observable argv | `tests/unit/test-dispatch-local-empty-session.sh` | real `dispatch-local.sh` invokes stub wrapper; recorded argv observable |
| TC-MAC-CI-020 | Native Bash 3.2 hooks portability | `tests/unit/test-state-manager-macos-portability.sh` under `/bin/bash` | BSD `date` + no-`mapfile` paths pass |

## Remaining limits (recorded, not fixed here)

- Full dev/review wrappers cannot run under stock macOS `/bin/bash` 3.2
  (`lib-provider-prompts.sh` uses `declare -gA`/`local -n`/`${var^^}`); the job
  installs/selects Homebrew Bash 5 for pipeline tests. A clean Mac still needs
  that dependency documented outside this job.
- These are stubbed hermetic checks only: no real GitHub API, agent CLI
  credentials, `gh`, `setsid`, token-refresh daemon, or launchd installation is exercised
  by the macOS job. The live self-hosted smoke remains separate and label-gated.
