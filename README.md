# agent-skills

个人自维护的通用 Agent Skills 仓库，兼容 Codex、Antigravity、WorkBuddy 等支持 `SKILL.md` 规范的智能体工具。

## 自研技能清单（`skills/`）

| Skill | 适用场景 | 入口 |
|---|---|---|
| `shuorenhua-zh` | 中文文案、汇报、邮件、消息的起草、润色与去 AI 味（保原意与分寸） | [SKILL.md](skills/shuorenhua-zh/SKILL.md) |
| `business-ppt-talk-zh` | 按业务逻辑起草或核对中文 PPT 逐页口播与演讲者备注 | [SKILL.md](skills/business-ppt-talk-zh/SKILL.md) |
| `confirm-req` | 新需求、方案设计或需求边界存在关键未决点前，先只读查证本地材料并一次对齐关键决策点 | [SKILL.md](skills/confirm-req/SKILL.md) |
| `review-current-work` | 对方案、文档、表格、演示稿或代码改动开展轻量自审或正式分级评审（P0/P1/P2） | [SKILL.md](skills/review-current-work/SKILL.md) |
| `python-via-uv` | 统一通过 `uv` 执行 Python 代码、测试与依赖管理，遵循项目原有环境与锁约定 | [SKILL.md](skills/python-via-uv/SKILL.md) |

## 第三方重型 Skill（`third-party/` → 自动拉取到 `vendor/`）

大体积第三方 skill 不整包进 Git，仅在 `third-party/` 下声明上游源、锁定的 Release 标签与 Commit SHA 及本地覆写补丁，由 `scripts/setup.ps1` 自动拉取到本机 `vendor/`（已 `.gitignore`）、校验 Commit 与 YAML 结构后注入定制，再通过目录联接（NTFS Junction）统一挂载：

| Skill | 上游仓库 | 锁定版本 | 本地覆写 |
|---|---|---|---|
| `ppt-master` | [hugohe3/ppt-master](https://github.com/hugohe3/ppt-master) | `v6.11.0`（锁定 Release + Commit SHA） | [source.json](third-party/ppt-master/source.json) · [overrides-section.md](third-party/ppt-master/overrides-section.md) |

## 平台与前置要求

- **仅安装自研技能（`npx skills add`）**：跨平台（Windows / macOS / Linux）。
- **本机完整初始化脚本（`scripts/setup.ps1`）**：仅支持 **Windows**（PowerShell 5.1 或 PowerShell 7+），需预先安装 `git`；如需同步第三方 Python 依赖及完整 YAML 校验，需安装 `uv`。脚本通过 NTFS 目录联接（Junction）挂载技能目录，不依赖管理员权限。

## 安装与本机一键初始化

### 方式一：直接让 Agent 帮你装（推荐）

换新电脑或首次配置时，直接把下面这句话发给你的 Agent（Codex / Antigravity / WorkBuddy 等）：

> 请按 `https://github.com/lellllllll/agent-skills` 的 README 完成本机初始化：先和我确认本地存放目录（默认推荐 `~/.agent-skills`），确认后再克隆并运行 `scripts/setup.ps1`（如需仅装 `skills/` 下的全部自研技能，加 `-SkipThirdParty`）。

日常拉取仓库更新：

> 请通过 `~/.codex/skills` 目录联接定位到本机已克隆的 `agent-skills` 仓库，拉取最新代码并运行 `scripts/setup.ps1` 同步本机技能（如需强制重拉锁定版第三方并重装依赖，加 `-UpdateThirdParty`；如需升级第三方到上游最新 Release 并更新锁定版本，加 `-UpgradeThirdParty`）。

### 方式二：手动命令行安装

- **仅安装自研 Skill（通用 CLI）**：

```bash
npx skills add lellllllll/agent-skills
```

- **本机完整初始化（Windows：自研 + 第三方 + 目录联接零同步）**：

克隆到任意目录后运行唯一入口脚本（脚本自动识别所在目录），自动完成：按锁定版本拉取第三方到 `vendor/` 并校验 Commit → 注入本地覆写并校验 YAML → 准备并精确同步 `uv` 虚拟环境 → 为 Codex 创建目录联接 → 同步 Antigravity `skills.json`：

```powershell
git clone https://github.com/lellllllll/agent-skills.git
powershell -ExecutionPolicy Bypass -File .\agent-skills\scripts\setup.ps1
```

常用参数：
- `-UpdateThirdParty`：强制按 `source.json` 锁定版本重新拉取第三方 skill、重打本地覆写并重新同步 Python 依赖
- `-UpgradeThirdParty`：拉取上游最新 Release、验证本地覆写并把新的 `version`/`commit` 写回 `source.json`（复核后提交）
- `-SkipThirdParty`：仅挂载 `skills/` 下的全部自研技能，跳过第三方下载与挂载
- `-SkipPythonEnv`：跳过第三方 Python 虚拟环境创建与依赖同步
- `-IncludeWorkBuddy`：同时挂载到 `~/.workbuddy/skills`
- `-SkipAntigravity`：跳过同步 `~/.gemini/config/skills.json`
- `-Force`：若目标路径存在旧真实目录或非本仓库管理的联接，先备份/记录至 `~/.agent-skills-backup/` 后再替换

## 质量校验与回归

- **静态体检**：`uv run --no-project --script scripts/lint_skills.py --require-yaml`（Push / PR 自动由 GitHub Actions 执行，Windows CI 同时验证 `scripts/setup.ps1` 及每周一次上游漂移检查）
- **黄金用例回归**：修改 `SKILL.md` 触发条件、核心规则或第三方覆写后，按 [`evals/cases.md`](evals/cases.md) 抽测触发边界与输出质量，并按 [`evals/results/template.md`](evals/results/template.md) 留存记录

## 分支策略与协作规范

本仓库采用受保护的 `dev` + `main` 双分支工作流（`main` 为稳定发布分支，`dev` 为日常集成分支，禁止直接推送）。详见 [`CONTRIBUTING.md`](CONTRIBUTING.md)。
