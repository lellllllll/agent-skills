# 分支策略与协作规范（`dev` + `main` 双分支模式）

本仓库采用 **`dev` + `main` 双分支受保护模式**，通过 GitHub Repository Rulesets 与 GitHub Actions 门禁（[`branch-policy.yml`](.github/workflows/branch-policy.yml)、[`ci.yml`](.github/workflows/ci.yml)）落地以下规则。

## 1. 长期分支职责

| 分支 | 定位 | 允许合入来源 | 合并方式 | 强制检查 |
|---|---|---|---|---|
| `main`（默认分支） | 稳定发布分支（供 `npx skills add` 与日常拉取使用） | 仅允许 `dev`（Release PR）与 `hotfix/*` | 强制线性历史（推荐 **Rebase and merge**） | 禁直接 push、禁删、禁强推、CI 全绿（`lint` / `windows-setup-test` / `branch-policy`）、分支必须最新 |
| `dev` | 日常集成分支 | 功能/修复/文档/同步分支（如 `feat/*`、`fix/*`、`docs/*`、`chore/*`、`sync/*`） | **Squash and merge**（压缩杂乱提交，保持整洁线性历史） | 禁直接 push、禁删、禁强推、CI 全绿（`lint` / `windows-setup-test` / `branch-policy`） |

> **说明**：两个长期分支均禁止直接 `git push`（哪怕是一行文档微调，也必须经由 PR 合入）。

---

## 2. 标准工作流

### 2.1 日常开发与修复（→ `dev`）

```powershell
# 1. 从最新 dev 切出功能/修复分支
git fetch origin
git checkout -b feat/your-change origin/dev

# 2. 本地开发、提交并校验
uv run --no-project --script scripts/lint_skills.py --require-yaml
git add .
git commit -m "feat: describe your change"
git push -u origin feat/your-change

# 3. 发起 PR 到 dev（CI 全绿后使用 Squash and merge 合并，合并后源分支自动删除）
gh pr create --base dev --head feat/your-change --fill
```

### 2.2 正式发布（Release PR：`dev` → `main`）

当 `dev` 积累的变更验证无误、准备发布到生产/默认分支时：

```powershell
gh pr create --base main --head dev --title "release: <summary>" --body "Release changes from dev to main."
```

- GitHub Actions 会自动校验来源分支为 `dev` 且全部 CI 通过。
- 在 GitHub 页面使用 **Rebase and merge** 合并（满足 `main` 线性历史要求，且不会删除受保护的 `dev` 分支）。

### 2.3 紧急修复闭环（Hotfix：`main` → `hotfix/*` → `main` → `dev`）

生产环境出现必须立即修复的问题时：

```powershell
# 1. 从最新 main 切出 hotfix/* 分支
git fetch origin
git checkout -b hotfix/fix-issue origin/main

# 2. 修复并推送，发 PR 到 main
git add .
git commit -m "fix: urgent hotfix description"
git push -u origin hotfix/fix-issue
gh pr create --base main --head hotfix/fix-issue --fill

# 3. 合入 main 后，必须立即同步回 dev（防止下次发布被覆盖丢失！）
git fetch origin
git checkout -b sync/hotfix-fix-issue origin/dev
git cherry-pick origin/main   # 或 cherry-pick 对应的 hotfix 提交 SHA
git push -u origin sync/hotfix-fix-issue
gh pr create --base dev --head sync/hotfix-fix-issue --title "chore: sync hotfix into dev" --fill
```

> **提示**：由于 `main` 启用了线性历史，使用 `cherry-pick`（或从 `origin/dev` 切出 `sync/*` 分支对齐 `main` 后 Squash 合并回 `dev`）可以确保 `dev` 与 `main` 都不产生多余的 merge commit。

---

## 3. 多人协作时开启 PR 审批人数

当前仓库仅单人维护，GitHub 不允许 PR 作者自己批准自己的 PR，因此 Rulesets 当前处于 **单人实用模式**（`required_approving_review_count = 0`，但依然严格禁止直接 push、强制走 PR、强制 CI 全绿与线性历史）。

未来引入协作者后，可随时在 GitHub 网页 **Settings → Rules → Rulesets** 中（或用 `gh api`）调高审批人数：

- `protect-dev`：`required_approving_review_count` 改为 **`1`**
- `protect-main`：`required_approving_review_count` 改为 **`2`**
