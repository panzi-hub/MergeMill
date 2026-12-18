<div align="center">

# MergeMill

**Issue → Dev Agent → Review Agent → 已合并的 PR**

*Issue → Dev Agent → Review Agent → Merged PR*

<br>

**[🇨🇳 中文](#-中文)** &nbsp;|&nbsp; **[🇺🇸 English](#-english)**

</div>

---

## 🇨🇳 中文

MergeMill 是一个只支持 macOS 的自动化开发流水线，将 Issue 转化为 Pull Request，并按仓库策略完成审查与合并。其他系统的适配留到后续版本，不在当前仓库里并行维护。合并审批受平台权限约束：例如 GitHub 不允许 PR 作者批准自己的 PR，因此需要其他有权限的 reviewer 或配置允许的合并流程。

它会扫描带有 `MergeMill` 标签的 Issue，调度一个 **Dev Agent（开发 Agent）** 在隔离的 worktree 中通过 TDD（测试驱动开发）实现功能，然后移交给 **Review Agent（审查 Agent）** 进行代码审查和可选的 E2E 验证。整个循环由 macOS launchd 每 300 秒无人值守调用。

### 当前范围

这一版足够在一台醒着的 Mac 上无人值守地跑通 Issue 到合并。每一轮 tick 会扫完所有匹配的 Issue，同时运行的 Agent 默认不超过 5 个（`MAX_CONCURRENT`）；每张 Issue 有自己的 worktree。安装器会写入 `AbandonProcessGroup`，tick 结束不会杀掉已经拉起的开发或审查进程。GitHub 读超时只跳过这一步扫描，tick 仍以 0 退出，launchd 不会因此推迟后面的调度。

还不是完成品。其他操作系统留到后续版本。Mac 睡眠时不会 tick。审查如果卡在 fan-out，观察循环最多等到 6 小时。一轮 tick 中途的 GitHub 写操作失败，仍可能中止这一轮。

### 特性

- **自动化开发闭环**：Issue 扫描、Agent 开发与审查、按仓库规则处理合并；可能需要人工审批
- **多 Agent CLI 支持**：Claude Code、Codex CLI、Kiro CLI、opencode、Cursor Agent、Antigravity CLI (agy)，以及所有支持 `-p <prompt>` 非交互式标志的 CLI
- **多平台**：GitHub 和 GitLab（gitlab.com 及自托管实例），通过可插拔 provider 接口接入
- **TDD 工作流**：测试用例文档 → 单元测试 → 实现 → 验证，强制覆盖率 >80%
- **多 Agent 审查**：可配置多个独立审查 Agent 并行运行，要求一致通过才合并
- **E2E 验证**：支持浏览器自动化（Chrome DevTools MCP）或命令行模式的端到端测试
- **可观测运行状态**：每次运行保存 run ID、attempt、日志和 Agent 结果；状态迁移写入 JSONL 事件，`status.sh` 可查看最近结果与下一次调度动作（`status.sh --all` 汇总所有相关 Issue，`--issue <n>` 选择单个，`--json` 输出稳定机器可读结构）
- **安全恢复**：`recover.sh` 默认只读；目前仅允许在开发 wrapper 的 PID/heartbeat 已失效且存在关联 PR 时，将 `in-progress` 转为 `pending-review`，其他情况拒绝自动修改

### 快速开始

#### 在 Mac 上从模板跑出第一个 PR

使用一个你能管理的私有 GitHub 仓库和你信任的 Issue。下面以 Claude Code 为例。需要一台保持唤醒的 Mac、Homebrew、可提交和推送的 Git 身份，以及一个已登录、有可用模型额度的本地开发 Agent。其他 CLI 的参数见 [Agent CLI 支持矩阵](docs/agent-clis.md)。

```bash
brew install bash coreutils util-linux git gh jq shellcheck
export PATH="$(brew --prefix bash)/bin:$(brew --prefix coreutils)/libexec/gnubin:$(brew --prefix util-linux)/bin:$PATH"
bash --version | head -1
command -v flock setsid timeout
git var GIT_AUTHOR_IDENT
gh api user --jq .login
claude -p 'Reply READY'
```

使用 Homebrew Bash 5（至少 4.3），并让本终端启动的子进程也能在 PATH 中找到它。util-linux 提供支持 `-w` 的 `flock` 和 `setsid`。首次在此 Mac 使用 Git 时先设置 `git config --global user.name` 和 `user.email` 的值。GitHub 尚未登录时运行 `gh auth login --hostname github.com --git-protocol https`，再用 `gh auth setup-git` 配置 HTTPS 推送。安装并登录 Claude Code 后，确认上面的探针返回 READY。[Homebrew](https://brew.sh/) · [Claude Code 安装](https://code.claude.com/docs/en/setup)

**1. 从空目录创建私有仓库。** 将 `my-project` 换成自己账户中尚未使用的名称。模板已包含 skills、hooks 和 scripts。

```bash
gh repo create my-project --private --template panzi-hub/MergeMill --clone
cd my-project
gh repo view --json nameWithOwner --jq .nameWithOwner
pwd -P
cp scripts/MergeMill.conf.example scripts/MergeMill.conf
```

Claude Code 用户可用 `claude plugin list` 检查模板用于本地代码简化与推送前审查的两个插件。若缺少某项，在克隆目录中安装对应插件：

```bash
claude plugin install code-simplifier@claude-plugins-official
claude plugin install pr-review-toolkit@claude-plugins-official
```

**2. 编辑 `scripts/MergeMill.conf`。** 将 `REPO` 设为上方输出的 `owner/my-project`，`REPO_OWNER` 和 `REPO_NAME` 分别填斜杠前后的部分。`PROJECT_ID` 填本机唯一的名称，`PROJECT_DIR` 填 `pwd -P` 的绝对路径。保留 `GH_AUTH_MODE="token"` 以复用现有的 gh 登录，`REVIEW_BOTS=""` 和 `E2E_ENABLED="false"` 可在没有外部审查 bot 和预览部署的情况下运行。

对这个可信示例，Claude 可以使用 `AGENT_CMD="claude"`、`AGENT_PERMISSION_MODE="acceptEdits"` 和 `AGENT_DEV_EXTRA_ARGS="--allowedTools Bash,Read,Write,Edit,Skill,Task"`。这会允许无人值守 Agent 在本机执行 shell 命令。配置是本机文件，Git 会忽略它。

**3. 创建示例 Issue 并调度一次。**

```bash
bash -n scripts/MergeMill.conf
bash scripts/setup-labels.sh
gh issue create --label MergeMill --label no-auto-close \
  --title 'Add a tested hello script' \
  --body '## Requirements

- [ ] Add an executable `examples/hello.sh` that prints exactly `hello` followed by one newline and exits successfully.
- [ ] Add `tests/unit/test-hello.sh` to execute the script and check its exact output and exit status.

## Acceptance criteria

On macOS, `bash tests/unit/test-hello.sh` passes. It compares stdout byte-for-byte with `hello` plus one newline and checks exit status 0.'
bash scripts/dispatcher-tick.sh
```

在这个新仓库中，示例为 #1。`Dispatched dev-new for issue #1` 表示后台开发已启动。运行下面两条只读命令查看进度，直到第二条列出 Agent 创建的 PR 链接。打开 PR 查看改动并按 Issue 中的命令运行测试。先检查首个 PR，再决定是否启用后续调度。`no-auto-close` 在审查 wrapper 读到标签时请求人工合并。若标签读取失败，后续审查仍可能继续合并。

```bash
bash scripts/status.sh --issue 1
gh pr list --state open --json number,title,url
```

若 tick 输出 `dispatch deferred: back-pressure`，按日志中的资源指标释放容量，再运行一次 tick。需要日常调度时，可在长期使用的 checkout 中运行 `bash scripts/install-dispatcher-timer.sh`。它会为当前 macOS 用户安装或替换唯一的 `com.mergemill.dispatcher`，每 300 秒运行一次。已有其他项目使用该定时器时，首次验收只需上面的单次 tick。

#### 向现有项目安装 skills

```bash
npx skills add panzi-hub/MergeMill
```

| Skill | 描述 |
|-------|------|
| **MergeMill-dev** | TDD 工作流：git worktree 隔离、设计画布、测试优先开发、代码审查、CI 验证 |
| **MergeMill-review** | PR 代码审查：检查清单验证、合并冲突解决、E2E 测试、自动合并 |
| **MergeMill-dispatcher** | Issue 扫描器，由 macOS launchd 每 300 秒调度开发和审查 Agent |
| **MergeMill-common** | 共享的工作流强制 hooks 和 Agent 可调用的工具脚本 |
| **create-issue** | 结构化 Issue 创建器：模板、MergeMill 标签指导、工作区变更附件 |

### 工作原理

```
Issue（MergeMill 标签）
   │
   ▼
Dispatcher（launchd tick）──▶ Dev Agent ──────────▶ Review Agent
   扫描 + 调度               worktree + TDD       查找 PR + 审查
   并发控制 + 重试           实现 + 测试           可选 E2E 验证
                            创建 PR               审批 + 合并
```

Issue 通过 dispatcher 和 Agent 协作管理标签流转。Dispatcher 由 launchd 每 300 秒调用一次；标签是兼容状态投影，运行记录和迁移事件用于诊断。Agent 完成结果统一写入 `agent-result.json`，包含退出码和失败分类：

```
MergeMill → in-progress → pending-review → reviewing → approved（审查/合并完成）
      │              │                                  │
      │              └─ dead dev wrapper + linked PR → recover.sh 可安全转交
      │                                                 └─→ pending-dev（审查失败）
```

失败分类：transient / agent / code / policy / configuration。分类写入运行结果，供状态排查；dispatcher 仍保留现有 PID、heartbeat 与 dispatch marker 控制。可选的 `dispatcher-wake.sh` 从标准输入接收转发的 GitHub 原始请求，验证签名、仓库和事件后，在已唤醒的 Mac 上提前触发同一个 tick。请求正文随后丢弃，launchd 继续按原周期运行。[Webhook 苏醒配置](docs/pipeline/webhook-wake.md)

### 安全性

**设计用于私有仓库和可信环境。** 流水线将 Issue 内容作为 Agent 指令执行——在公开仓库中这是一个 prompt 注入面。请阅读 **[docs/security.md](docs/security.md)** 了解风险模型和缓解措施。

### 文档索引

| 主题 | 位置 |
|---|---|
| 安装与配置 | [docs/installation.md](docs/installation.md) |
| Agent CLI 支持矩阵 | [docs/agent-clis.md](docs/agent-clis.md) |
| GitHub App 认证设置 | [docs/github-app-setup.md](docs/github-app-setup.md) |
| GitLab 设置 | [docs/gitlab-setup.md](docs/gitlab-setup.md) |
| 安全模型 | [docs/security.md](docs/security.md) |
| 流水线架构 | [docs/MergeMill-pipeline.md](docs/MergeMill-pipeline.md) |
| 跨 Agent Hook 支持 | [docs/cross-agent-hooks.md](docs/cross-agent-hooks.md) |
| CI 工作流设置 | [docs/github-actions-setup.md](docs/github-actions-setup.md) |
| 流水线规范 | [docs/pipeline/](docs/pipeline/) |

---

## 🇺🇸 English

MergeMill is an automated development pipeline that turns Issues into Pull Requests and completes review/merge according to repository policy. Platform permissions still apply: for example, GitHub does not allow a PR author to approve their own PR, so another authorized reviewer or an allowed merge path may be required.

It scans Issues labeled `MergeMill`, dispatches a **Dev Agent** to implement features through TDD in isolated worktrees, then hands off to a **Review Agent** for code review and optional E2E verification. The entire cycle is invoked unattended by a macOS launchd agent every 300 seconds.

### Current scope

This version is enough to run issue-to-merge unattended on one awake Mac. Each tick walks every matching issue, with at most 5 agents running at once by default (`MAX_CONCURRENT`). Each issue gets its own worktree. The installer sets `AbandonProcessGroup`, so a finished tick does not kill the dev or review processes it just started. A GitHub read timeout skips that scan and the tick still exits 0, so launchd does not delay later ticks.

It is not a finished product. Other operating systems belong in later releases. A sleeping Mac does not tick. If review stalls in fan-out, the observe loop waits up to 6 hours. A GitHub write that fails in the middle of a tick can still abort that tick.

### Features

- **Automated development loop**: issue scanning, agent implementation and review, with merge behavior governed by repository policy; human approval may be required
- **Multi-Agent CLI support**: Claude Code, Codex CLI, Kiro CLI, opencode, Cursor Agent, Antigravity CLI (agy), and any CLI accepting `-p <prompt>`
- **Multi-platform**: GitHub and GitLab (gitlab.com and self-hosted instances) via pluggable provider seams
- **TDD workflow**: Test case docs → unit tests → implementation → verification, enforcing >80% coverage
- **Multi-Agent review**: Configurable parallel independent review agents with unanimous-PASS gating
- **E2E verification**: Browser automation (Chrome DevTools MCP) or command-mode end-to-end testing
- **Run observability**: Each run records a run ID, attempt, logs, and normalized Agent result; state transitions are appended as JSONL events and surfaced by `status.sh` (`--all` for every relevant issue, `--issue <n>` for one, `--json` for a stable machine-readable object)
- **Guarded recovery**: `recover.sh` is read-only by default. Its current apply path only hands off `in-progress` to `pending-review` when the dev wrapper PID/heartbeat is stale and a linked PR exists; it refuses other cases

### Quick Start

#### Open your first PR from the template on macOS

Use a private GitHub repository you can administer and an issue you trust. This example uses Claude Code. You need an awake Mac, Homebrew, a Git identity that can commit and push, and a signed-in local coding agent with available model quota. Other CLIs have their own launch settings. [Agent CLI support matrix](docs/agent-clis.md)

```bash
brew install bash coreutils util-linux git gh jq shellcheck
export PATH="$(brew --prefix bash)/bin:$(brew --prefix coreutils)/libexec/gnubin:$(brew --prefix util-linux)/bin:$PATH"
bash --version | head -1
command -v flock setsid timeout
git var GIT_AUTHOR_IDENT
gh api user --jq .login
claude -p 'Reply READY'
```

Use Homebrew Bash 5 (minimum 4.3) so child processes can find it on PATH. The util-linux keg supplies `flock` with `-w` and `setsid`. On a new Mac, set your Git name and email with `git config --global user.name` and `user.email`. Run `gh auth login --hostname github.com --git-protocol https` if you need to sign in, then `gh auth setup-git` for HTTPS pushes. Install and sign in to Claude Code and confirm the probe above returns READY. [Homebrew](https://brew.sh/) · [Claude Code setup](https://code.claude.com/docs/en/setup)

**1. Create a private repository from an empty directory.** Replace `my-project` with an unused name in your account. The template includes the skills, hooks and scripts.

```bash
gh repo create my-project --private --template panzi-hub/MergeMill --clone
cd my-project
gh repo view --json nameWithOwner --jq .nameWithOwner
pwd -P
cp scripts/MergeMill.conf.example scripts/MergeMill.conf
```

With Claude Code, use `claude plugin list` to check the two local plugins the template uses for code simplification and pre-push review. Install any missing plugin from the clone.

```bash
claude plugin install code-simplifier@claude-plugins-official
claude plugin install pr-review-toolkit@claude-plugins-official
```

**2. Edit `scripts/MergeMill.conf`.** Set `REPO` to the printed `owner/my-project`, and `REPO_OWNER` and `REPO_NAME` to the parts before and after the slash. Give `PROJECT_ID` a unique name on this Mac and set `PROJECT_DIR` to the absolute path from `pwd -P`. Keep `GH_AUTH_MODE="token"` to use your gh login, `REVIEW_BOTS=""` for a run without external review bots, and `E2E_ENABLED="false"` for a run without a preview deployment.

For this trusted example, Claude can use `AGENT_CMD="claude"`, `AGENT_PERMISSION_MODE="acceptEdits"` and `AGENT_DEV_EXTRA_ARGS="--allowedTools Bash,Read,Write,Edit,Skill,Task"`. This permits the unattended agent to run shell commands on your Mac. Git ignores the local config file.

**3. Create a sample issue and dispatch it once.**

```bash
bash -n scripts/MergeMill.conf
bash scripts/setup-labels.sh
gh issue create --label MergeMill --label no-auto-close \
  --title 'Add a tested hello script' \
  --body '## Requirements

- [ ] Add an executable `examples/hello.sh` that prints exactly `hello` followed by one newline and exits successfully.
- [ ] Add `tests/unit/test-hello.sh` to execute the script and check its exact output and exit status.

## Acceptance criteria

On macOS, `bash tests/unit/test-hello.sh` passes. It compares stdout byte-for-byte with `hello` plus one newline and checks exit status 0.'
bash scripts/dispatcher-tick.sh
```

In this new repository the sample is #1. When you see `Dispatched dev-new for issue #1`, the background agent has started. Run the two read-only commands below to check progress until the second prints the agent's PR URL. Open the PR to inspect the code and run the test command from the issue. Inspect this first PR before starting further dispatch or installing the timer. The `no-auto-close` label requests manual merging when the review wrapper reads it successfully. If the label read fails, a later review may still merge the PR.

```bash
bash scripts/status.sh --issue 1
gh pr list --state open --json number,title,url
```

If the tick prints `dispatch deferred: back-pressure`, free capacity for the resource named in the log and retry the tick. For ongoing dispatch, run `bash scripts/install-dispatcher-timer.sh` in the permanent checkout. It installs or replaces the current user's single `com.mergemill.dispatcher` LaunchAgent, which ticks every 300 seconds. If another project uses that timer, the manual tick above is sufficient for this trial.

#### Install skills into an existing project

```bash
npx skills add panzi-hub/MergeMill
```

| Skill | Description |
|-------|-------------|
| **MergeMill-dev** | TDD workflow: git worktree isolation, design canvas, test-first development, code review, CI verification |
| **MergeMill-review** | PR code review: checklist verification, merge conflict resolution, E2E testing, auto-merge |
| **MergeMill-dispatcher** | Issue scanner dispatched by a macOS launchd agent every 300 seconds |
| **MergeMill-common** | Shared workflow enforcement hooks and agent-callable utility scripts |
| **create-issue** | Structured issue creator: templates, MergeMill label guidance, workspace change attachment |

### How It Works

```
Issue (MergeMill label)
   │
   ▼
Dispatcher (launchd tick)──▶ Dev Agent ──────────▶ Review Agent
   scan + dispatch          worktree + TDD       find PR + review
   concurrency + retry      implement + test     optional E2E verify
                            create PR            approve + merge
```

The dispatcher and agents coordinate issue labels. The dispatcher is invoked by launchd every 300 seconds; labels are the backward-compatible state projection, while run records and transition events provide diagnostics. Agent completion is normalized in `agent-result.json` with an exit code and failure class:

```
MergeMill → in-progress → pending-review → reviewing → approved (review/merge complete)
      │              │                                  │
      │              └─ dead dev wrapper + linked PR → safe handoff via recover.sh
      │                                                 └─→ pending-dev (review failure)
```

Failure classes: transient / agent / code / policy / configuration. They are recorded for diagnosis; dispatch still relies on the existing PID, heartbeat, and dispatch-marker controls. The optional `dispatcher-wake.sh` reads a forwarded raw GitHub delivery on stdin. After verifying the signature, repository and event, it discards the body and kicks the same tick sooner on an awake Mac. Launchd keeps its regular schedule. [Webhook wake setup](docs/pipeline/webhook-wake.md)

### Security

**Designed for private repos and trusted environments.** The pipeline executes issue content as agent instructions — a prompt injection surface in public repos. Read **[docs/security.md](docs/security.md)** for the risk model and mitigations.

### Documentation Index

| Topic | Location |
|---|---|
| Installation & Configuration | [docs/installation.md](docs/installation.md) |
| Agent CLI Support Matrix | [docs/agent-clis.md](docs/agent-clis.md) |
| GitHub App Auth Setup | [docs/github-app-setup.md](docs/github-app-setup.md) |
| GitLab Setup | [docs/gitlab-setup.md](docs/gitlab-setup.md) |
| Security Model | [docs/security.md](docs/security.md) |
| Pipeline Architecture | [docs/MergeMill-pipeline.md](docs/MergeMill-pipeline.md) |
| Cross-Agent Hook Support | [docs/cross-agent-hooks.md](docs/cross-agent-hooks.md) |
| CI Workflow Setup | [docs/github-actions-setup.md](docs/github-actions-setup.md) |
| Pipeline Specification | [docs/pipeline/](docs/pipeline/) |

---

<div align="center">

**参考项目 &nbsp;|&nbsp; Based on**

[panzi-hub/MergeMill](https://github.com/panzi-hub/MergeMill)

**许可证 &nbsp;|&nbsp; License**

MIT License

</div>
