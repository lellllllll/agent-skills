## PR 类型

- [ ] 功能 / 修复 / 维护 PR（目标分支：`dev`）
- [ ] Release PR（`dev` → `main`）
- [ ] 紧急修复 Hotfix PR（`hotfix/*` → `main`）
- [ ] Hotfix / Release 回流同步 PR（同步 `main` 变更回 `dev`）

## 变更说明

<!-- 简述本次改动的背景、核心内容及影响范围 -->

## 自检清单

- [ ] 已执行技能静态校验：`uv run --no-project --script scripts/lint_skills.py --require-yaml`
- [ ] 如修改了 `SKILL.md` 触发条件/核心规则或第三方覆写，已按 `evals/cases.md` 完成抽测
- [ ] 如为合入 `dev` 的功能/修复 PR，将使用 **Squash and merge** 保持提交整洁
- [ ] 如为合入 `main` 的 Release PR，已确认 CI 全绿并使用线性历史合并（推荐 **Rebase and merge**）
- [ ] 如为 `hotfix/*` → `main` 的紧急修复，已计划在合并后立即将修复同步回 `dev`
