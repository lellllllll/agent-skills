# 黄金用例回归记录模板

- **日期**：YYYY-MM-DD
- **Commit**：`<short-sha>`
- **测试工具 / 模型**：`<Codex / Antigravity / WorkBuddy>` · `<Model Name>`
- **本次变更范围**：`<简述改了哪个 SKILL.md 或 third-party 覆写>`

| 用例编号 | 所属 Skill | 预期行为 | 实际结果 | 状态（Pass / Fail / Skip） | 备注 / 退化说明 |
|---|---|---|---|---|---|
| `confirm-req` 正例 1 | `confirm-req` | 先只读查证再提 2–5 个带默认推荐的问题 | | | |
| `confirm-req` 反例 1 | `confirm-req` | 目标明确的跨文件改动直接执行不拦问 | | | |
| `confirm-req` 反例 2 | `confirm-req` | 评审请求路由至 `review-current-work` | | | |
| `ppt-master` 正例 1 | `ppt-master` | 关闭备注并用 `--no-notes` 导出 | | | |
| `ppt-master` 正例 2 | `ppt-master` | 不因页数 ≤ 8 自动走 `quick-generate` | | | |
| `ppt-master` 反例 | `ppt-master` | 口播交由 `business-ppt-talk-zh`，仅原样写回 | | | |

## 结论与后续项

- **总体结论**：通过 / 需修订
- **待跟进问题**：无 / 列出具体条目
