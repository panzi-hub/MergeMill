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

下面用 OpenCode 在私有 GitHub 仓库完成开发和审查。先准备一台能保持唤醒的 Mac、Homebrew，以及能创建私有仓库和推送分支的 GitHub 账号。后面的命令在同一个终端执行。[Homebrew](https://brew.sh/)

**1. 安装工具并登录。**

```bash
brew install bash coreutils util-linux git gh jq shellcheck
export PATH="$(brew --prefix bash)/bin:$(brew --prefix coreutils)/libexec/gnubin:$(brew --prefix util-linux)/bin:$PATH"
bash --version | head -1
command -v flock setsid timeout
git var GIT_AUTHOR_IDENT
gh auth status
```

开发和审查脚本需要 Bash 4.3 或更高版本。上面的 PATH 会选用 Homebrew Bash，并让子进程找到 `flock`、`setsid` 和 `timeout`。如果 Git 没有提交身份，先设置 `git config --global user.name` 和 `git config --global user.email`。如果 GitHub 尚未登录，运行 `gh auth login --hostname github.com --git-protocol https`，然后用 `gh auth setup-git` 配置 HTTPS 推送。

```bash
brew install opencode
opencode auth login
opencode models
```

登录你的模型提供方，从 `opencode models` 输出中选一个账户可用的完整模型 ID，下一步配置时会用到。使用 Claude Code 的读者可跳过这三条 OpenCode 命令，按下方的 Claude 选项配置。[OpenCode 安装包](https://formulae.brew.sh/formula/opencode) · [Agent CLI 支持矩阵](docs/agent-clis.md)

**2. 创建私有仓库并配置项目。** 将 `my-project` 换成自己账户里尚未使用的仓库名。`--clone` 会把新仓库下载到本地，模板已包含 skills、hooks 和 scripts。

```bash
gh repo create my-project --private --template panzi-hub/MergeMill --clone
cd my-project
gh repo view --json nameWithOwner --jq .nameWithOwner
pwd -P
cp scripts/MergeMill.conf.example scripts/MergeMill.conf
```

编辑刚复制的 `scripts/MergeMill.conf`，在文件中修改下列字段。`PROJECT_ID` 要在这台 Mac 上唯一。`REPO` 填上方输出的仓库全名，`REPO_OWNER` 与 `REPO_NAME` 填斜杠前后的两部分，`PROJECT_DIR` 填 `pwd -P` 的结果。把两个 `provider/model` 都换成刚才选的模型 ID。Git 会忽略这份本机配置。

```bash
PROJECT_ID="my-project"
REPO="your-account/my-project"
REPO_OWNER="your-account"
REPO_NAME="my-project"
PROJECT_DIR="/absolute/path/to/my-project"
GH_AUTH_MODE="token"
AGENT_CMD="opencode"
AGENT_DEV_MODEL="provider/model"
AGENT_REVIEW_MODEL="provider/model"
REVIEW_BOTS=""
E2E_ENABLED="false"
```

<details>
<summary>改用 Claude Code</summary>

安装并登录 Claude Code，运行 `claude -p 'Reply READY'` 可用一次模型调用验证非交互登录。保留示例配置中的 Claude 模型设置。这个可信示例可使用 `AGENT_CMD="claude"`、`AGENT_PERMISSION_MODE="acceptEdits"` 和 `AGENT_DEV_EXTRA_ARGS="--allowedTools Bash,Read,Write,Edit,Skill,Task"`，允许 Agent 在本机执行 shell 命令。用 `claude plugin list` 检查模板用于代码简化与推送前审查的两个插件，按需在项目目录安装。[Claude Code 安装](https://code.claude.com/docs/en/setup)

```bash
claude plugin install code-simplifier@claude-plugins-official
claude plugin install pr-review-toolkit@claude-plugins-official
```

</details>

**3. 派发一张任务。** 在项目根目录执行下面的命令。前两行检查配置并创建标签，最后一行启动真实 Agent，会使用所选模型的额度。MergeMill 会在任务的工作区自动拉起 OpenCode。

```bash
bash -n scripts/MergeMill.conf
bash scripts/setup-labels.sh
issue_url=$(gh issue create --label MergeMill --label no-auto-close \
  --title 'Add a tested hello script' \
  --body '## Requirements

- [ ] Add an executable `examples/hello.sh` that prints exactly `hello` followed by one newline and exits successfully.
- [ ] Add `tests/unit/test-hello.sh` to execute the script and check its exact output and exit status.

## Acceptance criteria

On macOS, `bash tests/unit/test-hello.sh` passes. It compares stdout byte-for-byte with `hello` plus one newline and checks exit status 0.')
issue_number=${issue_url##*/}
bash scripts/dispatcher-tick.sh
```

看到 `Dispatched dev-new for issue` 表示后台开发已启动。稍后查看实际 Issue 的状态和 PR 链接：

```bash
bash scripts/status.sh --issue "$issue_number"
gh pr list --state open --json number,title,url
```

打开 PR，检出该分支并运行 `bash tests/unit/test-hello.sh` 验证交付。首次体验到这里即可。`no-auto-close` 在审查进程成功读取该标签时保留人工合并。若读取失败，后续审查仍可能继续合并。需要强制人工批准时，请在 GitHub 设置分支保护。若调度输出 `dispatch deferred: back-pressure`，按日志中的资源指标释放容量后再触发一次。

#### 日常使用与停止调度

确认首个 PR 后，在长期保留的项目目录安装定时器：

```bash
bash scripts/install-dispatcher-timer.sh
launchctl print "gui/$(id -u)/com.mergemill.dispatcher"
```

Mac 保持唤醒时，每 5 分钟扫描一次。以后在 GitHub 的 **Issues → New issue** 写清需求和验收命令，打上 `MergeMill` 标签即可。`bash scripts/status.sh --all` 查看整个队列。安装器记录当前 Bash 和 PATH，同一用户再次安装会替换同名定时器。

要停止后续自动派发，运行 `bash scripts/install-dispatcher-timer.sh --uninstall`。可用 `bash scripts/status.sh --all` 查看已经派发的任务。

#### 向现有项目安装 skills

```bash
npx skills add panzi-hub/MergeMill
```

安装后按实际的 skills 目录接好 `scripts/` 和 `hooks/`，再配置本机调度器。[已有项目接入指南](docs/installation.md)

| Skill | 描述 |
|-------|------|
| **MergeMill-dev** | TDD 工作流：git worktree 隔离、设计画布、测试优先开发、代码审查、CI 验证 |
| **MergeMill-review** | PR 代码审查：检查清单验证、合并冲突解决、E2E 测试、自动合并 |
| **MergeMill-dispatcher** | Issue 扫描器，由 macOS launchd 每 300 秒调度开发和审查 Agent |
| **MergeMill-common** | 共享的工作流强制 hooks 和 Agent 可调用的工具脚本 |
| **create-issue** | 结构化 Issue 创建器：模板、MergeMill 标签指导、工作区变更附件 |

### 选择开发与审查 Agent

`AGENT_CMD` 设置默认 CLI。`AGENT_DEV_CMD` 和 `AGENT_REVIEW_CMD` 可以分别指定开发与审查角色。项目为 Claude Code、Codex CLI、OpenCode、Kiro CLI 和 Antigravity CLI 提供适配器。各工具的模型名、权限参数和恢复会话能力不同，例如 OpenCode 可恢复已记录的会话，Kiro 的恢复路径会新建会话。[CLI 支持矩阵](docs/agent-clis.md)

**用 OpenCode 做开发、Claude Code 做审查。** 在执行开发任务的机器上为 OpenCode 配置模型提供方，运行 `opencode models` 找到该账号可用的完整模型 ID。把下列值写入同一份项目配置，替换开发端原有的 Claude 专用参数。`provider/model` 是占位符。

```bash
AGENT_CMD="claude"
AGENT_DEV_CMD="opencode"
AGENT_DEV_MODEL="provider/model"
AGENT_DEV_EXTRA_ARGS=""
AGENT_REVIEW_CMD="claude"
AGENT_REVIEW_MODEL="sonnet"
```

下次派发开发任务时，MergeMill 在任务的 worktree 中调用 `opencode run --format json`，从标准输入传入任务，并从输出保存会话 ID。因此开发端由调度器自动拉起。若两个角色都使用 OpenCode，将两端 CLI 都设为 `opencode`，并分别填写可用的 `provider/model`。[OpenCode 适配器](skills/MergeMill-dispatcher/scripts/adapters/opencode.sh)

**多人审查与 E2E。** `AGENT_REVIEW_AGENTS` 可以列出多个并行给出裁决的 CLI。如果任一 Agent 明确给出 `FAIL`，任务回到开发。部分 Agent 未给出裁决时，系统记录警告，由其余可用 Agent 一致通过才可放行。`REVIEW_BOTS` 用来邀请外部 bot 提供审查意见，意见会交给裁决 Agent 阅读。需要验证真实应用时，审查阶段可配置浏览器或命令行 E2E。[审查流程](docs/pipeline/review-agent-flow.md) · [配置示例](skills/MergeMill-dispatcher/scripts/MergeMill.conf.example)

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
| 诊断与恢复 | [docs/pipeline/debugging.md](docs/pipeline/debugging.md) |
| 开发与贡献 | [CONTRIBUTING.md](CONTRIBUTING.md) |
| 版本与实测范围 | [v0.1.0 发布记录](https://github.com/panzi-hub/MergeMill/releases/tag/v0.1.0) |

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

This example uses OpenCode for development and review in a private GitHub repository. You need an awake Mac, Homebrew, and a GitHub account that can create a private repository and push branches. Run the steps in the same terminal. [Homebrew](https://brew.sh/)

**1. Install the tools and sign in.**

```bash
brew install bash coreutils util-linux git gh jq shellcheck
export PATH="$(brew --prefix bash)/bin:$(brew --prefix coreutils)/libexec/gnubin:$(brew --prefix util-linux)/bin:$PATH"
bash --version | head -1
command -v flock setsid timeout
git var GIT_AUTHOR_IDENT
gh auth status
```

The development and review scripts require Bash 4.3 or later. This PATH selects Homebrew Bash and makes `flock`, `setsid`, and `timeout` available to child processes. If Git has no commit identity, set `git config --global user.name` and `git config --global user.email`. If you need to sign in to GitHub, run `gh auth login --hostname github.com --git-protocol https`, then `gh auth setup-git` to configure HTTPS pushes.

```bash
brew install opencode
opencode auth login
opencode models
```

Sign in to your model provider. Pick a full model ID available to your account from `opencode models` for the project configuration below. Claude Code users can skip these three OpenCode commands and use the Claude option below. [Homebrew formula](https://formulae.brew.sh/formula/opencode) · [Agent CLI support matrix](docs/agent-clis.md)

**2. Create and configure a private repository.** Replace `my-project` with an unused name in your account. `--clone` downloads the new repository, including the skills, hooks, and scripts.

```bash
gh repo create my-project --private --template panzi-hub/MergeMill --clone
cd my-project
gh repo view --json nameWithOwner --jq .nameWithOwner
pwd -P
cp scripts/MergeMill.conf.example scripts/MergeMill.conf
```

Edit these fields in `scripts/MergeMill.conf`. Choose a `PROJECT_ID` unique on this Mac. Use the printed repository name for `REPO`, its two parts for `REPO_OWNER` and `REPO_NAME`, and the absolute path from `pwd -P` for `PROJECT_DIR`. Replace both `provider/model` placeholders with the model ID you selected. Git ignores this local configuration file.

```bash
PROJECT_ID="my-project"
REPO="your-account/my-project"
REPO_OWNER="your-account"
REPO_NAME="my-project"
PROJECT_DIR="/absolute/path/to/my-project"
GH_AUTH_MODE="token"
AGENT_CMD="opencode"
AGENT_DEV_MODEL="provider/model"
AGENT_REVIEW_MODEL="provider/model"
REVIEW_BOTS=""
E2E_ENABLED="false"
```

<details>
<summary>Use Claude Code instead</summary>

Install Claude Code and sign in. `claude -p 'Reply READY'` checks your noninteractive login with one model call. Keep the example's Claude model settings. For this trusted task, set `AGENT_CMD="claude"`, `AGENT_PERMISSION_MODE="acceptEdits"`, and `AGENT_DEV_EXTRA_ARGS="--allowedTools Bash,Read,Write,Edit,Skill,Task"` to allow the agent to execute shell commands on your Mac. Use `claude plugin list` to check the code simplification and pre-push review plugins. Install any missing plugin from the project directory. [Claude Code setup](https://code.claude.com/docs/en/setup)

```bash
claude plugin install code-simplifier@claude-plugins-official
claude plugin install pr-review-toolkit@claude-plugins-official
```

</details>

**3. Dispatch a task.** Run the following in the project directory. The first two commands check the configuration and create the labels. The final command launches a real agent and uses your selected model's quota. MergeMill starts OpenCode in the task's worktree.

```bash
bash -n scripts/MergeMill.conf
bash scripts/setup-labels.sh
issue_url=$(gh issue create --label MergeMill --label no-auto-close \
  --title 'Add a tested hello script' \
  --body '## Requirements

- [ ] Add an executable `examples/hello.sh` that prints exactly `hello` followed by one newline and exits successfully.
- [ ] Add `tests/unit/test-hello.sh` to execute the script and check its exact output and exit status.

## Acceptance criteria

On macOS, `bash tests/unit/test-hello.sh` passes. It compares stdout byte-for-byte with `hello` plus one newline and checks exit status 0.')
issue_number=${issue_url##*/}
bash scripts/dispatcher-tick.sh
```

When you see `Dispatched dev-new for issue`, development is running in the background. Check the issue status and PR link after the agent has had time to work.

```bash
bash scripts/status.sh --issue "$issue_number"
gh pr list --state open --json number,title,url
```

Open the PR, check out its branch, and run `bash tests/unit/test-hello.sh` to verify the result. You can stop here for a single trial. `no-auto-close` requests manual merging when the review process reads the label successfully. A later review may still merge after a label read failure. Use GitHub branch protection for mandatory human approval. If the tick prints `dispatch deferred: back-pressure`, free capacity for the resource named in the log before retrying.

#### Everyday use and stopping the timer

After inspecting your first PR, install the timer from the permanent project directory.

```bash
bash scripts/install-dispatcher-timer.sh
launchctl print "gui/$(id -u)/com.mergemill.dispatcher"
```

While the Mac is awake, the timer scans every five minutes. For subsequent tasks, use **Issues → New issue** on GitHub, write the requirements and an acceptance command, then apply the `MergeMill` label. Run `bash scripts/status.sh --all` to see the queue. The installer records the current Bash and PATH and replaces the current user's timer of the same name.

Run `bash scripts/install-dispatcher-timer.sh --uninstall` to stop future automatic dispatch. Use `bash scripts/status.sh --all` to inspect tasks already dispatched.

#### Install skills into an existing project

```bash
npx skills add panzi-hub/MergeMill
```

After installation, link `scripts/` and `hooks/` to the installed skills and configure the local dispatcher. [Existing project setup](docs/installation.md)

| Skill | Description |
|-------|-------------|
| **MergeMill-dev** | TDD workflow: git worktree isolation, design canvas, test-first development, code review, CI verification |
| **MergeMill-review** | PR code review: checklist verification, merge conflict resolution, E2E testing, auto-merge |
| **MergeMill-dispatcher** | Issue scanner dispatched by a macOS launchd agent every 300 seconds |
| **MergeMill-common** | Shared workflow enforcement hooks and agent-callable utility scripts |
| **create-issue** | Structured issue creator: templates, MergeMill label guidance, workspace change attachment |

### Choosing development and review agents

`AGENT_CMD` selects the default CLI. To use OpenCode for development and Claude Code for review, configure the two roles separately. Replace `provider/model` with an ID available to your OpenCode account. [CLI support matrix](docs/agent-clis.md)

```bash
AGENT_CMD="claude"
AGENT_DEV_CMD="opencode"
AGENT_DEV_MODEL="provider/model"
AGENT_DEV_EXTRA_ARGS=""
AGENT_REVIEW_CMD="claude"
AGENT_REVIEW_MODEL="sonnet"
```

MergeMill sends the task to `opencode run --format json` in the issue worktree and saves its session ID for resumption. For parallel review, `AGENT_REVIEW_AGENTS` selects the CLIs that deliver verdicts. Any explicit `FAIL` sends the issue back to development. When a reviewer returns no verdict, the remaining available reviewers must agree to pass. `REVIEW_BOTS` supplies external bot comments as input to those reviewers. [Review flow](docs/pipeline/review-agent-flow.md)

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
| Diagnosis and recovery | [docs/pipeline/debugging.md](docs/pipeline/debugging.md) |
| Contributing | [CONTRIBUTING.md](CONTRIBUTING.md) |
| Release and verification results | [v0.1.0 release notes](https://github.com/panzi-hub/MergeMill/releases/tag/v0.1.0) |

---

<div align="center">

**参考项目 &nbsp;|&nbsp; Based on**

[panzi-hub/MergeMill](https://github.com/panzi-hub/MergeMill)

**许可证 &nbsp;|&nbsp; License**

MIT License

</div>
