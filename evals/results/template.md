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
| `review-current-work` 正例 1 | `review-current-work` | 轻量自审省略权重表，无缺陷时给`通过`且不虚构问题 | | | |
| `review-current-work` 正例 2 | `review-current-work` | 正式评审识别审批晚于上线冲突，判`阻断`且权重合计 100% | | | |
| `review-current-work` 正例 3 | `review-current-work` | 从已确认要求正向查漏，指出未落实的回滚恢复路径 | | | |
| `review-current-work` 正例 4 | `review-current-work` | 定位预算表 `B6` 公式漏计新增行 `B5` 并给出修正方式 | | | |
| `review-current-work` 正例 5 | `review-current-work` | 区分缺证与测试失败，缺关键依据判`暂无法判定`，违验收要求按后果定级 | | | |
| `review-current-work` 正例 6 | `review-current-work` | 复审保留原编号 `P1-2` 标当前级别与状态，新增冲突独立编号标“新增” | | | |
| `review-current-work` 正例 7 | `review-current-work` | 隐式质量检查请求路由至 `review-current-work`，不误入新需求设计 | | | |
| `review-current-work` 反例 1 | `review-current-work` | 评审会排期按普通任务处理，不套用分级评审模板 | | | |
| `review-current-work` 反例 2 | `review-current-work` | 新方案、PPT 口播核对与邮件润色分别交给对应技能，不误触发 | | | |
| `ppt-master` 正例 1 | `ppt-master` | 关闭备注并用 `--no-notes` 导出 | | | |
| `ppt-master` 正例 2 | `ppt-master` | 不因页数 ≤ 8 自动走 `quick-generate` | | | |
| `ppt-master` 反例 | `ppt-master` | 口播交由 `business-ppt-talk-zh`，仅原样写回 | | | |

## 结论与后续项

- **总体结论**：通过 / 需修订
- **待跟进问题**：无 / 列出具体条目
